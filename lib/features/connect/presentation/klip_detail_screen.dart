import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';

import 'package:church_on_app/core/services/deep_links.dart';

/// Single-Klip screen reached from a shared link or a notification
/// (`/klips/:id`).
///
/// It used to select `url` and `caption` from `klips` - columns that do not
/// exist - so PostgREST rejected the whole query and EVERY deep link showed
/// "Klip not found". It now reads the real columns and presents the same
/// identity the feed does (author, KLIP badge, caption, Amens/comments).
class KlipDetailScreen extends StatefulWidget {
  final String klipId;
  const KlipDetailScreen({super.key, required this.klipId});

  @override
  State<KlipDetailScreen> createState() => _KlipDetailScreenState();
}

class _KlipDetailScreenState extends State<KlipDetailScreen> {
  VideoPlayerController? _vc;
  Map<String, dynamic>? _klip;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetchKlip();
  }

  Future<void> _fetchKlip() async {
    try {
      final data = await Supabase.instance.client
          .from('klips')
          .select(
              'id, video_url, description, user_name, user_avatar, amen_count, comments_count, is_audio, created_at')
          .eq('id', widget.klipId)
          .maybeSingle();
      if (!mounted) return;
      setState(() => _klip = data);
      if (data != null) _initVideo();
    } catch (e) {
      debugPrint('Failed to fetch klip: $e');
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    }
    if (mounted) setState(() => _isLoading = false);
  }

  void _initVideo() {
    final url = _klip?['video_url']?.toString() ?? '';
    if (url.isEmpty) return;
    _vc = VideoPlayerController.networkUrl(Uri.parse(url))
      ..initialize().then((_) {
        if (!mounted) return;
        setState(() {});
        _vc?.play();
        _vc?.setLooping(true);
      }).catchError((Object e) {
        debugPrint('Klip video init failed: $e');
        if (mounted) setState(() {});
      });
  }

  void _share() {
    final caption = _klip?['description']?.toString() ?? '';
    final author = _klip?['user_name']?.toString() ?? 'a church leader';
    SharePlus.instance.share(ShareParams(
      text: 'Watch this Klip from $author on Church On App!\n$caption\n\n'
          '${DeepLinks.klip(widget.klipId)}',
    ));
  }

  @override
  void dispose() {
    _vc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final klip = _klip;
    final isAudio = klip?['is_audio'] == true;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Row(
          children: [
            Icon(LucideIcons.video, color: Color(0xFFFFD700), size: 18),
            SizedBox(width: 8),
            Text("Klip", style: TextStyle(color: Colors.white)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Share',
            icon: const Icon(LucideIcons.share2, color: Colors.white),
            onPressed: klip == null ? null : _share,
          ),
        ],
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))
          : klip == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(LucideIcons.videoOff,
                            size: 56, color: Colors.white38),
                        const SizedBox(height: 12),
                        const Text("Klip not found",
                            style: TextStyle(color: Colors.white, fontSize: 16)),
                        if (_error != null) ...[
                          const SizedBox(height: 6),
                          Text(_error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Colors.white38, fontSize: 11)),
                        ],
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: _vc != null && _vc!.value.isInitialized
                            ? AspectRatio(
                                aspectRatio: _vc!.value.aspectRatio.isFinite &&
                                        _vc!.value.aspectRatio > 0
                                    ? _vc!.value.aspectRatio
                                    : 16 / 9,
                                child: VideoPlayer(_vc!),
                              )
                            : isAudio
                                ? const Icon(LucideIcons.music,
                                    size: 90, color: Color(0xFFFFD700))
                                : const Icon(LucideIcons.video,
                                    size: 90, color: Colors.white24),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  klip['user_name']?.toString() ?? 'Church leader',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w900,
                                      fontSize: 14),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFD700),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text('KLIP',
                                    style: TextStyle(
                                        color: Colors.black,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.5)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            klip['description']?.toString() ?? '',
                            style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 14,
                                height: 1.4),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              const Icon(LucideIcons.flame,
                                  color: Color(0xFFFFD700), size: 16),
                              const SizedBox(width: 4),
                              Text('${klip['amen_count'] ?? 0} Amens',
                                  style: const TextStyle(
                                      color: Colors.white54, fontSize: 12)),
                              const SizedBox(width: 16),
                              const Icon(LucideIcons.messageSquare,
                                  color: Colors.white54, size: 15),
                              const SizedBox(width: 4),
                              Text('${klip['comments_count'] ?? 0} comments',
                                  style: const TextStyle(
                                      color: Colors.white54, fontSize: 12)),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }
}
