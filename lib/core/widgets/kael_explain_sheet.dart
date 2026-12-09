import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Generates text with Kael AI through the `kael-ai` Edge Function.
///
/// [action] shapes the JSON response (`exegesis` / `summary` / `caption` etc.).
/// Returns `__RATE_LIMIT__` when throttled so the caller can offer a retry.
Future<String> kaelGenerate({
  required String prompt,
  String action = 'exegesis',
}) async {
  try {
    final res = await Supabase.instance.client.functions.invoke(
      'kael-ai',
      body: {'action': action, 'prompt': prompt},
    );
    final data = res.data as Map<String, dynamic>?;
    final text = (data?['response'] ?? '').toString().trim();
    return text.isEmpty
        ? 'Kael AI had nothing to add — seek the passage in context.'
        : text;
  } catch (e) {
    // 429 rate-limit surfaced with a friendly retry message.
    final message = e.toString().toLowerCase();
    final isRateLimit =
        message.contains('rate limit') || message.contains('429');
    if (isRateLimit) return '__RATE_LIMIT__';
    // Surface the SERVER's own message when present (e.g. the honest
    // "out of credits" notice for a 402) instead of a generic line that
    // hides the real cause.
    String? serverMessage;
    if (e is FunctionException) {
      // functions_client's FunctionException carries the response body in
      // `details` and the HTTP reason phrase in `reasonPhrase`; toString()
      // embeds both, so the combined string below catches it either way.
      final err = e.details ?? e.reasonPhrase;
      if (err is Map) {
        final m = err['error'] ?? err['message'];
        if (m != null) serverMessage = m.toString();
      } else if (err is String && err.trim().isNotEmpty) {
        serverMessage = err;
      }
    }
    final combined = '$message ${serverMessage ?? ''}'.toLowerCase();
    if (combined.contains('402') ||
        combined.contains('no remaining credits') ||
        combined.contains('out of credits') ||
        combined.contains('purchase pre-paid')) {
      return "Kael's AI service is out of credits right now - the platform team has been notified. Please try again later.";
    }
    if (serverMessage != null && serverMessage.trim().isNotEmpty) {
      return serverMessage;
    }
    return 'Kael AI is resting right now — please try again in a moment.';
  }
}

/// Shows a Kael AI result in a bottom sheet that NEVER closes on its own.
/// Root-cause fix for the "sheet disappears while I'm reading/scrolling" bug:
/// - [isDismissible] `false` and [enableDrag] `false`, so a stray barrier tap
///   or a drag can't dismiss it. Only the explicit CLOSE button pops the sheet
///   (the visual grip is decorative — it is not a drag target).
/// - The body is a dedicated `Flexible` + `SingleChildScrollView`, so scrolling
///   the result can never be interpreted as a sheet drag.
/// - The state lives in a real `StatefulWidget` (not a `StatefulBuilder` whose
///   builder re-ran `call()` and reset the `FutureBuilder` on every rebuild),
///   so the result is fetched once and stays put.
/// - The result is `SelectableText` (long-press to select) and every draft has
///   COPY / COPY ALL / REGENERATE, plus INSERT when [onInsert] is supplied.
Future<void> showKaelExplainSheet(
  BuildContext context, {
  required String prompt,
  String action = 'exegesis',
  String title = 'Kael AI',
  ValueChanged<String>? onInsert,
  String insertLabel = 'INSERT',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _KaelResultSheet(
      prompt: prompt,
      action: action,
      title: title,
      onInsert: onInsert,
      insertLabel: insertLabel,
    ),
  );
}

class _KaelResultSheet extends StatefulWidget {
  const _KaelResultSheet({
    required this.prompt,
    required this.action,
    required this.title,
    this.onInsert,
    this.insertLabel = 'INSERT',
  });

  final String prompt;
  final String action;
  final String title;
  final ValueChanged<String>? onInsert;
  final String insertLabel;

  @override
  State<_KaelResultSheet> createState() => _KaelResultSheetState();
}

/// Context-aware "Understand with Kael" help for the five bottom-navigation
/// tabs. Each entry supplies the sheet title and a starter prompt explaining
/// that tab's concepts (Home = the app, Sermons = the Word, Give = giving,
/// Connect = community, Profile = account).
class KaelTabHelp {
  final String title;
  final String prompt;
  const KaelTabHelp(this.title, this.prompt);
}

