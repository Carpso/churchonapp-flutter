from pathlib import Path

tmp = Path(r"C:\Users\User\AppData\Local\Temp\opencode")
p = Path('lib/features/home/presentation/sermon_library_screen.dart')
s = p.read_text(encoding='utf-8')


def rep(old, new, count=1):
    global s
    assert old in s, old[:100]
    s = s.replace(old, new, count)


# ── imports ────────────────────────────────────────────────────────────────
rep(
    "import 'package:church_on_app/core/widgets/shimmer_loader.dart';",
    "import 'package:church_on_app/core/widgets/shimmer_loader.dart';\n"
    "import 'package:church_on_app/core/widgets/premium_ui.dart';\n"
    "import 'package:church_on_app/core/config/app_constants.dart';",
)

# ── state fields: request token ────────────────────────────────────────────
rep(
    "  int _offset = 0;\n  static const int _limit = 10;",
    "  int _offset = 0;\n  // Guards against a stale response overwriting a newer category filter.\n  int _requestId = 0;\n  static const int _limit = 10;",
)

# ── _loadSermons: reset offset + drop stale responses ──────────────────────
old_load = """  Future<void> _loadSermons() async {
    final service = ref.read(sermonServiceProvider);
    try {
      final batch = await service.fetchLatestSermons(
        category: _selectedCategory == "All" ? null : _selectedCategory,
      );
      if (mounted) {
        setState(() {
          _sermons = batch;
          _hasMore = batch.length >= _limit;
          _isLoading = false;
          _loadError = false;
        });
      }
    } catch (e) {
      debugPrint('Sermon library load failed: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadError = true;
        });
      }
    }
  }"""
new_load = """  Future<void> _loadSermons() async {
    final service = ref.read(sermonServiceProvider);
    final requestId = ++_requestId;
    try {
      final batch = await service.fetchLatestSermons(
        category: _selectedCategory == "All" ? null : _selectedCategory,
      );
      if (mounted && requestId == _requestId) {
        setState(() {
          _sermons = batch;
          // A fresh filter starts pagination from the top again.
          _offset = 0;
          _hasMore = batch.length >= _limit;
          _isLoading = false;
          _loadError = false;
        });
      }
    } catch (e) {
      debugPrint('Sermon library load failed: $e');
      if (mounted && requestId == _requestId) {
        setState(() {
          _isLoading = false;
          _loadError = true;
        });
      }
    }
  }"""
rep(old_load, new_load)

# ── build → load more ──────────────────────────────────────────────────────
start = s.find("  @override\n  Widget build(BuildContext context) {\n    super.build(context);")
end = s.find("  void _openSermon(Sermon sermon) {")
assert start > 0 and end > start, (start, end)
s = s[:start] + (tmp / 'sermon_a.txt').read_text(encoding='utf-8') + s[end:]

# ── hero card + sermon card (+ skeleton) ───────────────────────────────────
start = s.find("  Widget _buildHeroCard(Sermon sermon) {")
marker = "\n}\n\nclass _LiveBadge extends StatefulWidget {"
end = s.find(marker)
assert start > 0 and end > start, (start, end)
rest = s[end + len(marker):]  # starts at "class _LiveBadge ..."
s = s[:start] + (tmp / 'sermon_b.txt').read_text(encoding='utf-8').rstrip('\n') + "\n\n" + rest

p.write_text(s, encoding='utf-8')
print('ok')
