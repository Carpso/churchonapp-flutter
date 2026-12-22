import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/widgets/app_error_view.dart';

/// Latest probe row per provider (`get_ai_health_latest`, staff only).
final aiHealthLatestProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final res = await Supabase.instance.client.rpc('get_ai_health_latest');
  return List<Map<String, dynamic>>.from(res as List);
});

/// Probe history for the summary provider (`get_ai_health_history`).
final aiHealthHistoryProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, int>(
        (ref, days) async {
  final res = await Supabase.instance.client
      .rpc('get_ai_health_history', params: {'p_days': days});
  return List<Map<String, dynamic>>.from(res as List);
});

/// COA console for Kael AI provider health.
///
/// The probe itself runs every 5 minutes from pg_cron (`ai-health-probe` ->
/// the `ai-health-check` Edge Function) and alerts staff on the first failure
/// and every 6th consecutive failure. This screen shows the recorded results
/// and lets staff run one probe on demand.
class AiHealthScreen extends ConsumerStatefulWidget {
  const AiHealthScreen({super.key});

  @override
  ConsumerState<AiHealthScreen> createState() => _AiHealthScreenState();
}

class _AiHealthScreenState extends ConsumerState<AiHealthScreen> {
  bool _probing = false;
  Map<String, dynamic>? _lastProbe;
  int _days = 7;

  Future<void> _runProbe() async {
    setState(() => _probing = true);
    try {
      final res = await Supabase.instance.client.functions
          .invoke('ai-health-check', method: HttpMethod.get, queryParameters: {'probe': '1'})
          .timeout(const Duration(seconds: 90));
      final data = res.data is Map
          ? Map<String, dynamic>.from(res.data as Map)
          : <String, dynamic>{};
      if (!mounted) return;
      setState(() => _lastProbe = data);
      ref.invalidate(aiHealthLatestProvider);
      ref.invalidate(aiHealthHistoryProvider(_days));
    } catch (e) {
      debugPrint('AI health probe failed: $e');
      if (mounted) {
        showAppSnackBar(context, 'Could not run the AI probe. Please try again.',
            status: AppStatus.error);
      }
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  String _ago(Object? ts) {
    final t = DateTime.tryParse(ts?.toString() ?? '')?.toLocal();
    if (t == null) return 'never';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final latestAsync = ref.watch(aiHealthLatestProvider);
    final historyAsync = ref.watch(aiHealthHistoryProvider(_days));

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('AI Health'),
        backgroundColor: theme.scaffoldBackgroundColor,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Run probe now',
            onPressed: _probing ? null : _runProbe,
            icon: _probing
                ? const SizedBox(
                    width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(LucideIcons.activity),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(aiHealthLatestProvider);
          ref.invalidate(aiHealthHistoryProvider(_days));
          await ref.read(aiHealthLatestProvider.future).catchError((_) => <Map<String, dynamic>>[]);
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
                ),
              ),
              child: Row(
                children: [
                  Icon(LucideIcons.info, size: 16, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Probed every 5 minutes: Workers AI first (free tier via our '
                      'Cloudflare Worker), HuggingFace as fallback. Staff are alerted '
                      'on the first failure and every 6th after that.',
                      style: TextStyle(fontSize: 11.5, height: 1.4, color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_lastProbe != null) ...[
              _resultCard(theme, _lastProbe!),
              const SizedBox(height: 14),
            ],
            Text('LATEST PER PROVIDER',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                )),
            const SizedBox(height: 8),
            latestAsync.when(
              data: (rows) {
                if (rows.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('No probe recorded yet. Tap the activity icon to run one.',
                        style: TextStyle(fontSize: 13, color: Colors.grey)),
                  );
                }
                return Column(
                  children: rows
                      .map((r) => _providerRow(theme, r))
                      .toList(),
                );
              },
              loading: () => const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => AppErrorView(
                error: e,
                onRetry: () => ref.invalidate(aiHealthLatestProvider),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Text('HISTORY',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                    )),
                const Spacer(),
                DropdownButton<int>(
                  value: _days,
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('24h', style: TextStyle(fontSize: 12))),
                    DropdownMenuItem(value: 7, child: Text('7 days', style: TextStyle(fontSize: 12))),
                    DropdownMenuItem(value: 30, child: Text('30 days', style: TextStyle(fontSize: 12))),
                  ],
                  onChanged: (v) => setState(() => _days = v ?? 7),
                ),
              ],
            ),
            const SizedBox(height: 8),
            historyAsync.when(
              data: (rows) {
                if (rows.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('No history in this window.',
                        style: TextStyle(fontSize: 13, color: Colors.grey)),
                  );
                }
                final okCount = rows.where((r) => r['ok'] == true).length;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${rows.length} probes · $okCount ok · '
                      '${rows.length - okCount} failed',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Simple status strip: newest first, one bar per probe.
                    Wrap(
                      spacing: 3,
                      runSpacing: 3,
                      children: rows.take(120).map((r) {
                        final ok = r['ok'] == true;
                        return Tooltip(
                          message:
                              '${_ago(r['created_at'])} · ${ok ? 'ok' : 'failed'}\n${r['detail'] ?? ''}',
                          child: Container(
                            width: 10,
                            height: 18,
                            decoration: BoxDecoration(
                              color: ok ? const Color(0xFF059669) : theme.colorScheme.error,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                );
              },
              loading: () => const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => AppErrorView(
                error: e,
                onRetry: () => ref.invalidate(aiHealthHistoryProvider(_days)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _providerRow(ThemeData theme, Map<String, dynamic> r) {
    final ok = r['ok'] == true;
    final provider = (r['provider'] ?? 'unknown').toString();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.colorScheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Icon(
            ok ? LucideIcons.checkCircle : LucideIcons.alertCircle,
            size: 18,
            color: ok ? const Color(0xFF059669) : theme.colorScheme.error,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  provider == 'summary' ? 'Overall' : provider,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                Text(
                  (r['detail'] ?? '').toString(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (r['latency_ms'] != null)
                Text('${r['latency_ms']} ms',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
              Text(_ago(r['created_at']),
                  style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurface.withValues(alpha: 0.5))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _resultCard(ThemeData theme, Map<String, dynamic> data) {
    final ok = data['ok'] == true;
    final degraded = data['degraded'] == true;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: (ok ? const Color(0xFF059669) : theme.colorScheme.error).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (ok ? const Color(0xFF059669) : theme.colorScheme.error).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ok ? (degraded ? 'Serving (degraded)' : 'All AI providers healthy') : 'AI providers DOWN',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 13,
              color: ok ? const Color(0xFF047857) : theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${data['detail'] ?? ''} · ${data['latency_ms'] ?? 0} ms',
            style: const TextStyle(fontSize: 11.5, height: 1.4),
          ),
          if (data['alerted'] == true)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Staff were notified.', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
            ),
        ],
      ),
    );
  }
}