const Map<int, KaelTabHelp> kKaelTabHelp = {
  0: KaelTabHelp(
    'How Church On App works',
    'Give me a short, friendly tour of the Church On App home tab: what the '
        'quick actions are for, how giving, sermons, the Bible, the quiz and '
        'the Connect feed fit together, and one tip to get the most out of the '
        'app this week. Keep it to a few short bullet points.',
  ),
  1: KaelTabHelp(
    'Understand this sermon',
    'Help me understand a sermon passage in plain language: what the key '
        'themes and Bible references mean, the historical context, and one '
        'practical way to apply it. If I give a topic or preacher, explain '
        'their likely message too. Keep it warm and pastoral.',
  ),
  2: KaelTabHelp(
    'Understand giving',
    'Explain how giving works in Church On App: the difference between tithes '
        'and offerings, the biblical basis (Malachi 3:10, 2 Corinthians 9:7, '
        'Proverbs 3:9), how my giving record and receipts work, and how to '
        'give by Mobile Money. Encouraging, never guilt-inducing.',
  ),
  3: KaelTabHelp(
    'Understand Connect',
    'Explain the Connect tab: what Communities and Groups are for, how to '
        'post and share stories, how follow/followers work, and how to find '
        'and join a community in my church. Give me three easy first steps.',
  ),
  4: KaelTabHelp(
    'Understand my account',
    'Explain my Profile tab: what Church Coins are and how to earn and spend '
        'them, how my church subscription works, and what the account, '
        'notification and security settings do. Keep it simple and practical.',
  ),
};

/// One consistent "Draft with Kael" action for EVERY posting/creation surface
/// (social posts, stories, klips, products, events, prayer requests, testimonies,
/// jobs, fundraising, flyers, sermon uploads, community/ministry descriptions…).
///
/// Why a shared widget: the helper was previously hand-rolled per screen, so it
/// looked different in each flow and was missing from most of them. This keeps
/// the affordance identical everywhere and makes adding it a one-liner.
///
/// Drafts are NEVER auto-inserted — the sheet calls [onInsert] only when the
/// member explicitly taps INSERT / USE THIS.
class KaelDraftButton extends StatelessWidget {
  /// Prompt sent to Kael. Build it from the current field content so a partially
  /// typed draft is respected.
  final String prompt;

  /// Receives the chosen draft (already trimmed) to place into the field.
  final ValueChanged<String> onInsert;

  final String label;
  final String title;
  final String action;
  final String insertLabel;

  /// Horizontal padding for the row; defaults to a small inset.
  final EdgeInsetsGeometry? padding;

  /// Compact icon-only form for dense toolbars.
  final bool iconOnly;

  const KaelDraftButton({
    super.key,
    required this.prompt,
    required this.onInsert,
    this.label = 'Draft with Kael',
    this.title = 'Kael AI writing helper',
    this.action = 'caption',
    this.insertLabel = 'USE THIS',
    this.padding,
    this.iconOnly = false,
  });

