import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:universal_io/io.dart';
import '../../../core/widgets/media_source_picker.dart';
import '../data/social_service.dart';
import '../data/testimony_service.dart';
import '../data/prayer_service.dart';
import '../data/user_activity_service.dart';
import '../../../core/providers/profile_provider.dart';

class CreateSocialPostScreen extends ConsumerStatefulWidget {
  const CreateSocialPostScreen({super.key});

  @override
  ConsumerState<CreateSocialPostScreen> createState() => _CreateSocialPostScreenState();
}

class _PickedImage {
  final Uint8List? bytes;
  final String name;

  /// Already-hosted image URL (paste-URL mode) — used directly, no upload.
  final String? url;
  const _PickedImage({this.bytes, required this.name, this.url});
}

/// Single video/audio attachment for a post (images use [_PickedImage] list).
class _ComposerMedia {
  final MediaKind kind;
  final Uint8List? bytes;
  final String? path;
  final String name;

  /// Already-hosted URL (paste-URL mode).
  final String? url;
  const _ComposerMedia({
    required this.kind,
    this.bytes,
    this.path,
    required this.name,
    this.url,
  });
}

class _CreateSocialPostScreenState extends ConsumerState<CreateSocialPostScreen> {
  final TextEditingController _controller = TextEditingController();
  bool _isPosting = false;
  List<_PickedImage> _selectedImages = [];
  _ComposerMedia? _media;
  String _postType = "Social"; // Social, Testimony, Prayer
  String _backgroundStyle = 'theme';

  void _setMedia(_ComposerMedia media) {
    setState(() {
      _media = media;
      _selectedImages = [];
    });
  }

