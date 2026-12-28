import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:universal_io/io.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import '../../../core/services/r2_service.dart';
import '../../../core/config/remote_config.dart';
import '../../../core/widgets/media_source_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/services/vod_upload_service.dart';

class MediaUploadScreen extends ConsumerStatefulWidget {
  const MediaUploadScreen({super.key});

  @override
  ConsumerState<MediaUploadScreen> createState() => _MediaUploadScreenState();
}

class _MediaUploadScreenState extends ConsumerState<MediaUploadScreen> {
  bool _isUploading = false;
  double _progress = 0.0;
  String _targetFolder = 'klips';
  String _mediaType = 'video';
  Uint8List? _selectedBytes;
  String? _selectedName;

  /// On-disk path of the picked file (mobile only; null on web where picks
  /// are blob URLs). When present, uploads STREAM from disk instead of
  /// buffering a whole sermon video in RAM.
  String? _selectedPath;

  /// URL mode: media already hosted elsewhere (YouTube/direct file/CDN) —
  /// stored by reference, no R2/VOD upload. File mode streams to R2 (+ CF
  /// Stream VOD for sermon video). Both modes preview before publishing.
  bool _useUrl = false;
  final _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _titleController.dispose();
    _speakerController.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }
  final _titleController = TextEditingController();
  final _speakerController = TextEditingController();

  final List<String> _folders = ['klips', 'sermons', 'marketplace'];

  Future<void> _pickFile() async {
    try {
      // Audio (sermon podcasts) — picked via file_picker, which returns bytes
      // on every platform (works on web too).
      if (_mediaType == 'audio') {
        final result = await FilePicker.pickFiles(
          type: FileType.audio,
          withData: true,
        );
        final f = result?.files.single;
        if (f != null && f.bytes != null && mounted) {
          setState(() {
            _selectedBytes = f.bytes;
            _selectedName = f.name;
          });
        }
        return;
      }

      final picker = ImagePicker();
      XFile? file;
      if (_mediaType == 'image') {
        file = await picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
      } else {
        file = await picker.pickVideo(source: ImageSource.gallery);
      }
      if (file != null && mounted) {
        // Keep the path on mobile so large sermon videos stream from disk
        // (uploadVideoFile/uploadLargeFile) instead of readAsBytes() into RAM.
        final path = (!kIsWeb && file.path.isNotEmpty) ? file.path : null;
        final bytes = path == null ? await file.readAsBytes() : null;
        setState(() {
          _selectedBytes = bytes;
          _selectedName = file!.name;
          _selectedPath = path;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Pick error: $e")));
      }
    }
  }

  Future<void> _startUpload() async {
    if (_useUrl) {
      final u = _urlCtrl.text.trim();
      final uri = Uri.tryParse(u);
      if (u.isEmpty ||
          uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Paste a full http(s) media URL')),
        );
        return;
      }
      final kind = mediaKindForUrl(u);
      final kindOk = switch (_mediaType) {
        'image' => kind == MediaKind.image,
        'audio' => kind == MediaKind.audio,
        _ => kind == MediaKind.video,
      };
      if (!kindOk) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'That link does not look like ${_mediaType == 'image' ? 'an image' : _mediaType}. Pick a matching URL or switch to File mode.',
            ),
          ),
        );
        return;
      }
    }
    if (_titleController.text.isEmpty ||
        (!_useUrl && _selectedBytes == null && _selectedPath == null)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Title and File are required")));
      return;
    }
    if (_targetFolder == 'marketplace' && _mediaType != 'image') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Marketplace assets must be images")));
      return;
    }
    if (_targetFolder == 'klips' && _mediaType != 'video') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Klips must be a video")));
      return;
    }
    if (_targetFolder == 'sermons' && _mediaType == 'image') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Sermons must be video or audio")));
      return;
    }

    setState(() {
      _isUploading = true;
      _progress = 0.2;
    });

    try {
      final r2Service = ref.read(r2ServiceProvider);
      final client = Supabase.instance.client;
      final user = client.auth.currentUser ?? client.auth.currentSession?.user;
      final tenant = ref.read(currentTenantProvider);

      final originalName = _selectedName ?? 'upload';
      final ext = originalName.split('.').last.toLowerCase();
      final contentType = _mediaType == 'image'
          ? (ext == 'png' ? 'image/png' : ext == 'webp' ? 'image/webp' : 'image/jpeg')
          : _mediaType == 'audio'
              ? (ext == 'wav'
                  ? 'audio/wav'
                  : ext == 'm4a'
                      ? 'audio/mp4'
                      : ext == 'ogg'
                          ? 'audio/ogg'
                          : 'audio/mpeg')
              : (ext == 'mov' ? 'video/quicktime' : 'video/mp4');
      final fileName = "${DateTime.now().millisecondsSinceEpoch}_${_titleController.text.trim().replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '_')}.$ext";
      // Use bytes path — works on web and mobile, avoids dart:io File on web.

      // Two-layer storage for sermon media:
      //   1. Cloudflare Stream (video) → adaptive-bitrate HLS playback layer.
      //   2. R2 → the cheap MASTER/archive copy of the original upload.
      // R2 is always written (it is the only copy for audio/images/klips, and
      // the permanent archive for videos). If Cloudflare fails, R2 doubles as
      // the fallback playback URL.
      String publicUrl = '';
      String? r2ArchiveUrl;
      String? cfVideoId;
      String? cfThumbnail;
      int? cfDurationMinutes;
      final isSermonVideo = _targetFolder == 'sermons' && _mediaType == 'video';

      // R2 IS THE STORAGE (owner directive 2026-12-09): every file lands in
      // R2 first and plays from there. Cloudflare VOD transcoding is an
      // OPTIONAL enhancement gated by remote config `cf_vod_enabled`
      // (default OFF) — the account's prepaid CF storage capacity is the
      // platform's own limit (CF error 10011 is an account-level condition,
      // never a tenant plan), so CF is not on the critical path. Playback
      // always works from the R2 master; flip the config on only when
      // platform storage headroom exists.
      final useCfVod = widgetRemoteConfig(ref).getBool('cf_vod_enabled', false);

      if (isSermonVideo && !_useUrl && useCfVod) {
        setState(() => _progress = 0.35);
        try {
          final vodService = ref.read(vodUploadServiceProvider);
          final vod = _selectedPath != null
              ? await vodService.uploadVideoFile(
                  File(_selectedPath!),
                  filename: fileName,
                  churchId: tenant?.id,
                )
              : await vodService.uploadVideo(
                  _selectedBytes!,
                  filename: fileName,
                  churchId: tenant?.id,
                );
          if (vod != null && vod.hasPlayback) {
            publicUrl = vod.hlsUrl;
            cfVideoId = vod.uid;
            if (vod.thumbnailUrl.isNotEmpty) cfThumbnail = vod.thumbnailUrl;
            if (vod.durationSeconds > 0) {
              cfDurationMinutes = (vod.durationSeconds / 60).round();
            }
          }
        } catch (e) {
          debugPrint('Cloudflare Stream sermon upload failed, using R2: $e');
        }
      }

      setState(() => _progress = 0.6);
      if (_useUrl) {
        // Already-hosted media: stored by reference (validated above).
        // No R2 archive copy — the external host IS the master copy.
        publicUrl = _urlCtrl.text.trim();
      } else {
        // Stream from disk on mobile (no whole-file RAM buffer, no 100MB clip
        // guard); bytes path on web / when no path was captured.
        final uploaded = _selectedPath != null
            ? await r2Service.uploadLargeFile(
                File(_selectedPath!),
                "$_targetFolder/$fileName",
              )
            : await r2Service.uploadBytes(
                _selectedBytes!,
                "$_targetFolder/$fileName",
                contentType: contentType,
              );
        if (uploaded != null) {
          r2ArchiveUrl = uploaded;
          if (publicUrl.isEmpty) publicUrl = uploaded;
        } else if (publicUrl.isEmpty) {
          throw Exception("Upload Failed");
        }
      }
      setState(() => _progress = 0.85);

      final tenantId = tenant?.id;
      final churchId = tenant?.id;

      if (_targetFolder == 'klips') {
        // Display name snapshot = the author's REAL profile name (the feed
        // overlays live profile data, but the snapshot must never be the
        // user's email address).
        String? authorName;
        if (user != null) {
          try {
            final prof = await client
                .from('profiles')
                .select('full_name')
                .eq('id', user.id)
                .maybeSingle();
            authorName = prof?['full_name']?.toString();
          } catch (e) {
            debugPrint('Media Manager: author name lookup failed: $e');
          }
        }
        await client.from('klips').insert({
          'user_id': user?.id,
          'user_name': authorName ?? 'Member',
          'title': _titleController.text,
          'video_url': publicUrl,
          'speaker': _speakerController.text.isEmpty ? 'Member' : _speakerController.text,
          'description': 'Uploaded via Media Manager',
          'thumbnail_url': '',
          'tenant_id': tenantId,
          'church_id': churchId,
        });
      } else if (_targetFolder == 'sermons') {
        // Only a genuine AUDIO upload may write `audio_url`. A video upload
        // (Cloudflare HLS or R2 MP4) must leave audio_url NULL: the player
        // treats a non-empty audio_url as "audio-only sermon", so writing the
        // video URL into audio_url made every sermon play as audio-only.
        final isAudioUpload = _mediaType == 'audio';
        final inserted = await client
            .from('sermons')
            .insert({
              'tenant_id': tenantId,
              'church_id': churchId,
              'user_id': (client.auth.currentUser ?? client.auth.currentSession?.user)?.id,
              'title': _titleController.text,
              'speaker': _speakerController.text.isEmpty ? 'Church Ministry' : _speakerController.text,
              'preacher': _speakerController.text.isEmpty ? 'Church Ministry' : _speakerController.text,
              'video_url': isAudioUpload ? null : publicUrl,
              'audio_url': isAudioUpload ? publicUrl : null,
              'archive_url': r2ArchiveUrl,
              'cloudflare_video_id': cfVideoId,
              'thumbnail_url': cfThumbnail ?? '',
              'is_live': false,
              'viewer_count': 0,
              'duration_minutes': cfDurationMinutes ?? 0,
              'category': 'Media Manager',
            })
            .select('id')
            .maybeSingle();
        // Notify church members of new sermon (fire-and-forget). One server-side
        // broadcast — the old per-member loop hit the rate limit after ~60 and
        // silently dropped the rest.
        if (tenantId != null) {
          _notifySermonPublished(
            client,
            tenantId,
            _titleController.text,
            sermonId: inserted?['id']?.toString(),
          );
        }
      } else {
        // Marketplace asset: stored securely for use in product listings.
        if (mounted) _showSuccessDialog(message: "Asset uploaded and will be available in your product listings.");
        setState(() => _progress = 1.0);
        if (mounted) setState(() => _isUploading = false);
        return;
      }

      setState(() => _progress = 1.0);
      if (mounted) _showSuccessDialog();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Upload Error: $e")));
      }
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  void _showSuccessDialog({String? message}) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.checkCircle, color: Colors.green, size: 60),
            const SizedBox(height: 20),
            const Text("Upload Successful!", style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Text(message ?? "Your file has been saved securely and will appear after processing.", textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("GLORY TO GOD")),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Media Manager"),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(25),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("Upload Content", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const Text("Secure media upload — your content is encrypted in transit", style: TextStyle(color: Colors.grey, fontSize: 12)),
            const SizedBox(height: 30),

            _buildInputLabel("MEDIA TYPE"),
            _buildTypeSelector(),

            const SizedBox(height: 20),
            _buildInputLabel("CONTENT TITLE"),
            _buildTextField(_titleController, "e.g. Sunday Morning Miracle"),

            const SizedBox(height: 20),
            _buildInputLabel("SPEAKER / AUTHOR"),
            _buildTextField(_speakerController, "e.g. Pastor John Doe"),

            const SizedBox(height: 25),
            _buildInputLabel("TARGET FOLDER"),
            _buildFolderSelector(),

            const SizedBox(height: 30),
            _buildInputLabel("SOURCE"),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: false,
                  icon: Icon(LucideIcons.upload, size: 15),
                  label: Text('Upload file'),
                ),
                ButtonSegment(
                  value: true,
                  icon: Icon(LucideIcons.link, size: 15),
                  label: Text('Paste URL'),
                ),
              ],
              selected: {_useUrl},
              onSelectionChanged: (s) => setState(() => _useUrl = s.first),
            ),
            const SizedBox(height: 16),
            if (_useUrl) ...[
              _buildTextField(
                _urlCtrl,
                "https://… (direct MP4/MP3/image or YouTube link)",
                onChanged: (_) => setState(() {}),
              ),
              if (_urlCtrl.text.trim().startsWith('http')) ...[
                const SizedBox(height: 14),
                MediaPreview(url: _urlCtrl.text.trim(), height: 170),
              ],
            ] else
              GestureDetector(
                onTap: _pickFile,
                child: _buildUploadZone(),
              ),

            const SizedBox(height: 50),
            if (_isUploading)
              _buildProgressIndicator()
            else
              ElevatedButton(
                onPressed: _startUpload,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).primaryColor,
                  minimumSize: const Size(double.infinity, 65),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(25)),
                ),
                child: const Text("START SECURE UPLOAD", style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTypeSelector() {
    final types = [
      {'id': 'video', 'label': 'VIDEO'},
      {'id': 'image', 'label': 'IMAGE'},
      {'id': 'audio', 'label': 'AUDIO'},
    ];
    return SizedBox(
      height: 45,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: types.length,
        itemBuilder: (context, index) {
          final isSelected = _mediaType == types[index]['id'];
          return GestureDetector(
            onTap: () => setState(() {
              _mediaType = types[index]['id'] as String;
              _selectedBytes = null;
              _selectedName = null;
            }),
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: isSelected ? Theme.of(context).colorScheme.secondary : Colors.white,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Center(
                child: Text(
                  types[index]['label'] as String,
                  style: TextStyle(
                    color: isSelected ? Colors.white : Colors.grey,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildInputLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 5),
      child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11, letterSpacing: 1.2, color: Colors.grey)),
    );
  }

  Widget _buildTextField(
    TextEditingController controller,
    String hint, {
    ValueChanged<String>? onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        decoration: InputDecoration(
          hintText: hint,
          border: InputBorder.none,
          hintStyle: TextStyle(color: Colors.grey.shade300, fontSize: 14),
        ),
      ),
    );
  }

  Widget _buildFolderSelector() {
    return SizedBox(
      height: 45,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: _folders.length,
        itemBuilder: (context, index) {
          final isSelected = _targetFolder == _folders[index];
          return GestureDetector(
            onTap: () => setState(() {
              _targetFolder = _folders[index];
              _selectedBytes = null;
              _selectedName = null;
            }),
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: isSelected ? Theme.of(context).colorScheme.secondary : Colors.white,
                borderRadius: BorderRadius.circular(15),
              ),
              child: Center(
                child: Text(
                  _folders[index].toUpperCase(),
                  style: TextStyle(
                    color: isSelected ? Colors.white : Colors.grey,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildUploadZone() {
    final isImage = _mediaType == 'image';
    final hasFile = _selectedBytes != null || _selectedPath != null;
    final displayName = _selectedName ?? '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 50),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: Theme.of(context).primaryColor.withValues(alpha: 0.5)),
      ),
      child: Column(
        children: [
          Icon(
            !hasFile
                ? (isImage
                    ? LucideIcons.image
                    : _mediaType == 'audio'
                        ? LucideIcons.music
                        : LucideIcons.fileVideo)
                : LucideIcons.checkCircle,
            size: 50,
            color: !hasFile ? Theme.of(context).primaryColor : Colors.green,
          ),
          const SizedBox(height: 20),
          const Text("TAP TO SELECT MEDIA", style: TextStyle(fontWeight: FontWeight.bold)),
          Text(
            hasFile
                ? displayName
                : (isImage
                    ? "Supports JPG, PNG, WebP, HEIC"
                    : _mediaType == 'audio'
                        ? "Supports MP3, M4A, WAV, OGG"
                        : "Supports MP4, MOV, WebM"),
            style: const TextStyle(color: Colors.grey, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressIndicator() {
    return Column(
      children: [
        LinearProgressIndicator(
          value: _progress,
          backgroundColor: Colors.grey.shade200,
          color: Theme.of(context).primaryColor,
          minHeight: 12,
          borderRadius: BorderRadius.circular(10),
        ),
        const SizedBox(height: 15),
        Text("Uploading: ${(_progress * 100).toInt()}%", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
      ],
    );
  }

  /// Notify church members of a new sermon (fire-and-forget).
  ///
  /// Uses the server-side `broadcast` action so ALL members are reached in one
  /// call (the previous per-member loop hit the 60/min rate limit and dropped
  /// everyone past ~60). `reference_id` makes the push deep-link to the sermon.
  void _notifySermonPublished(
    SupabaseClient client,
    String tenantId,
    String title, {
    String? sermonId,
  }) {
    try {
      client.functions.invoke('push-notifications', body: {
        'action': 'broadcast',
        'tenantId': tenantId,
        'title': 'New Sermon',
        'body': '"$title" has been published.',
        'data': {
          'type': 'sermon',
          if (sermonId != null && sermonId.isNotEmpty) 'reference_id': sermonId,
          'channel_id': 'coa_announcements',
        },
      });
    } catch (e) {
      debugPrint('Sermon push failed (non-fatal): $e');
    }
  }
}