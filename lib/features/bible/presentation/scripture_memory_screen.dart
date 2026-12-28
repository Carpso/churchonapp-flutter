import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/features/bible/data/bible_service.dart';
import 'package:church_on_app/features/bible/data/bible_translations.dart';
import 'package:church_on_app/features/bible/data/study_settings_provider.dart';
import '../data/memory_verses_data.dart' as memory_data;

class ScriptureMemoryScreen extends ConsumerStatefulWidget {
  const ScriptureMemoryScreen({super.key});

  @override
  ConsumerState<ScriptureMemoryScreen> createState() => _ScriptureMemoryScreenState();
}

class _ScriptureMemoryScreenState extends ConsumerState<ScriptureMemoryScreen> {
  final List<memory_data.MemoryVerse> _verses = List.from(memory_data.memoryVerses);

  double _hideLevel = 0.0; // 0.0 to 1.0
  int _page = 0;

  String _applyMask(String original, double level) {
    if (level <= 0.0) return original;
    final words = original.split(' ');
    final toHideCount = (words.length * level).round().clamp(0, words.length);
    if (toHideCount == 0) return original;

    // Deterministic but DISTINCT indices. The old `(i * 7) % length` formula
    // could pick the same word twice, so fewer words were hidden than the
    // slider promised.
    final hidden = <int>{};
    var seed = 7;
    var guard = 0;
    while (hidden.length < toHideCount && guard < words.length * 4) {
      seed = (seed * 31 + 17) % 101;
      hidden.add(seed % words.length);
      guard++;
    }
    for (final i in hidden) {
      words[i] = '____';
    }
    return words.join(' ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Scripture Memory", style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Theme.of(context).primaryColor,
        foregroundColor: Colors.black,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(
              '${_page + 1} / ${_verses.length}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                letterSpacing: 1,
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 25, vertical: 20),
              child: PageView.builder(
                itemCount: _verses.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (context, index) => _buildVerseCard(_verses[index]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVerseCard(memory_data.MemoryVerse verse) {
    final liveText = ref
        .watch(bibleReferenceTextProvider(verse.reference))
        .value;
    final displayText =
        (liveText != null && liveText.isNotEmpty) ? liveText : verse.text;
    final translation = ref.watch(studySettingsProvider).preferredTranslation;
    final maskedText = _applyMask(displayText, _hideLevel);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 5),
      padding: const EdgeInsets.all(30),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(30),
        boxShadow: [BoxShadow(color: Theme.of(context).primaryColor.withValues(alpha: 0.06), blurRadius: 15, offset: const Offset(0, 5))],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(LucideIcons.brain, color: Theme.of(context).primaryColor, size: 50),
          const SizedBox(height: 25),
          Text(verse.reference, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20, color: Theme.of(context).primaryColor)),
          const SizedBox(height: 4),
          Text(
            getTranslationShortName(translation),
            style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold, letterSpacing: 1),
          ),
          const SizedBox(height: 25),
          Expanded(
            child: SingleChildScrollView(
              child: Text(
                maskedText,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, height: 1.8, fontWeight: FontWeight.w500, fontStyle: FontStyle.italic, color: scheme.onSurface),
              ),
            ),
          ),
          const SizedBox(height: 30),
          const Text("Hide Words to Practice Recital", style: TextStyle(color: Colors.grey, fontSize: 11, fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Slider(
            value: _hideLevel,
            onChanged: (val) => setState(() => _hideLevel = val),
            activeColor: Theme.of(context).primaryColor,
            inactiveColor: scheme.surfaceContainerHighest,
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: const [
              Text("Easy", style: TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
              Text("By Heart", style: TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
            ],
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}