  Future<void> _pickMediaFile(MediaKind kind) async {
    try {
      final result = await FilePicker.pickFiles(
        type: kind == MediaKind.video ? FileType.video : FileType.audio,
        withData: true,
      );
      final f = result?.files.single;
      if (f == null) return;
      if (!mounted) return;
      _setMedia(_ComposerMedia(
        kind: kind,
        bytes: f.bytes,
        path: (!kIsWeb && (f.path ?? '').isNotEmpty) ? f.path : null,
        name: f.name,
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Could not pick media: $e')));
    }
  }

  Future<void> _pickFromUrl(MediaKind kind) async {
    final url = await showMediaSourceSheet(
      context,
      title: kind == MediaKind.video
          ? 'Post video'
          : kind == MediaKind.audio
              ? 'Post audio'
              : 'Post image',
      folder: 'social',
      allowImage: kind == MediaKind.image || kind == MediaKind.file,
      allowVideo: kind == MediaKind.video || kind == MediaKind.file,
      allowAudio: kind == MediaKind.audio || kind == MediaKind.file,
    );
    if (url == null || !mounted) return;
    final effectiveKind =
        kind == MediaKind.file ? mediaKindForUrl(url) : kind;
    if (effectiveKind == MediaKind.image) {
      setState(() {
        _media = null;
        _selectedImages = [
          ..._selectedImages,
          _PickedImage(name: _urlFileName(url), url: url),
        ];
      });
    } else if (effectiveKind == MediaKind.video ||
        effectiveKind == MediaKind.audio) {
      _setMedia(
        _ComposerMedia(kind: effectiveKind, name: _urlFileName(url), url: url),
      );
    }
  }

  String _urlFileName(String url) =>
      Uri.tryParse(url)?.pathSegments.lastOrNull ?? 'media';

  Future<String?> _resolveComposerMedia() async {
    final media = _media;
    if (media == null) return null;
    if (media.url != null) return media.url;
    final r2 = ref.read(r2ServiceProvider);
    final ext = media.name.contains('.')
        ? media.name.split('.').last.toLowerCase()
        : (media.kind == MediaKind.video ? 'mp4' : 'mp3');
    final path =
        'social/post_${DateTime.now().millisecondsSinceEpoch}.$ext';
    if (media.path != null) {
      // Streamed from disk — no whole-file RAM buffer for phone videos.
      return r2.uploadLargeFile(File(media.path!), path);
    }
    final bytes = media.bytes;
    if (bytes == null) return null;
    final limit = media.kind == MediaKind.video
        ? 100 * 1024 * 1024
        : 64 * 1024 * 1024;
    if (bytes.length > limit) {
      throw Exception(
        media.kind == MediaKind.video
            ? 'Video exceeds the 100MB limit'
            : 'Audio exceeds the 64MB limit',
      );
    }
    final ctype = switch (ext) {
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mp4' || 'm4v' => 'video/mp4',
      'wav' => 'audio/wav',
      'ogg' => 'audio/ogg',
      'aac' => 'audio/aac',
      'm4a' => 'audio/mp4',
      _ => media.kind == MediaKind.video ? 'video/mp4' : 'audio/mpeg',
    };
    return r2.uploadBytes(bytes, path, contentType: ctype);
  }

  Future<void> _pickImages(ImageSource source) async {
    final picker = ImagePicker();
    try {
      if (source == ImageSource.camera) {
        final picked = await picker.pickImage(source: source, imageQuality: 70, maxWidth: 1080, maxHeight: 1080);
        if (picked != null) {
          final bytes = await picked.readAsBytes();
          if (!mounted) return;
          setState(() => _selectedImages = [_PickedImage(bytes: bytes, name: picked.name)]);
        }
      } else {
        final picked = await picker.pickMultiImage(imageQuality: 70);
        if (picked.isNotEmpty) {
          final images = <_PickedImage>[];
          for (final p in picked) {
            images.add(_PickedImage(bytes: await p.readAsBytes(), name: p.name));
          }
          if (!mounted) return;
          setState(() => _selectedImages = images);
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not pick image: $e')));
    }
  }

  Future<void> _handlePost() async {
    if (_controller.text.trim().isEmpty &&
        _selectedImages.isEmpty &&
        _media == null) {
      return;
    }
    setState(() => _isPosting = true);

    try {
      List<String> uploadedUrls = [];
      String? singleMediaUrl;
      String? singleMediaType;

      if (_media != null) {
        if (_postType != 'Social') {
          throw Exception(
            'Video/audio attachments are for Church Social posts — switch the post type or remove the media.',
          );
        }
        singleMediaUrl = await _resolveComposerMedia();
        if (singleMediaUrl == null) {
          throw Exception(
            R2Service.lastError ?? 'Media upload failed. Please retry.',
          );
        }
        singleMediaType = _media!.kind.name;
      }

      if (_selectedImages.isNotEmpty) {
        final r2 = ref.read(r2ServiceProvider);
        int uploadFailed = 0;
        for (final image in _selectedImages) {
          if (image.url != null) {
            uploadedUrls.add(image.url!);
            continue;
          }
          final ext = image.name.contains('.') ? image.name.split('.').last.toLowerCase() : 'jpg';
          final fileName = "social_${DateTime.now().millisecondsSinceEpoch}_${uploadedUrls.length}.$ext";
          final url = await r2.uploadBytes(image.bytes!, "social/$fileName", contentType: 'image/${ext == "jpg" ? "jpeg" : ext}');
          if (url != null) {
            uploadedUrls.add(url);
          } else {
            uploadFailed++;
          }
        }
        if (uploadFailed > 0 && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text("$uploadFailed image(s) failed to upload. ${uploadedUrls.isEmpty ? 'Posting without images.' : 'Posting with ${uploadedUrls.length} image(s).'}"),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }

      final mediaUrl = singleMediaUrl ??
          (uploadedUrls.isNotEmpty ? uploadedUrls.first : null);
      if (_postType == "Social") {
        final hasMedia = mediaUrl != null || uploadedUrls.isNotEmpty;
        await ref.read(socialServiceProvider).createPost(
          content: _controller.text,
          mediaUrl: mediaUrl,
          images: uploadedUrls,
          mediaType: singleMediaType ??
              (uploadedUrls.isNotEmpty ? 'image' : 'text'),
          backgroundStyle: hasMedia ? null : _backgroundStyle,
        );
        ref.invalidate(socialPostsProvider);
      } else if (_postType == "Testimony") {
        await ref.read(testimonyServiceProvider).submitTestimony(
          _controller.text,
          mediaUrl,
        );
        ref.invalidate(testimonyStreamProvider);
      } else if (_postType == "Prayer") {
        await ref.read(prayerServiceProvider).submitPrayer(
          _controller.text,
          "general",
          "public",
          false,
        );
        ref.invalidate(prayerStreamProvider);
      }
      
      final activity = ref.read(userActivityServiceProvider);
      if (_postType == "Social") {
        activity.logActivity(type: ActivityType.socialPosted, description: "Posted on Church Social", coinsEarned: 5);
      } else if (_postType == "Testimony") {
        activity.logActivity(type: ActivityType.testimonyShared, description: "Shared a testimony", coinsEarned: 10);
      } else if (_postType == "Prayer") {
        activity.logActivity(type: ActivityType.prayerPosted, description: "Posted a prayer request", coinsEarned: 3);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Posted successfully as $_postType!"),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Post failed: $e"), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _isPosting = false);
    }
  }

  String get _hintText {
    switch (_postType) {
      case "Testimony":
        return "What miracle has God done today?";
      case "Prayer":
        return "What are we interceding for?";
      default:
        return "What is on your mind? Share an edifying word...";
    }
  }

  /// Opens Kael AI with a context-aware drafting prompt. The user can COPY a
  /// draft or INSERT it into the post body — never auto-inserted.
  void _draftWithKael() {
    final topic = _controller.text.trim();
    final kind = _postType == "Testimony"
        ? 'testimony'
        : _postType == "Prayer"
            ? 'prayer request'
            : 'social post';
    final prompt =
        'Write one short, uplifting caption for a church $kind${topic.isNotEmpty ? ' about "$topic"' : ' that encourages faith and community'}. '
        'Keep it under 220 characters, warm and encouraging, with light use of emojis. Return only the caption text with no preamble.';
    showKaelExplainSheet(
      context,
      action: 'caption',
      title: 'Kael AI caption drafts',
      prompt: prompt,
      insertLabel: 'USE THIS',
      onInsert: (text) {
        _controller.text = text;
        setState(() {});
      },
    );
  }

  static const Map<String, List<Color>> _bgPresets = {
    'theme': [],
    'sunrise': [Color(0xFFFFDA03), Color(0xFFFFA000)],
    'ocean': [Color(0xFF0F766E), Color(0xFF38BDF8)],
    'royal': [Color(0xFF312E81), Color(0xFF7C3AED)],
    'rose': [Color(0xFFBE123C), Color(0xFFF97316)],
    'forest': [Color(0xFF14532D), Color(0xFF22C55E)],
    'night': [Color(0xFF0F172A), Color(0xFF334155)],
  };

  BoxDecoration? _composerBg(ThemeData theme) {
    final hasMedia = _selectedImages.isNotEmpty || _media != null;
    if (_postType != 'Social' || hasMedia) return null;
    final key = _backgroundStyle;
    if (key == 'theme') {
      return BoxDecoration(
        gradient: LinearGradient(
          colors: [theme.colorScheme.primary, theme.colorScheme.secondary],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
      );
    }
    final colors = _bgPresets[key];
    if (colors == null || colors.isEmpty) return null;
    return BoxDecoration(
      gradient: LinearGradient(colors: colors, begin: Alignment.topLeft, end: Alignment.bottomRight),
      borderRadius: BorderRadius.circular(16),
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider).value;
    final types = ["Social", "Testimony", "Prayer"];

    final hasDraft = _controller.text.trim().isNotEmpty || _selectedImages.isNotEmpty || _isPosting;

    return PopScope(
      canPop: !hasDraft,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text("Discard Draft?"),
            content: const Text(
              "You have an unsaved post draft in progress. Discarding will erase your text and attached images.",
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text("KEEP EDITING"),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                child: const Text("DISCARD DRAFT"),
              ),
            ],
          ),
        );
        if (confirm == true && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text("Create $_postType", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        actions: [
          TextButton(
            onPressed: _isPosting ? null : _handlePost,
            child: _isPosting 
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Text("POST", style: TextStyle(fontWeight: FontWeight.w900, color: Theme.of(context).primaryColor)),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              children: [
                Builder(
                  builder: (context) {
                    final avatarUrl = profile?.avatarUrl;
                    final hasAvatar = avatarUrl != null && avatarUrl.isNotEmpty;
                    final name = profile?.name ?? 'K';
                    final initial = name.isNotEmpty ? name[0].toUpperCase() : 'K';
                    return CircleAvatar(
                      backgroundColor: const Color(0xFF1A1A1A),
                      child: hasAvatar
                          ? ClipOval(child: AppImage(avatarUrl, width: 48, height: 48, fit: BoxFit.cover))
                          : Text(
                              initial,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                            ),
                    );
                  },
                ),
                const SizedBox(width: 15),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(profile?.name ?? "Partner", style: const TextStyle(fontWeight: FontWeight.bold)),
                    Text("Posting to public feed", style: TextStyle(color: Colors.grey.shade500, fontSize: 11)),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 15),
            // Pill Type Selector
            SizedBox(
              height: 40,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: types.length,
                itemBuilder: (context, index) {
                  final type = types[index];
                  final isSelected = _postType == type;
                  return GestureDetector(
                    onTap: () => setState(() => _postType = type),
                    child: Container(
                      margin: const EdgeInsets.only(right: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: isSelected ? Colors.amber : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(20),
                        border: isSelected ? Border.all(color: Colors.amber.shade700, width: 1) : null,
                      ),
                      child: Center(
                        child: Text(
                          type.toUpperCase(),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: isSelected ? Colors.black : Colors.grey.shade600,
                            fontSize: 11,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const Divider(height: 30),
            if (_media != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: Stack(
                  children: [
                    _media!.url != null
                        ? MediaPreview(url: _media!.url!, height: 150)
                        : SizedBox(
                            height: 90,
                            child: Center(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _media!.kind == MediaKind.video
                                        ? LucideIcons.film
                                        : LucideIcons.music,
                                    size: 26,
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      _media!.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: GestureDetector(
                        onTap: () => setState(() => _media = null),
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.close, color: Colors.white, size: 14),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_selectedImages.isNotEmpty)
              SizedBox(
                height: 120,
                child: Stack(
                  children: [
                    ListView.builder(
                      scrollDirection: Axis.horizontal,
                      itemCount: _selectedImages.length,
                      itemBuilder: (context, index) {
                        return Stack(
                          children: [
                            Container(
                              width: 120,
                              height: 120,
                              margin: const EdgeInsets.only(right: 8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                image: _selectedImages[index].url == null
                                    ? DecorationImage(
                                        image: MemoryImage(
                                          _selectedImages[index].bytes!,
                                        ),
                                        fit: BoxFit.cover,
                                      )
                                    : null,
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: _selectedImages[index].url != null
                                  ? AppImage(
                                      _selectedImages[index].url!,
                                      width: 120,
                                      height: 120,
                                      fit: BoxFit.cover,
                                    )
                                  : null,
                            ),
                            Positioned(
                              top: 4, right: 12,
                              child: GestureDetector(
                                onTap: () => setState(() => _selectedImages.removeAt(index)),
                                child: Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                                  child: const Icon(Icons.close, color: Colors.white, size: 14),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            if (_postType == 'Social' && _selectedImages.isEmpty && _media == null) ...[
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final entry in _bgPresets.entries)
                      GestureDetector(
                        onTap: () => setState(() => _backgroundStyle = entry.key),
                        child: Container(
                          width: 36,
                          height: 36,
                          margin: const EdgeInsets.only(right: 10),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: entry.key == 'theme'
                                ? LinearGradient(colors: [Theme.of(context).colorScheme.primary, Theme.of(context).colorScheme.secondary])
                                : (entry.value.isEmpty ? null : LinearGradient(colors: entry.value)),
                            color: entry.value.isEmpty && entry.key != 'theme' ? Colors.grey.shade300 : null,
                            border: Border.all(
                              color: _backgroundStyle == entry.key ? Colors.black : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: entry.key == 'theme'
                              ? const Icon(Icons.auto_awesome, size: 16, color: Colors.white)
                              : null,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              child: Container(
                width: double.infinity,
                padding: _composerBg(Theme.of(context)) != null ? const EdgeInsets.all(20) : EdgeInsets.zero,
                decoration: _composerBg(Theme.of(context)),
                child: TextField(
                  controller: _controller,
                  maxLines: null,
                  style: TextStyle(
                    fontSize: _composerBg(Theme.of(context)) != null ? 24 : 18,
                    fontWeight: _composerBg(Theme.of(context)) != null ? FontWeight.w700 : FontWeight.normal,
                    color: _composerBg(Theme.of(context)) != null ? Colors.white : Theme.of(context).colorScheme.onSurface,
                  ),
                  textAlign: _composerBg(Theme.of(context)) != null ? TextAlign.center : TextAlign.start,
                  decoration: InputDecoration(
                    hintText: _hintText,
                    hintStyle: TextStyle(
                      color: _composerBg(Theme.of(context)) != null ? Colors.white70 : null,
                    ),
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _draftWithKael,
                icon: const Icon(LucideIcons.sparkles, size: 16, color: Colors.amber),
                label: const Text(
                  'Draft with Kael',
                  style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 20),
              decoration: const BoxDecoration(border: Border(top: BorderSide(color: Colors.black12))),
              child: Row(
                children: [
                  IconButton(icon: Icon(LucideIcons.camera, color: Theme.of(context).primaryColor), onPressed: () => _pickImages(ImageSource.camera)),
                  IconButton(icon: const Icon(LucideIcons.image, color: Colors.green), onPressed: () => _pickImages(ImageSource.gallery)),
                  IconButton(icon: const Icon(LucideIcons.video, color: Colors.deepPurple), tooltip: 'Add video', onPressed: () => _pickMediaFile(MediaKind.video)),
                  IconButton(icon: const Icon(LucideIcons.music, color: Colors.teal), tooltip: 'Add audio', onPressed: () => _pickMediaFile(MediaKind.audio)),
                  IconButton(icon: const Icon(LucideIcons.link2, color: Colors.blueGrey), tooltip: 'Add media URL', onPressed: () => _pickFromUrl(MediaKind.file)),
                  IconButton(icon: const Icon(LucideIcons.mapPin, color: Colors.red), onPressed: () {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text("Location tag coming soon"), duration: Duration(seconds: 2)),
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  }
}