  void _open(BuildContext context) {
    showKaelExplainSheet(
      context,
      prompt: prompt,
      action: action,
      title: title,
      insertLabel: insertLabel,
      onInsert: onInsert,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (iconOnly) {
      return IconButton(
        tooltip: label,
        visualDensity: VisualDensity.compact,
        icon: const Icon(LucideIcons.sparkles, size: 18, color: Colors.amber),
        onPressed: () => _open(context),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => _open(context),
        icon: const Icon(LucideIcons.sparkles, size: 15, color: Colors.amber),
        label: Text(
          label,
          style: const TextStyle(
            color: Colors.amber,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
        style: TextButton.styleFrom(
          padding: padding ??
              const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }
}

/// A small, unobtrusive help affordance that opens Kael with the starter
/// prompt for [tabIndex] (Home/Sermons/Give/Connect/Profile). Drop it into an
/// AppBar's `actions` or the tab header.
class KaelTabHelpButton extends StatelessWidget {
  final int tabIndex;
  final Color? color;
  final String? contextHint;
  final bool showLabel;

  const KaelTabHelpButton({
    super.key,
    required this.tabIndex,
    this.color,
    this.contextHint,
    this.showLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    final help = kKaelTabHelp[tabIndex] ?? kKaelTabHelp[0]!;
    final accent = color ?? Colors.amber;
    final hint = (contextHint ?? '').trim();
    final prompt = hint.isEmpty ? help.prompt : '${help.prompt}\n\nContext: $hint';

    void open() => showKaelExplainSheet(
          context,
          action: 'exegesis',
          title: help.title,
          prompt: prompt,
        );

    if (!showLabel) {
      return IconButton(
        tooltip: 'Understand with Kael',
        icon: Icon(LucideIcons.sparkles, color: accent, size: 19),
        onPressed: open,
        visualDensity: VisualDensity.compact,
      );
    }
    return TextButton.icon(
      onPressed: open,
      icon: Icon(LucideIcons.sparkles, color: accent, size: 15),
      label: const Text(
        'Understand with Kael',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
      ),
      style: TextButton.styleFrom(foregroundColor: accent),
    );
  }
}

class _KaelResultSheetState extends State<_KaelResultSheet> {
  final List<String> _variants = [];
  bool _loading = false;
  bool _rateLimited = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _rateLimited = false;
    });
    final text =
        await kaelGenerate(prompt: widget.prompt, action: widget.action);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (text == '__RATE_LIMIT__') {
        _rateLimited = true;
      } else {
        _variants.add(text);
      }
    });
  }

  Future<void> _copy(String text, {String note = 'Copied to clipboard'}) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(note), duration: const Duration(seconds: 2)),
    );
  }

  void _insert(String text) {
    widget.onInsert?.call(text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Inserted into your field'),
        duration: Duration(seconds: 2),
      ),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final canInsert = widget.onInsert != null;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: const BoxDecoration(
        color: Color(0xFF151A2E),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 10),
          // Visual grip only — enableDrag is false so the sheet cannot be
          // dragged away while the user reads or scrolls the result.
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(LucideIcons.sparkles,
                      color: Colors.amber, size: 18),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
                if (_variants.isNotEmpty)
                  IconButton(
                    tooltip: 'Copy all',
                    icon: const Icon(LucideIcons.copy,
                        color: Colors.white70, size: 18),
                    onPressed: () => _copy(
                      _variants.join('\n\n———\n\n'),
                      note: 'All drafts copied',
                    ),
                  ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(LucideIcons.x, color: Colors.white70),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_rateLimited) _buildRateLimit(),
                  for (var i = 0; i < _variants.length; i++)
                    _buildVariant(i, _variants[i], canInsert),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 18),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              color: Colors.amber,
                              strokeWidth: 2,
                            ),
                          ),
                          SizedBox(width: 12),
                          Text(
                            'Kael AI is writing…',
                            style: TextStyle(color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _variants.isEmpty
                            ? null
                            : () => _copy(
                                  _variants.join('\n\n———\n\n'),
                                  note: 'All drafts copied',
                                ),
                        icon: const Icon(LucideIcons.copy, size: 16),
                        label: const Text('COPY ALL'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _loading ? null : _generate,
                        icon: const Icon(LucideIcons.refreshCw, size: 16),
                        label: const Text('REGENERATE'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.amber,
                          side: const BorderSide(color: Colors.amber),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'CLOSE',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVariant(int index, String text, bool canInsert) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_variants.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'DRAFT ${index + 1}',
                style: const TextStyle(
                  color: Colors.white38,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
            ),
          SelectableText(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: () => _copy(text, note: 'Draft copied'),
                icon: const Icon(LucideIcons.copy, size: 15),
                label: const Text('COPY'),
                style: TextButton.styleFrom(foregroundColor: Colors.amber),
              ),
              if (canInsert)
                TextButton.icon(
                  onPressed: () => _insert(text),
                  icon: const Icon(LucideIcons.arrowDownToLine, size: 15),
                  label: Text(widget.insertLabel),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.greenAccent,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRateLimit() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(LucideIcons.clock, color: Colors.deepOrange, size: 16),
              SizedBox(width: 6),
              Text(
                'Kael AI is helping another member right now',
                style: TextStyle(
                  color: Colors.deepOrange,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Kael AI handles up to 10 requests per minute. Wait a few seconds and tap REGENERATE.',
            style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }
}
