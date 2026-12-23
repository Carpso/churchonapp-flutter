import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../data/red_letter_data.dart';
import '../data/linked_scripture_data.dart';
import '../data/bible_service.dart';
import '../data/bible_books_service.dart';
import '../data/bible_book_model.dart';
import '../data/bible_translations.dart';
import '../data/bible_audio_r2.dart';
import '../data/verse_timeline.dart';
import '../data/study_settings_provider.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import '../data/biblical_atlas_data.dart';
import '../data/audio_bible_service.dart';
import '../data/bible_verse_service.dart';
import '../data/streak_service.dart';
import '../../notebook/presentation/notebook_screen.dart';
import '../../notebook/data/notebook_service.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/widgets/kael_explain_sheet.dart';
import '../../../core/widgets/church_map.dart';
import 'package:flutter_map/flutter_map.dart' show Marker;
import 'package:latlong2/latlong.dart';
import 'bible_audio_player.dart';
import 'scripture_audio_button.dart';
import 'study_plans_screen.dart';
import 'parallel_bible_screen.dart';
import 'verse_discussion_sheet.dart';
import '../../bible_study/presentation/bible_study_list_screen.dart';
import 'scripture_memory_screen.dart';
import 'deep_study_suite_screen.dart';

class BibleScreen extends ConsumerStatefulWidget {
  final String? initialBook;
  final int? initialChapter;
  final int? initialVerse;

  const BibleScreen({
    super.key,
    this.initialBook,
    this.initialChapter,
    this.initialVerse,
  });

  @override
  ConsumerState<BibleScreen> createState() => _BibleScreenState();
}

class _BibleScreenState extends ConsumerState<BibleScreen> {
  String selectedBook = "John";
  int selectedChapter = 1;
  int? selectedVerse;
  String selectedTranslation = "kjv";
  List<BibleBook> _allBooks = [];
  final ScrollController _verseScrollController = ScrollController();
  bool _hasScrolledToVerse = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(audioBibleServiceProvider).initialize();
      _loadReaderSettings();
      _loadBooks();
    });
  }

  void _loadReaderSettings() {
    final s = ref.read(studySettingsProvider);
    if (!mounted) return;
    setState(() {
      fontSize = s.fontSize;
      isDarkTheme = s.darkMode;
      showRedLetters = s.redLetters;
      if (BibleService.canResolve(s.preferredTranslation)) {
        selectedTranslation = s.preferredTranslation;
      }
    });
  }

  @override
  void dispose() {
    _verseScrollController.dispose();
    _recordedSeekVerse.dispose();
    super.dispose();
  }

  Future<void> _loadBooks() async {
    try {
      var books = await ref.read(bibleBooksProvider.future);
      // Self-heal the "only 2 books" corruption (stale cache with Genesis/John)
      // — the hardened BibleBooksService now rejects any non-66 cache and
      // repopulates from built-ins, but existing installs already have the bad
      // cache in SharedPreferences. Force a refresh when we detect it.
      if (books.length != 66) {
        debugPrint('BibleScreen: Detected ${books.length} books (expected 66) — force refreshing');
        try {
          books = await ref.read(bibleBooksRefreshProvider(true).future);
        } catch (_) {
          // refresh provider also self-heals — if even that fails, the service
          // returns its 66 built-ins, so we will have a full canon anyway.
        }
      }
      if (!mounted) return;
      setState(() {
        _allBooks = books.length == 66 ? books : books; // always set what we have
        if (widget.initialBook != null) {
          selectedBook = widget.initialBook!;
          selectedChapter = widget.initialChapter ?? 1;
          selectedVerse = widget.initialVerse;
        } else {
          _restoreReadingPosition();
        }
      });
      if (books.length != 66 && mounted) {
        debugPrint('BibleScreen: Still ${books.length} books after refresh — showing built-in fallback will apply on next load');
      }
    } catch (e) {
      debugPrint('BibleScreen _loadBooks failed: $e');
      if (!mounted) return;
      // Last resort: the service's built-ins are 66 and never fail — surface
      // an empty state that lets the user retry.
      setState(() => _allBooks = []);
    }
  }

  Future<void> _restoreReadingPosition() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedBook = prefs.getString('bible_last_book');
      final savedChapter = prefs.getInt('bible_last_chapter') ?? 1;
      final savedTranslation = prefs.getString('bible_last_translation');
      if (!mounted) return;
      setState(() {
        if (savedBook != null && _allBooks.any((b) => b.name == savedBook)) {
          selectedBook = savedBook;
          selectedChapter = savedChapter;
        }
        if (savedTranslation != null) {
          // A translation that can no longer be resolved (e.g. a stale NKJV/NLT
          // selection before those were DB-seeded, or a removed R2 folder) would
          // leave the reader stuck on "No content found" — force KJV instead.
          selectedTranslation = BibleService.canResolve(savedTranslation)
              ? savedTranslation
              : BibleService.fallbackTranslation;
        }
      });
    } catch (e) {
      debugPrint('Bible restore position failed: $e');
    }
  }

  Future<void> _persistReadingPosition() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('bible_last_book', selectedBook);
      await prefs.setInt('bible_last_chapter', selectedChapter);
      await prefs.setString('bible_last_translation', selectedTranslation);
    } catch (e) {
      debugPrint('Bible persist position failed: $e');
    }
    // Keep the reading streak in sync with actual Bible reading (not just
    // study-plan completion). updateReadingStreak() is date-guarded server-side.
    try {
      await ref.read(profileProvider.notifier).updateReadingStreak();
    } catch (e) {
      debugPrint('Reading streak update failed (non-fatal): $e');
    }
  }

  void _scrollToVerse(int verse) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_verseScrollController.hasClients) return;
      const double estimatedItemHeight = 60.0;
      final double offset = (verse - 1) * estimatedItemHeight;
      final double maxScroll = _verseScrollController.position.maxScrollExtent;
      _verseScrollController.animateTo(
        offset.clamp(0, maxScroll),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    });
  }

  bool isStudyPaneOpen = false;
  double fontSize = 18.0;
  bool isDarkTheme = false;
  bool showRedLetters = true;
  int _activeBottomTab = 0;
  int _bookSelectorTab = 0;
  bool _showAudioPlayer = false;
  /// Request channel to the [BibleAudioPlayer]: set to a verse number to start
  /// the recorded KJV read-along at that verse ("Play from here"). The player
  /// clears it once consumed.
  final ValueNotifier<int?> _recordedSeekVerse = ValueNotifier<int?>(null);
  // Verse currently being read aloud (read-along highlight), or null.
  int? _readingVerse;
  final Set<String> _highlightedVerses = {};
  final GlobalKey _verseImageKey = GlobalKey();

  int get _maxChapter {
        try {
          return _allBooks.firstWhere((b) => b.name == selectedBook).chapters;
        } catch (_) {
          // Before books load, don't allow navigating to chapter 150 on a 4-chapter book
          return 1;
        }
      }

  @override
  Widget build(BuildContext context) {
    // Wire audio bible + streak services into bible feature lifecycle
    ref.watch(audioBibleServiceProvider);
    ref.watch(streakServiceProvider);

    return Scaffold(
      backgroundColor: isDarkTheme
          ? const Color(0xFF121212)
          : Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: GestureDetector(
          onTap: _showBookSelector,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Theme.of(context).primaryColor.withValues(alpha: 0.22)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.bookOpen, size: 14, color: Theme.of(context).primaryColor),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    "$selectedBook $selectedChapter",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w900, color: Theme.of(context).primaryColor, fontSize: 14),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(LucideIcons.chevronDown, size: 14, color: Theme.of(context).primaryColor),
              ],
            ),
          ),
        ),
        // Keep the bar to THREE actions: eight icon buttons overflowed past
        // the screen edges on a phone (the title chip was squeezed to nothing).
        // Everything else lives in the overflow menu below.
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.search),
            onPressed: _showSearchDialog,
            tooltip: 'Search',
          ),
          IconButton(
            icon: const Icon(LucideIcons.sparkles, color: Colors.amber),
            onPressed: () => showKaelExplainSheet(
              context,
              action: 'exegesis',
              prompt:
                  'Give a warm, pastoral explanation of $selectedBook chapter $selectedChapter in 3-4 sentences. Highlight the key theme, brief historical context, and one practical takeaway for a believer today.',
            ),
            tooltip: "Ask Kael",
          ),
          PopupMenuButton<String>(
            icon: const Icon(LucideIcons.moreVertical),
            tooltip: 'More',
            onSelected: (value) {
              switch (value) {
                case 'study':
                  _showStudyHub();
                case 'parallel':
                  _openParallelReader();
                case 'memory':
                  Navigator.push(context, MaterialPageRoute(builder: (_) => const ScriptureMemoryScreen()));
                case 'atlas':
                  _showBiblicalAtlas();
                case 'appearance':
                  _showAppearanceSettings();
                case 'voice':
                  _voiceSearch();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'study', child: ListTile(leading: Icon(LucideIcons.listTodo), title: Text('Study Plans'), contentPadding: EdgeInsets.zero, dense: true)),
              PopupMenuItem(value: 'parallel', child: ListTile(leading: Icon(LucideIcons.columns), title: Text('Parallel Reader'), contentPadding: EdgeInsets.zero, dense: true)),
              PopupMenuItem(value: 'memory', child: ListTile(leading: Icon(LucideIcons.brain), title: Text('Scripture Memory'), contentPadding: EdgeInsets.zero, dense: true)),
              PopupMenuItem(value: 'atlas', child: ListTile(leading: Icon(LucideIcons.map), title: Text('Biblical Atlas'), contentPadding: EdgeInsets.zero, dense: true)),
              PopupMenuItem(value: 'appearance', child: ListTile(leading: Icon(LucideIcons.type), title: Text('Appearance'), contentPadding: EdgeInsets.zero, dense: true)),
              PopupMenuItem(value: 'voice', child: ListTile(leading: Icon(LucideIcons.mic), title: Text('Voice Search'), contentPadding: EdgeInsets.zero, dense: true)),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Row(
            children: [
              Expanded(child: _buildBibleContent()),
              if (isStudyPaneOpen && MediaQuery.sizeOf(context).width >= 640)
                _buildStudyPane(),
            ],
          ),
          // On narrow screens the study pane overlays the reader instead of
          // fighting the Expanded child for width (which caused a RenderFlex
          // overflow / blank page).
          if (isStudyPaneOpen && MediaQuery.sizeOf(context).width < 640)
            Positioned.fill(child: _buildStudyPane()),
        ],
      ),
      bottomNavigationBar: _buildBottomToolbar(),
    );
  }

  Widget _buildBibleContent() {
    return ref
        .watch(
          bibleChapterProvider(
            '$selectedTranslation|$selectedBook|$selectedChapter',
          ),
        )
        .when(
          data: (verses) {
            if (verses.isEmpty) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.bookOpen,
                      size: 50,
                      color: Colors.grey[300],
                    ),
                    const SizedBox(height: 15),
                    const Text(
                      "No content found",
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      "$selectedBook $selectedChapter",
                      style: const TextStyle(color: Colors.grey),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      BibleService.canResolve(selectedTranslation)
                          ? "Check your connection and retry."
                          : "This translation is not available yet — try KJV.",
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                    const SizedBox(height: 15),
                    if (selectedTranslation != BibleService.fallbackTranslation)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ElevatedButton.icon(
                          icon: const Icon(LucideIcons.bookOpen, size: 18),
                          onPressed: () {
                            setState(() {
                              selectedTranslation =
                                  BibleService.fallbackTranslation;
                              _persistReadingPosition();
                            });
                            ref
                                .read(studySettingsProvider.notifier)
                                .setTranslation(BibleService.fallbackTranslation);
                          },
                          label: const Text("SWITCH TO KJV"),
                        ),
                      ),
                    ElevatedButton(
                      onPressed: () => ref.invalidate(
                        bibleChapterProvider(
                          '$selectedTranslation|$selectedBook|$selectedChapter',
                        ),
                      ),
                      child: const Text("RETRY"),
                    ),
                  ],
                ),
              );
            }
            if (widget.initialVerse != null && !_hasScrolledToVerse) {
              _hasScrolledToVerse = true;
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _scrollToVerse(widget.initialVerse!),
              );
            }
            return Column(
              children: [
                // Book title being read — prominently shows name of the bible book currently open
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 6),
                  child: Center(
                    child: Text(
                      selectedBook,
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Theme.of(context).colorScheme.onSurface, letterSpacing: 0.3),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                // Chapter navigator
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Explicit book picker — always visible, large hit area for small phones
                      OutlinedButton.icon(
                        onPressed: _showBookSelector,
                        icon: Icon(LucideIcons.bookOpen, size: 14, color: Theme.of(context).primaryColor),
                        label: Text(
                          _allBooks.isEmpty ? 'Books…' : '${_allBooks.length} Books',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Theme.of(context).primaryColor),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: Theme.of(context).primaryColor.withValues(alpha: 0.22)),
                          backgroundColor: Theme.of(context).primaryColor.withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        icon: const Icon(LucideIcons.chevronLeft, size: 20),
                        onPressed: selectedChapter > 1
                            ? () => setState(() {
                                selectedChapter--;
                                _persistReadingPosition();
                              })
                            : null,
                      ),
                      GestureDetector(
                        onTap: _showChapterSelector,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: Text(
                            "$selectedBook $selectedChapter",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Colors.amber.shade800,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(LucideIcons.chevronRight, size: 20),
                        onPressed: selectedChapter < _maxChapter
                            ? () => setState(() {
                                selectedChapter++;
                                _persistReadingPosition();
                              })
                            : null,
                      ),
                    ],
                  ),
                ),
                // Audio player — toggled from Audio tab
                if (_showAudioPlayer)
                  BibleAudioPlayer(
                    bookName: selectedBook,
                    bookAbbrev:
                        kjvBookAbbrevs[selectedBook] ??
                        selectedBook.toLowerCase(),
                    chapter: selectedChapter,
                    totalChapters: _maxChapter,
                    translationCode: selectedTranslation,
                    verses: verses,
                    seekVerse: _recordedSeekVerse,
                    onVerseChange: (verse) {
                      if (!mounted) return;
                      setState(() => _readingVerse = verse);
                      _scrollToVerse(verse);
                    },
                    onChapterChange: (ch) => setState(() {
                      selectedChapter = ch;
                      _readingVerse = null;
                      _persistReadingPosition();
                    }),
                  ),
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final bookOrder = _bookOrderFor(selectedBook);
                      final chapterNotes = bookOrder == null
                          ? const <VerseNote>[]
                          : ref
                                  .watch(
                                    verseNotesProvider((
                                      bookId: bookOrder,
                                      chapter: selectedChapter,
                                      verse: null,
                                    )),
                                  )
                                  .value ??
                              const <VerseNote>[];
                      return ListView.builder(
                        controller: _verseScrollController,
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                        itemCount: verses.length + 1,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 18, top: 6),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '$selectedBook $selectedChapter',
                                    style: TextStyle(
                                      fontSize: 30,
                                      fontWeight: FontWeight.w800,
                                      fontFamily: 'Georgia',
                                      color: isDarkTheme ? Colors.white : const Color(0xFF1F2937),
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    selectedTranslation.toUpperCase(),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.6,
                                      color: Theme.of(context).primaryColor,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Divider(color: isDarkTheme ? Colors.white12 : Colors.black12, height: 1),
                                ],
                              ),
                            );
                          }
                          final v = verses[index - 1];
                          final key = "${v.chapter}:${v.verse}";
                          final notesForVerse = chapterNotes.where((n) => n.verse == v.verse);
                          final hasBookmark = notesForVerse.any((n) => n.isBookmark);
                          final hasFavorite = notesForVerse.any((n) => n.isFavorite);
                          final hasLiked = notesForVerse.any((n) => n.isLiked);
                          final hasNote = notesForVerse.any((n) => n.note.trim().isNotEmpty);
                          final isHighlighted = bookOrder != null
                              ? hasFavorite
                              : _highlightedVerses.contains(key);
                          final isRedLetter = showRedLetters &&
                              isRedLetterVerse(selectedBook, v.chapter, v.verse);
                          return GestureDetector(
                            onTap: () async {
                              if (_activeBottomTab == 0) {
                                final saved = bookOrder != null && hasFavorite;
                                if (bookOrder == null) {
                                  setState(() {
                                    if (_highlightedVerses.contains(key)) {
                                      _highlightedVerses.remove(key);
                                    } else {
                                      _highlightedVerses.add(key);
                                    }
                                  });
                                } else {
                                  // AWAIT the write before invalidating. The old
                                  // code fired setVerseFlag and refetched in the
                                  // same tick, so the refetch raced the insert and
                                  // the verse never rendered as highlighted.
                                  final messenger = ScaffoldMessenger.of(context);
                                  final result = await ref
                                      .read(bibleVerseServiceProvider)
                                      .setVerseFlag(
                                        bookId: bookOrder,
                                        chapter: v.chapter,
                                        verse: v.verse,
                                        isFavorite: !saved,
                                      );
                                  if (!mounted) return;
                                  ref.invalidate(verseNotesProvider((
                                    bookId: bookOrder,
                                    chapter: selectedChapter,
                                    verse: null,
                                  )));
                                  ref.invalidate(verseNotesProvider((
                                    bookId: bookOrder,
                                    chapter: selectedChapter,
                                    verse: v.verse,
                                  )));
                                  messenger.showSnackBar(
                                    SnackBar(
                                      content: Text(result == null
                                          ? 'Could not save the highlight — check your connection'
                                          : (!saved
                                              ? 'Highlighted ${v.chapter}:${v.verse}'
                                              : 'Highlight removed')),
                                      backgroundColor:
                                          result == null ? Colors.orange : null,
                                      duration: const Duration(seconds: 1),
                                    ),
                                  );
                                }
                              } else {
                                _showVerseDetail(v);
                              }
                            },
                            onLongPress: () => _showVerseDetail(v),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: _readingVerse == v.verse
                                    ? Colors.amber.withValues(alpha: isDarkTheme ? 0.30 : 0.24)
                                    : (isHighlighted
                                          ? Colors.amber.withValues(alpha: isDarkTheme ? 0.18 : 0.14)
                                          : (isDarkTheme
                                                ? Colors.white.withValues(alpha: 0.03)
                                                : Colors.white.withValues(alpha: 0.55))),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: _readingVerse == v.verse
                                      ? Colors.amber
                                      : (isHighlighted
                                            ? Colors.amber.withValues(alpha: 0.35)
                                            : (isDarkTheme ? Colors.white10 : Colors.black.withValues(alpha: 0.04))),
                                  width: _readingVerse == v.verse ? 1.4 : 1,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 28,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        '${v.verse}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800,
                                          color: isHighlighted
                                              ? Colors.amber.shade700
                                              : Theme.of(context).primaryColor.withValues(alpha: 0.85),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: RichText(
                                      text: TextSpan(
                                        children: [
                                          TextSpan(
                                            text: v.text,
                                            style: TextStyle(
                                              color: isRedLetter
                                                  ? (isDarkTheme
                                                      ? const Color(0xFFE56666)
                                                      : const Color(0xFFB71C1C))
                                                  : (isDarkTheme
                                                      ? Colors.white.withValues(alpha: 0.92)
                                                      : const Color(0xFF1F2937)),
                                              fontSize: fontSize,
                                              height: 1.75,
                                              fontFamily: 'Georgia',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (hasBookmark || hasFavorite || hasNote || hasLiked)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 6, top: 2),
                                      child: Column(
                                        children: [
                                          if (hasBookmark)
                                            Icon(LucideIcons.bookmark, size: 13, color: Theme.of(context).primaryColor),
                                          if (hasFavorite)
                                            Icon(LucideIcons.heart, size: 13, color: Theme.of(context).primaryColor.withValues(alpha: 0.75)),
                                          if (hasLiked)
                                            Icon(LucideIcons.thumbsUp, size: 13, color: Theme.of(context).primaryColor.withValues(alpha: 0.65)),
                                          if (hasNote)
                                            Icon(LucideIcons.stickyNote, size: 13, color: Theme.of(context).primaryColor.withValues(alpha: 0.55)),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            );
          },
          loading: () => const Center(
            child: CircularProgressIndicator(color: Colors.amber),
          ),
          error: (e, s) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(LucideIcons.wifiOff, size: 40, color: Colors.grey),
                const SizedBox(height: 10),
                const Text(
                  "Failed to load chapter",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 5),
                Text(
                  "$e",
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 15),
                ElevatedButton(
                  onPressed: () => ref.invalidate(
                    bibleChapterProvider(
                      '$selectedTranslation|$selectedBook|$selectedChapter',
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber,
                  ),
                  child: const Text(
                    "RETRY",
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
  }

  void _showVerseDetail(BibleVerse verse) {
    final reference = "$selectedBook ${verse.chapter}:${verse.verse}";
    final bookOrder = _bookOrderFor(selectedBook);
    final fullText = "${verse.text}\n— $reference";

    Future<void> deleteNote() async {
      final messenger = ScaffoldMessenger.of(context);
      if (bookOrder == null) return;
      final service = ref.read(bibleVerseServiceProvider);
      // Fetch the existing note for this verse and remove it entirely
      // (toggle-off for highlights/bookmarks + explicit delete).
      final notes = await service.fetchVerseNotes(
        bookId: bookOrder,
        chapter: verse.chapter,
      );
      final mine = notes.where((n) =>
          n.verse == verse.verse &&
          (n.note.trim().isNotEmpty ||
              n.isBookmark ||
              n.isFavorite ||
              n.isLiked));
      var deletedAny = false;
      for (final n in mine) {
        final ok = await service.deleteVerseNote(n.id);
        if (ok) deletedAny = true;
      }
      ref.invalidate(
        verseNotesProvider((
          bookId: bookOrder,
          chapter: verse.chapter,
 verse: null,)),
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text(deletedAny ? "Removed" : "Nothing saved on this verse yet"),
          backgroundColor: deletedAny ? Colors.green : Colors.orange,
          duration: const Duration(seconds: 1),
        ),
      );
    }

    void saveNote(
      String label, {
      bool? isBookmark,
      bool? isFavorite,
      bool? isLiked,
      String? noteText,
    }) async {
      final messenger = ScaffoldMessenger.of(context);
      if (bookOrder == null) {
        messenger.showSnackBar(
          SnackBar(
            content: Text("$label saved locally"),
            backgroundColor: Colors.orange,
            duration: const Duration(seconds: 1),
          ),
        );
        return;
      }
      final service = ref.read(bibleVerseServiceProvider);
      if (noteText != null) {
        // Saving a note must PRESERVE existing highlight/bookmark/like flags
        // (the old addVerseNote defaulted them to false and wiped them).
        final existing = await service.fetchVerseNotes(
          bookId: bookOrder,
          chapter: verse.chapter,
        );
        final mine = existing
            .where((n) => n.verse == verse.verse)
            .toList();
        final n = mine.isEmpty ? null : mine.first;
        await service.addVerseNote(
          bookId: bookOrder,
          chapter: verse.chapter,
          verse: verse.verse,
          note: noteText,
          isBookmark: n?.isBookmark ?? false,
          isFavorite: n?.isFavorite ?? false,
          isLiked: n?.isLiked ?? false,
        );
      } else {
        await service.setVerseFlag(
          bookId: bookOrder,
          chapter: verse.chapter,
          verse: verse.verse,
          isBookmark: isBookmark,
          isFavorite: isFavorite,
          isLiked: isLiked,
        );
      }
      ref.invalidate(
        verseNotesProvider((
          bookId: bookOrder,
          chapter: verse.chapter,
 verse: null,)),
      );
      ref.invalidate(
        verseNotesProvider((
          bookId: bookOrder,
          chapter: verse.chapter,
          verse: verse.verse,
        )),
      );
      messenger.showSnackBar(
        SnackBar(
          content: Text("$label saved"),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 1),
        ),
      );
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          final verseNotes = bookOrder == null
              ? const <VerseNote>[]
              : ref
                      .watch(
                        verseNotesProvider((
                          bookId: bookOrder,
                          chapter: verse.chapter,
                          verse: verse.verse,
                        )),
                      )
                      .value ??
                  const <VerseNote>[];
          final existingNote = verseNotes.isEmpty ? null : verseNotes.first;
          final isBookmarked = existingNote?.isBookmark ?? false;
          final isFavorited = existingNote?.isFavorite ?? false;
          final isLiked = existingNote?.isLiked ?? false;
          final parallelCodes = ['kjv', 'web', 'asv', 'bbe', 'ylt']
              .where((c) => c != selectedTranslation && BibleService.canResolve(c))
              .toList();

          // "Play from here": KJV chapters with a mapped R2 recording AND an
          // aligned verse timeline (verse-align) can start the recorded
          // read-along exactly at this verse. Hidden otherwise (honest: no
          // dead button where sync is not ready).
          final hasRecordedChapter =
              selectedTranslation.toLowerCase() == 'kjv' &&
                  kjvR2AudioUrlFor(selectedBook, verse.chapter) != null;
          final recordedTimeline = hasRecordedChapter
              ? ref
                  .watch(
                    verseTimelineProvider((
                      translation: 'kjv',
                      book: selectedBook,
                      chapter: verse.chapter,
                    )),
                  )
                  .value
              : null;
          final canPlayFromHere = recordedTimeline?.isNotEmpty == true;

          return Container(
            height: MediaQuery.of(context).size.height * 0.75,
            decoration: BoxDecoration(
              color: isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(30),
              ),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(22, 16, 22, 30),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        RepaintBoundary(
                          key: _verseImageKey,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color(0xFFFFF8E1),
                                  Color(0xFFFFEB3B),
                                ],
                              ),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: Colors.amber.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        reference,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 20,
                                          color: Color(0xFF3E2723),
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(
                                          alpha: 0.7,
                                        ),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        selectedTranslation.toUpperCase(),
                                        style: const TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFFB71C1C),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  verse.text,
                                  style: TextStyle(
                                    fontSize: 17,
                                    height: 1.6,
                                    fontStyle: FontStyle.italic,
                                    fontFamily: 'Georgia',
                                    color: showRedLetters &&
                                            isRedLetterVerse(
                                                selectedBook,
                                                verse.chapter,
                                                verse.verse)
                                        ? const Color(0xFFB71C1C)
                                        : const Color(0xFF3E2723),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    const Icon(
                                      LucideIcons.bookOpen,
                                      size: 14,
                                      color: Color(0xFF795548),
                                    ),
                                    const SizedBox(width: 6),
                                    const Text(
                                      'Church On App',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF795548),
                                      ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '$reference · '
                                      '${selectedTranslation.toUpperCase()}',
                                      style: const TextStyle(
                                        fontSize: 10,
                                        color: Color(0xFF795548),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            ScriptureAudioButton(
                              reference: reference,
                              text: verse.text,
                              iconColor: Theme.of(context).primaryColor,
                              iconSize: 20,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Listen',
                              style: TextStyle(
                                color: Theme.of(context).primaryColor,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 28),
                        const Text(
                          'ACTIONS',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            letterSpacing: 1.5,
                            color: Colors.grey,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            if (canPlayFromHere)
                              _actionChip(
                                LucideIcons.playCircle,
                                'Play from here',
                                Colors.deepOrange,
                                onTap: () {
                                  if (!mounted) return;
                                  _recordedSeekVerse.value = null;
                                  _recordedSeekVerse.value = verse.verse;
                                  setState(() {
                                    _showAudioPlayer = true;
                                    _activeBottomTab = 3;
                                  });
                                },
                              ),
                            _actionChip(
                              isFavorited
                                  ? LucideIcons.heartOff
                                  : LucideIcons.highlighter,
                              isFavorited ? 'Unhighlight' : 'Highlight',
                              Colors.amber,
                              onTap: () => saveNote(
                                isFavorited
                                    ? 'Highlight removed'
                                    : 'Highlight',
                                isFavorite: !isFavorited,
                              ),
                            ),
                            _actionChip(
                              LucideIcons.thumbsUp,
                              isLiked ? 'Liked' : 'Like',
                              Colors.blue,
                              onTap: () => saveNote(
                                isLiked ? 'Like removed' : 'Liked',
                                isLiked: !isLiked,
                              ),
                            ),
                            _actionChip(
                              LucideIcons.messagesSquare,
                              'Discuss',
                              Colors.teal,
                              onTap: () => showVerseDiscussion(
                                context,
                                bookName: selectedBook,
                                chapter: verse.chapter,
                                verse: verse.verse,
                              ),
                            ),
                            _actionChip(
                              LucideIcons.copy,
                              "Copy",
                              Theme.of(context).primaryColor,
                              onTap: () async {
                                final messenger =
                                    ScaffoldMessenger.of(context);
                                await Clipboard.setData(
                                  ClipboardData(text: fullText),
                                );
                                messenger.showSnackBar(
                                  const SnackBar(content: Text("Verse copied")),
                                );
                              },
                            ),
                            _actionChip(
                              LucideIcons.share2,
                              "Share",
                              Colors.green,
                              onTap: () {
                                SharePlus.instance
                                    .share(ShareParams(text: fullText));
                              },
                            ),
                            _actionChip(
                              LucideIcons.church,
                              "Pray",
                              Theme.of(context).primaryColor.withValues(alpha: 0.85),
                              onTap: () => _showPraySheet(reference, verse.text),
                            ),
                            _actionChip(
                              LucideIcons.bookmark,
                              isBookmarked ? 'Bookmarked' : "Bookmark",
                              Theme.of(context).primaryColor.withValues(alpha: 0.7),
                              onTap: () =>
                                  saveNote(
                                    isBookmarked ? 'Bookmark removed' : "Bookmark",
                                    isBookmark: !isBookmarked,
                                  ),
                            ),
                            _actionChip(
                              LucideIcons.pencil,
                              "Note",
                              Colors.orange,
                              onTap: () {
                                _showNoteDialog(
                                  reference,
                                  verse.text,
                                  saveNote,
                                );
                              },
                            ),
                            GestureDetector(
                              onTap: () async {
                                final messenger =
                                    ScaffoldMessenger.of(context);
                                // Capture BEFORE closing the sheet — the
                                // boundary is disposed once we pop.
                                Uint8List? bytes;
                                try {
                                  final boundary = _verseImageKey
                                      .currentContext
                                      ?.findRenderObject()
                                      as RenderRepaintBoundary?;
                                  if (boundary != null) {
                                    final ratio = MediaQuery.devicePixelRatioOf(context);
                                    final image = await boundary.toImage(
                                      pixelRatio: ratio,
                                    );
                                    final data = await image.toByteData(
                                      format: ui.ImageByteFormat.png,
                                    );
                                    bytes = data?.buffer.asUint8List();
                                  }
                                } catch (_) {}
                                if (bytes == null) {
                                  messenger.showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not create verse image',
                                      ),
                                    ),
                                  );
                                  return;
                                }
                                if (context.mounted) {
                                  Navigator.pop(context);
                                }
                                await SharePlus.instance.share(
                                  ShareParams(
                                    files: [
                                      XFile.fromData(
                                        bytes,
                                        mimeType: 'image/png',
                                        name: 'verse.png',
                                      ),
                                    ],
                                    text: reference,
                                  ),
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.purple.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(15),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.image,
                                      size: 16,
                                      color: Colors.purple,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      "Image",
                                      style: TextStyle(
                                        color: Colors.purple,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (verseNotes.any((n) =>
                                n.note.trim().isNotEmpty ||
                                n.isBookmark ||
                                n.isFavorite ||
                                n.isLiked))
                              _actionChip(
                                LucideIcons.trash2,
                                'Delete',
                                Colors.red,
                                onTap: deleteNote,
                              ),
                          ],
                        ),
                        if (verseNotes.any((n) => n.note.trim().isNotEmpty)) ...[
                          const SizedBox(height: 22),
                          const Text(
                            'YOUR NOTES',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 11,
                              letterSpacing: 1.5,
                              color: Colors.grey,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ...verseNotes
                              .where((n) => n.note.trim().isNotEmpty)
                              .map(
                                (n) => Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.withValues(
                                      alpha: 0.08,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: Colors.orange.withValues(
                                        alpha: 0.2,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    n.note,
                                    style: const TextStyle(fontSize: 14),
                                  ),
                                ),
                              ),
                        ],
                        const SizedBox(height: 22),
                        const Text(
                          'PARALLEL TRANSLATIONS',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            letterSpacing: 1.5,
                            color: Colors.grey,
                          ),
                        ),
                        const SizedBox(height: 10),
                        for (final code in parallelCodes) ...[
                          _buildParallelTile(code, verse),
                          const SizedBox(height: 10),
                        ],
                        const SizedBox(height: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: _openParallelReader,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              vertical: 12,
                              horizontal: 16,
                            ),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .primaryColor
                                  .withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: Theme.of(context)
                                    .primaryColor
                                    .withValues(alpha: 0.35),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.columns,
                                  size: 16,
                                  color: Theme.of(context).primaryColor,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Open Parallel Reader',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    color: Theme.of(context).primaryColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        const Text(
                          'CROSS REFERENCES',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            letterSpacing: 1.5,
                            color: Colors.grey,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (bookOrder == null)
                          const Text(
                            'Unavailable',
                            style: TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          )
                        else
                          ref
                              .watch(
                                verseCrossReferencesProvider({
                                  'bookId': bookOrder,
                                  'chapter': verse.chapter,
                                  'verse': verse.verse,
                                  'verseText': verse.text,
                                  'allowAiFallback': true,
                                }),
                              )
                              .when(
                                data: (refs) => refs.isEmpty
                                    ? const Text(
                                        'No cross-references found',
                                        style: TextStyle(
                                          color: Colors.grey,
                                          fontSize: 12,
                                        ),
                                      )
                                    : Wrap(
                                        spacing: 8,
                                        runSpacing: 8,
                                        children: refs
                                            .map(
                                              (r) => GestureDetector(
                                                onTap: () {
                                                  Navigator.pop(context);
                                                  _openCrossReference(
                                                    r.targetRef,
                                                  );
                                                },
                                                child: Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 6,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: Theme.of(context)
                                                        .primaryColor
                                                        .withValues(
                                                          alpha: 0.1,
                                                        ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          20,
                                                        ),
                                                    border: Border.all(
                                                      color: Theme.of(context)
                                                          .primaryColor
                                                          .withValues(
                                                            alpha: 0.3,
                                                          ),
                                                    ),
                                                  ),
                                                  child: Text(
                                                    r.targetRef,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: Theme.of(context)
                                                          .primaryColor,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            )
                                            .toList(),
                                      ),
                                loading: () => const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: Center(
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                ),
                                error: (_, __) => const SizedBox.shrink(),
                              ),
                        const SizedBox(height: 14),
                        const Text(
                          'RELATED PASSAGES',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            letterSpacing: 1.5,
                            color: Colors.grey,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (builtInRelatedLinks(
                                selectedBook,
                                verse.chapter,
                                verse.verse)
                            .isEmpty)
                          const Text(
                            'No related passages',
                            style: TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          )
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: builtInRelatedLinks(
                              selectedBook,
                              verse.chapter,
                              verse.verse,
                            ).map(
                              (link) {
                                final teal = link.type == 'harmony'
                                    ? const Color(0xFF00897B)
                                    : const Color(0xFF6A1B9A);
                                final label = link.type == 'harmony'
                                    ? 'Parallel'
                                    : 'Prophecy';
                                return GestureDetector(
                                  onTap: () {
                                    Navigator.pop(context);
                                    _openLinked(
                                      link.bookmark,
                                      link.chapter,
                                      link.verse,
                                    );
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: teal.withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: teal.withValues(alpha: 0.3),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          LucideIcons.link2,
                                          size: 12,
                                          color: Color(0xFF6A1B9A),
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '$label · ${link.label}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: teal,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ).toList(),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildParallelTile(String code, BibleVerse verse) {
    return ref
        .watch(
          parallelVerseTextProvider({
            'translation': code,
            'book': selectedBook,
            'chapter': verse.chapter,
            'verse': verse.verse,
          }),
        )
        .when(
          data: (text) => text.trim().isEmpty
              ? const SizedBox.shrink()
              : Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: isDarkTheme
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.grey.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        code.toUpperCase(),
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 11,
                          letterSpacing: 1,
                          color: Colors.amber,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        text,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.5,
                          fontFamily: 'Georgia',
                          color: isDarkTheme
                              ? Colors.white70
                              : Colors.black87,
                        ),
                      ),
                    ],
                  ),
                ),
          loading: () => const SizedBox(
            height: 40,
            child: Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          error: (_, __) => const SizedBox.shrink(),
        );
  }

  void _openParallelReader() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ParallelBibleScreen(
          book: selectedBook,
          chapter: selectedChapter,
        ),
      ),
    );
  }

  void _openCrossReference(String targetRef) {
    final parts = targetRef.split(' ');
    if (parts.isEmpty) return;
    final bookAbbr = parts.sublist(0, parts.length - 1).join(' ');
    final cv = parts.last.split(':');
    final book = _allBooks
        .where(
          (b) =>
              b.abbreviation.toLowerCase() ==
              bookAbbr.toLowerCase(),
        )
        .firstOrNull;
    if (book == null) return;
    final chapter = int.tryParse(cv[0]);
    final verse = cv.length > 1 ? int.tryParse(cv[1].split('-').first) : null;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BibleScreen(
          initialBook: book.name,
          initialChapter: chapter ?? 1,
          initialVerse: verse,
        ),
      ),
    );
  }

  void _openLinked(String book, int chapter, int verse) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => BibleScreen(
          initialBook: book,
          initialChapter: chapter,
          initialVerse: verse,
        ),
      ),
    );
  }

  void _showPraySheet(String reference, String text) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PrayVerseSheet(
        reference: reference,
        text: text,
        isDarkTheme: isDarkTheme,
      ),
    );
  }

  int? _bookOrderFor(String bookName) {
    try {
      return _allBooks.firstWhere((b) => b.name == bookName).bookOrder;
    } catch (_) {
      return null;
    }
  }

  void _showNoteDialog(
    String reference,
    String verseText,
    void Function(
      String label, {
      bool? isBookmark,
      bool? isFavorite,
      bool? isLiked,
      String? noteText,
    })
    saveNote,
  ) {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text("Add Note — $reference"),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(hintText: "Your note..."),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            onPressed: () {
              final text = controller.text.trim();
              if (text.isEmpty) return;
              Navigator.pop(context);
              saveNote("Note", noteText: text);
            },
            child: const Text("Save"),
          ),
        ],
      ),
    );
  }

  Widget _actionChip(
    IconData icon,
    String label,
    Color color, {
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        Navigator.pop(context);
        Future.microtask(onTap);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStudyPane() {
    final screenW = MediaQuery.sizeOf(context).width;
    return Container(
      width: screenW < 640 ? double.infinity : 300,
      decoration: BoxDecoration(
        color: isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
        border: const Border(left: BorderSide(color: Colors.black12)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  "DEEP STUDY",
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                    letterSpacing: 1.5,
                  ),
                ),
                IconButton(
                  icon: const Icon(LucideIcons.x, size: 16),
                  onPressed: () => setState(() => isStudyPaneOpen = false),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 30),
              children: [
                _buildStudySection("READING", [
                  "$selectedBook $selectedChapter",
                  "Tap verses to highlight, long-press for details.",
                ]),
                const SizedBox(height: 18),
                // AI chapter summary — live via Kael.
                _StudySummaryCard(
                  book: selectedBook,
                  chapter: selectedChapter,
                ),
                const SizedBox(height: 18),
                _buildStudySection("QUICK TOOLS", [
                  "Exegesis & word study",
                  "Biblical atlas & locations",
                  "Cross-references (long-press a verse)",
                ]),
                const SizedBox(height: 12),
                _studyToolTile(LucideIcons.brain, "Word Study / Exegesis",
                    () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DeepStudySuiteScreen()))),
                _studyToolTile(LucideIcons.map, "Biblical Atlas",
                    () => _showBiblicalAtlas()),
                _studyToolTile(LucideIcons.brain, "Scripture Memory",
                    () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ScriptureMemoryScreen()))),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: () =>
                        context.push('/deep-study-suite'),
                    icon: const Icon(LucideIcons.layers, size: 16),
                    label: const Text("OPEN FULL SUITE"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).primaryColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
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

  Widget _studyToolTile(IconData icon, String label, VoidCallback onTap) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 17, color: Colors.amber.shade800),
      title: Text(label, style: const TextStyle(fontSize: 13)),
      trailing: const Icon(LucideIcons.chevronRight, size: 14, color: Colors.grey),
      onTap: onTap,
    );
  }

  void _shareCurrentChapter() {
    final state = ref.read(
      bibleChapterProvider(
        '$selectedTranslation|$selectedBook|$selectedChapter',
      ),
    );
    final verses = state.value;
    if (verses == null) return;
    final text = verses.map((v) => "${v.verse} ${v.text}").join('\n');
    final reference = "$selectedBook $selectedChapter ($selectedTranslation)";
    SharePlus.instance.share(ShareParams(text: "$reference\n\n$text"));
  }

  Widget _buildStudySection(String title, List<String> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 11,
            color: Colors.amber,
          ),
        ),
        const SizedBox(height: 10),
        ...items.map(
          (i) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              i,
              style: TextStyle(
                color: isDarkTheme ? Colors.white70 : Colors.black87,
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomToolbar() {
    final tabs = [
      {'icon': LucideIcons.highlighter, 'label': 'Highlight'},
      {'icon': LucideIcons.pencil, 'label': 'Notes'},
      {'icon': LucideIcons.share2, 'label': 'Share'},
      {'icon': LucideIcons.headphones, 'label': 'Audio'},
      {'icon': LucideIcons.bookOpen, 'label': 'Study'},
    ];

    return Container(
      padding: const EdgeInsets.only(bottom: 35, top: 12, left: 10, right: 10),
      decoration: BoxDecoration(
        color: isDarkTheme ? const Color(0xFF1A1A1A) : Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: List.generate(tabs.length, (i) {
          final isActive = _activeBottomTab == i;
          return GestureDetector(
            onTap: () {
              setState(() => _activeBottomTab = i);
              switch (i) {
                case 1: // Notes
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const NotebookScreen()),
                  );
                case 2: // Share
                  _shareCurrentChapter();
                case 3: // Audio — inline chapter player
                  setState(() => _showAudioPlayer = !_showAudioPlayer);
                  break;
                case 4: // Study
                  setState(() => isStudyPaneOpen = !isStudyPaneOpen);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: EdgeInsets.symmetric(
                horizontal: isActive ? 14 : 8,
                vertical: 6,
              ),
              decoration: isActive
                  ? BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(15),
                    )
                  : null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    tabs[i]['icon'] as IconData,
                    color: isActive
                        ? Colors.amber
                        : (isDarkTheme ? Colors.white60 : Colors.grey),
                    size: 20,
                  ),
                  if (isActive) ...[
                    const SizedBox(width: 6),
                    Text(
                      tabs[i]['label'] as String,
                      style: const TextStyle(
                        color: Colors.amber,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
      ),
    );
  }

  void _showBiblicalAtlas() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return Container(
        height: MediaQuery.of(context).size.height * 0.75,
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Biblical Atlas',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: scheme.onSurface),
                ),
                IconButton(
                  icon: Icon(LucideIcons.x, color: scheme.onSurface),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Explore biblical locations and key places from Scripture',
              style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.6), fontSize: 13),
            ),
            const Divider(height: 24),
            Expanded(
              child: ListView.builder(
                itemCount: biblicalLocations.length,
                itemBuilder: (_, i) {
                  final loc = biblicalLocations[i];
                  return ListTile(
                    onTap: () {
                      Navigator.pop(ctx);
                      _openAtlasLocation(loc);
                    },
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        LucideIcons.mapPin,
                        color: Colors.amber,
                        size: 18,
                      ),
                    ),
                    title: Text(
                      loc.name,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      loc.era,
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: Text(
                      '${loc.latitude.toStringAsFixed(2)}, ${loc.longitude.toStringAsFixed(2)}',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
      },
    );
  }

  /// Opens a real map at a biblical location. The atlas list had NO tap
  /// handler at all, so "Biblical Atlas" showed a list that could never open
  /// a map.
  void _openAtlasLocation(BiblicalLocation loc) {
    final point = LatLng(loc.latitude, loc.longitude);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(loc.name),
          ),
          body: Column(
            children: [
              Expanded(
                child: ChurchMap(
                  center: point,
                  zoom: 9,
                  showPin: true,
                  initialPinPosition: point,
                  showSavePin: false,
                  markers: [
                    Marker(
                      point: point,
                      width: 46,
                      height: 46,
                      child: const Icon(LucideIcons.mapPin, color: Colors.amber, size: 40),
                    ),
                  ],
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(loc.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                    const SizedBox(height: 4),
                    Text(loc.era, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                    const SizedBox(height: 8),
                    Text(loc.description, style: const TextStyle(fontSize: 12)),
                    if (loc.scriptureRefs.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(loc.scriptureRefs.join(' · '),
                          style: TextStyle(fontSize: 11, color: Theme.of(context).primaryColor, fontWeight: FontWeight.bold)),
                    ],
                    const SizedBox(height: 8),
                    Text('${loc.latitude.toStringAsFixed(3)}, ${loc.longitude.toStringAsFixed(3)}',
                        style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBookSelector() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => Container(
          height: MediaQuery.of(context).size.height * 0.8,
          decoration: BoxDecoration(
            color: isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          ),
          padding: const EdgeInsets.all(25),
          child: Column(
            children: [
              const Text(
                "SELECT BOOK",
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
              const SizedBox(height: 5),
              Text(
                "${_allBooks.length} books",
                style: TextStyle(
                  color: _allBooks.length == 66 ? Colors.grey : Colors.orange,
                  fontSize: 12,
                  fontWeight: _allBooks.length == 66 ? FontWeight.normal : FontWeight.bold,
                ),
              ),
              if (_allBooks.length != 66)
                Container(
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    children: [
                      const Icon(LucideIcons.alertTriangle, size: 16, color: Colors.orange),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Only ${_allBooks.length}/66 books loaded — tap to fix',
                          style: const TextStyle(fontSize: 11, color: Colors.orange, fontWeight: FontWeight.w600),
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          Navigator.pop(context);
                          try {
                            await ref.read(bibleBooksRefreshProvider(true).future);
                          } catch (_) {}
                          await _loadBooks();
                          if (mounted) _showBookSelector();
                        },
                        child: const Text('FIX', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              const Divider(height: 20),
              // OT / NT tabs
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setModalState(() => _bookSelectorTab = 0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: _bookSelectorTab == 0
                              ? Colors.amber.withValues(alpha: 0.2)
                              : Colors.amber.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                          border: _bookSelectorTab == 0
                              ? Border.all(color: Colors.amber, width: 1.5)
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            "Old Testament",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: _bookSelectorTab == 0
                                  ? Colors.amber.shade800
                                  : Colors.amber,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setModalState(() => _bookSelectorTab = 1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        decoration: BoxDecoration(
                          color: _bookSelectorTab == 1
                              ? Theme.of(context).primaryColor.withValues(alpha: 0.2)
                              : Theme.of(context).primaryColor.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                          border: _bookSelectorTab == 1
                              ? Border.all(color: Theme.of(context).primaryColor, width: 1.5)
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            "New Testament",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                              color: _bookSelectorTab == 1
                                  ? Theme.of(context).primaryColor
                                  : Theme.of(context).primaryColor.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 15),
              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 2.5,
                  ),
                  itemCount: _bookSelectorTab == 0
                      ? _allBooks
                            .where((b) => b.testament == Testament.old)
                            .length
                      : _allBooks
                            .where((b) => b.testament == Testament.nt)
                            .length,
                  itemBuilder: (context, index) {
                    final booksInTestament = _bookSelectorTab == 0
                        ? _allBooks
                              .where((b) => b.testament == Testament.old)
                              .toList()
                        : _allBooks
                              .where((b) => b.testament == Testament.nt)
                              .toList();
                    final book = booksInTestament[index].name;
                    final isSelected = book == selectedBook;
                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          selectedBook = book;
                          selectedChapter = 1;
                          _persistReadingPosition();
                        });
                        Navigator.pop(context);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected
                              ? Colors.amber
                              : (isDarkTheme
                                    ? Colors.white.withValues(alpha: 0.05)
                                    : Colors.grey.withValues(alpha: 0.08)),
                          borderRadius: BorderRadius.circular(12),
                          border: isSelected
                              ? Border.all(color: Colors.amber)
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          book,
                          style: TextStyle(
                            fontSize: 11,
                            color: isSelected
                                ? Colors.black
                                : (isDarkTheme
                                      ? Colors.white
                                      : const Color(0xFF1A1A2E)),
                            fontWeight: isSelected
                                ? FontWeight.w900
                                : FontWeight.w600,
                          ),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showChapterSelector() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => Container(
          height: MediaQuery.of(context).size.height * 0.6,
          decoration: BoxDecoration(
            color: isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          ),
          padding: const EdgeInsets.all(25),
          child: Column(
            children: [
              const Text(
                "SELECT CHAPTER",
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
              const SizedBox(height: 5),
              Text(
                "$selectedBook • $_maxChapter chapters",
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
              const Divider(height: 20),
              Expanded(
                child: GridView.builder(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 5,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 1.4,
                  ),
                  itemCount: _maxChapter,
                  itemBuilder: (context, index) {
                    final chapter = index + 1;
                    final isSelected = chapter == selectedChapter;
                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          selectedChapter = chapter;
                          _persistReadingPosition();
                        });
                        Navigator.pop(context);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected
                              ? Colors.amber
                              : (isDarkTheme
                                    ? Colors.white.withValues(alpha: 0.05)
                                    : Colors.grey.withValues(alpha: 0.08)),
                          borderRadius: BorderRadius.circular(12),
                          border: isSelected
                              ? Border.all(color: Colors.amber)
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '$chapter',
                          style: TextStyle(
                            fontSize: 13,
                            color: isSelected
                                ? Colors.black
                                : (isDarkTheme
                                      ? Colors.white
                                      : const Color(0xFF1A1A2E)),
                            fontWeight: isSelected
                                ? FontWeight.w900
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showAppearanceSettings() {
    double localFontSize = fontSize;
    bool localDarkTheme = isDarkTheme;
    bool localRedLetters = showRedLetters;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          return Container(
            decoration: BoxDecoration(
              color: localDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(30),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(30, 30, 30, 30),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "READER SETTINGS",
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 25),
                // Dropdown row: Expanded wrapper so long translation names
                // never overflow the sheet on narrow phones.
                Row(
                  children: [
                    const Text("Translation",
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: selectedTranslation,
                        underline: Container(height: 1, color: Colors.grey.shade300),
                        items: kEnglishTranslations
                            .map(
                              (t) => DropdownMenuItem<String>(
                                value: t.code,
                                enabled: BibleService.canResolve(t.code),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(t.name,
                                          overflow: TextOverflow.ellipsis),
                                    ),
                                    if (!BibleService.canResolve(t.code))
                                      const Padding(
                                        padding: EdgeInsets.only(left: 6),
                                        child: Text(
                                          '(soon)',
                                          style: TextStyle(
                                            color: Colors.grey,
                                            fontSize: 10,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() {
                              selectedTranslation = v;
                              _persistReadingPosition();
                            });
                            ref
                                .read(studySettingsProvider.notifier)
                                .setTranslation(v);
                            Navigator.pop(context);
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Text("Font Size"),
                    Expanded(
                      child: Slider(
                        value: localFontSize,
                        min: 12,
                        max: 32,
                        activeColor: Colors.amber,
                        onChanged: (v) =>
                            setModalState(() => localFontSize = v),
                        onChangeEnd: (v) {
                          setState(() => fontSize = v);
                          ref.read(studySettingsProvider.notifier).setFontSize(v);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  title: const Text("Dark Reader Mode"),
                  subtitle: const Text("Use a dark reading background for this Bible screen"),
                  value: localDarkTheme,
                  activeThumbColor: Colors.amber,
                  onChanged: (v) {
                    setModalState(() => localDarkTheme = v);
                    setState(() => isDarkTheme = v);
                    ref.read(studySettingsProvider.notifier).setDarkMode(v);
                  },
                ),
                SwitchListTile(
                  title: const Text("Red Letters (Words of Jesus)"),
                  subtitle: const Text("Show the words of Jesus in red"),
                  value: localRedLetters,
                  activeThumbColor: const Color(0xFFB71C1C),
                  onChanged: (v) {
                    setModalState(() => localRedLetters = v);
                    setState(() => showRedLetters = v);
                    ref.read(studySettingsProvider.notifier).setRedLetters(v);
                  },
                ),
                const Divider(height: 30),
                const Text(
                  'OFFLINE BIBLE',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    letterSpacing: 1.5,
                    color: Colors.grey,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'KJV is always available offline (bundled). Download '
                  '${selectedTranslation.toUpperCase()} chapters as you go '
                  '— each opened chapter is auto-cached.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(LucideIcons.downloadCloud),
                  title: Text(
                    'Download $selectedBook — '
                    '${selectedTranslation.toUpperCase()}',
                  ),
                  subtitle: _buildOfflineStatus(),
                  trailing:
                      const Icon(LucideIcons.chevronRight, size: 18),
                  onTap: () {
                    Navigator.pop(context);
                    _downloadCurrentBookOffline();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(LucideIcons.archive),
                  title: const Text('Download All KJV Books'),
                  subtitle: const Text('Cache all 66 books for full offline access'),
                  trailing: const Icon(LucideIcons.chevronRight, size: 18),
                  onTap: () {
                    Navigator.pop(context);
                    _downloadAllKJVOffline();
                  },
                ),
                const Divider(height: 30),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(LucideIcons.fileSearch),
                  title: const Text("Bible Content Audit"),
                  subtitle: const Text("Check verse coverage per book"),
                  trailing: const Icon(LucideIcons.chevronRight, size: 18),
                  onTap: () {
                    Navigator.pop(context);
                    context.push('/bible-books-audit');
                  },
                ),
              ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildOfflineStatus() {
    return FutureBuilder<int>(
      future: ref
          .read(bibleServiceProvider)
          .bookCachedChapterCount(selectedTranslation, selectedBook),
      builder: (context, snapshot) {
        final cached = snapshot.data ?? 0;
        return Text('$cached / $_maxChapter chapters cached offline');
      },
    );
  }

  Future<void> _downloadCurrentBookOffline() async {
    final messenger = ScaffoldMessenger.of(context);
    final service = ref.read(bibleServiceProvider);
    final bookName = selectedBook;
    final translation = selectedTranslation;
    final total = _maxChapter;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        title: Text('Downloading book...'),
        content: SizedBox(
          width: 200,
          child: LinearProgressIndicator(),
        ),
      ),
    );
    try {
      final downloaded =
          await service.downloadBookForOffline(translation, bookName, total);
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            downloaded == total
                ? '$bookName offline: all $total chapters'
                : '$bookName offline: $downloaded/$total chapters',
          ),
          backgroundColor:
              downloaded == total ? Colors.green : Colors.orange,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Download failed — check your connection'),
        ),
      );
    }
  }

  Future<void> _downloadAllKJVOffline() async {
    final service = ref.read(bibleServiceProvider);
    final kBooks = _allBooks.where((b) => b.testament == Testament.old || b.testament == Testament.nt).toList();
    if (kBooks.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Bible book list is not ready yet. Please try again.')),
        );
      }
      return;
    }

    final progress = ValueNotifier<({int bookIndex, int totalBooks, String bookName, int chaptersDone, int totalChapters})>((
      bookIndex: 0,
      totalBooks: kBooks.length,
      bookName: kBooks.first.name,
      chaptersDone: 0,
      totalChapters: kBooks.fold<int>(0, (sum, b) => sum + b.chapters),
    ));
    var cancelled = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => ValueListenableBuilder<({int bookIndex, int totalBooks, String bookName, int chaptersDone, int totalChapters})>(
        valueListenable: progress,
        builder: (context, value, _) {
          final fraction = value.totalBooks == 0 ? 0.0 : (value.bookIndex / value.totalBooks).clamp(0.0, 1.0);
          return AlertDialog(
            title: const Text('Downloading KJV Bible'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: fraction == 0 ? null : fraction),
                const SizedBox(height: 16),
                Text('Book ${value.bookIndex}/${value.totalBooks}: ${value.bookName}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text('Chapters cached: ${value.chaptersDone}/${value.totalChapters}',
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7), fontSize: 12)),
                const SizedBox(height: 8),
                const Text('Keep this screen open while downloading.', style: TextStyle(fontSize: 12)),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  cancelled = true;
                  Navigator.pop(dialogCtx);
                },
                child: const Text('HIDE'),
              ),
            ],
          );
        },
      ),
    );

    var chaptersDone = 0;
    var booksDone = 0;
    for (final book in kBooks) {
      if (cancelled || !mounted) break;
      progress.value = (
        bookIndex: booksDone,
        totalBooks: kBooks.length,
        bookName: book.name,
        chaptersDone: chaptersDone,
        totalChapters: progress.value.totalChapters,
      );
      try {
        await service.downloadBookForOffline('kjv', book.name, book.chapters);
        chaptersDone += book.chapters;
      } catch (e) {
        debugPrint('KJV offline download failed for ${book.name}: $e');
      }
      booksDone++;
      progress.value = (
        bookIndex: booksDone,
        totalBooks: kBooks.length,
        bookName: book.name,
        chaptersDone: chaptersDone,
        totalChapters: progress.value.totalChapters,
      );
    }

    progress.dispose();
    if (!mounted) return;
    if (!cancelled) {
      Navigator.of(context, rootNavigator: true).maybePop();
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(cancelled
            ? 'Download paused. $chaptersDone chapters cached for offline reading.'
            : 'KJV Bible downloaded. $chaptersDone chapters cached offline.'),
        backgroundColor: cancelled ? Colors.orange : Colors.green,
      ),
    );
  }
  void _showSearchDialog() {
    showDialog(
      context: context,
      builder: (_) => _ScriptureSearchDialog(
        allBooks: _allBooks,
        onBookSelected: (book) {
          setState(() {
            selectedBook = book;
            selectedChapter = 1;
            _persistReadingPosition();
          });
        },
        onVerseSelected: (reference) {
          final parts = reference.split(' ');
          if (parts.length < 2) return;
          final cv = parts.last.split(':');
          final bookName = parts.sublist(0, parts.length - 1).join(' ');
          final chapter = int.tryParse(cv.first) ?? 1;
          final verse = cv.length > 1 ? int.tryParse(cv[1].split('-').first) : null;
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => BibleScreen(
                initialBook: bookName,
                initialChapter: chapter,
                initialVerse: verse,
              ),
            ),
          );
        },
      ),
    );
  }

  void _showStudyHub() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(context).size.height * 0.5,
        decoration: BoxDecoration(
          color: isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        padding: const EdgeInsets.all(25),
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                "BIBLE STUDY HUB",
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 5),
              const Text(
                "Reading plans, church studies & memory tools",
                style: TextStyle(color: Colors.grey, fontSize: 12),
              ),
              const SizedBox(height: 25),
              _buildStudyHubTile(
                icon: LucideIcons.calendarCheck,
                title: "My Reading Plans",
                subtitle: "Daily scripture journeys with progress tracking",
                color: Theme.of(context).primaryColor,
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const StudyPlansScreen()),
                  );
                },
              ),
              const SizedBox(height: 12),
              _buildStudyHubTile(
                icon: LucideIcons.users,
                title: "Church Bible Studies",
                subtitle: "Join group study sessions with your church",
                color: Theme.of(context).primaryColor.withValues(alpha: 0.75),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const BibleStudyListScreen(),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              _buildStudyHubTile(
                icon: LucideIcons.brain,
                title: "Scripture Memory",
                subtitle: "Memorize verses with spaced repetition",
                color: Colors.amber,
                onTap: () {
                  Navigator.pop(context);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ScriptureMemoryScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStudyHubTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.2)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 15),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(color: Colors.grey.shade500, fontSize: 11),
                  ),
                ],
              ),
            ),
            Icon(
              LucideIcons.chevronRight,
              color: color.withValues(alpha: 0.5),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _voiceSearch() async {
    final query = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final ctrl = TextEditingController();
        return AlertDialog(
          title: const Text('Bible Voice Search'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'e.g. play the story of Joseph, Genesis 1',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('Search'),
            ),
          ],
        );
      },
    );
    if (query == null || query.isEmpty) return;
    try {
      final res = await Supabase.instance.client.functions.invoke(
        'kael-ai',
        body: {'action': 'voice_search', 'prompt': query},
      );
      final text = (res.data as Map?)?['response']?.toString() ?? '';
      final json = _tryParseJson(text);
      if (json == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not understand.')),
          );
        }
        return;
      }
      final book = json['book'] as String?;
      final chapter = json['chapter'] as int?;
      if (book != null && chapter != null && mounted) {
        setState(() {
          selectedBook = book;
          selectedChapter = chapter;
          _persistReadingPosition();
        });
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(json['suggestion'] ?? 'No matching passage.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Search failed. Try again.')),
        );
      }
    }
  }

  Map<String, dynamic>? _tryParseJson(String text) {
    try {
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start >= 0 && end > start) {
        return Map<String, dynamic>.from(
          jsonDecode(text.substring(start, end + 1)),
        );
      }
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
}

class _ScriptureSearchDialog extends ConsumerStatefulWidget {
  final ValueChanged<String> onBookSelected;
  final ValueChanged<String> onVerseSelected;
  final List<BibleBook> allBooks;
  const _ScriptureSearchDialog({
    required this.onBookSelected,
    required this.onVerseSelected,
    required this.allBooks,
  });

  @override
  ConsumerState<_ScriptureSearchDialog> createState() =>
      _ScriptureSearchDialogState();
}

class _ScriptureSearchDialogState extends ConsumerState<_ScriptureSearchDialog> {
  final _controller = TextEditingController();
  Timer? _debounce;

  @override
  void dispose() {
    _controller.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim();
    // Full-text verse search (DB + cached books) — falls back to book-name
    // matching when the query is a book title.
    final resultsAsync = query.length >= 3
        ? ref.watch(scriptureSearchProvider(query))
        : null;
    final bookMatches = widget.allBooks
        .where((b) =>
            query.length >= 2 &&
            b.name.toLowerCase().contains(query.toLowerCase()))
        .toList();

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(25)),
      title: const Text("Search Scripture"),
      content: SizedBox(
        width: double.maxFinite,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: _onChanged,
              decoration: const InputDecoration(
                hintText: "Search verses, topics or book name...",
                icon: Icon(LucideIcons.search),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: query.length < 3
                  ? Center(
                      child: Text("Type at least 3 characters to search",
                          style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
                    )
                  : resultsAsync!.when(
                      data: (hits) {
                        final total = hits.length + bookMatches.length;
                        if (total == 0) {
                          return Center(
                            child: Text('No matches for "$query"',
                                style: TextStyle(color: Colors.grey.shade500)),
                          );
                        }
                        return ListView(
                          children: [
                            if (bookMatches.isNotEmpty) ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 6),
                                child: Text("BOOKS",
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 1.2,
                                        color: Colors.grey)),
                              ),
                              ...bookMatches.map((b) => ListTile(
                                    dense: true,
                                    leading: const Icon(LucideIcons.bookOpen,
                                        size: 18, color: Colors.amber),
                                    title: Text(b.name),
                                    subtitle: Text('${b.chapters} chapters',
                                        style: const TextStyle(fontSize: 11)),
                                    onTap: () {
                                      Navigator.pop(context);
                                      widget.onBookSelected(b.name);
                                    },
                                  )),
                            ],
                            if (hits.isNotEmpty) ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 6),
                                child: Text("VERSES",
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 1.2,
                                        color: Colors.grey)),
                              ),
                              ...hits.take(30).map((hit) => ListTile(
                                    dense: true,
                                    leading: const Icon(LucideIcons.textQuote,
                                        size: 18, color: Colors.amber),
                                    title: Text(hit.text,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13)),
                                    subtitle: Text(hit.reference,
                                        style: const TextStyle(fontSize: 11)),
                                    onTap: () {
                                      Navigator.pop(context);
                                      widget.onVerseSelected(hit.reference);
                                    },
                                  )),
                            ],
                          ],
                        );
                      },
                      loading: () => const Center(
                          child: CircularProgressIndicator(strokeWidth: 2)),
                      error: (e, _) => Center(
                          child: Text("Search failed: $e",
                              style: const TextStyle(color: Colors.red))),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text("CANCEL"),
        ),
      ],
    );
  }
}

/// AI chapter summary card for the inline study pane. Streams a live
/// chapter_summary from Kael; caches per book+chapter in memory so switching
/// chapters doesn't re-bill the API.
class _StudySummaryCard extends ConsumerStatefulWidget {
  final String book;
  final int chapter;
  const _StudySummaryCard({required this.book, required this.chapter});

  @override
  ConsumerState<_StudySummaryCard> createState() => _StudySummaryCardState();
}

class _StudySummaryCardState extends ConsumerState<_StudySummaryCard> {
  static final Map<String, String> _cache = {};
  String? _summary;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _StudySummaryCard old) {
    super.didUpdateWidget(old);
    if (old.book != widget.book || old.chapter != widget.chapter) {
      _summary = null;
      _load();
    }
  }

  Future<void> _load() async {
    final key = '${widget.book}_${widget.chapter}';
    if (_cache.containsKey(key)) {
      setState(() => _summary = _cache[key]);
      return;
    }
    setState(() => _loading = true);
    try {
      final res = await Supabase.instance.client.functions.invoke(
        'kael-ai',
        body: {
          'action': 'chapter_summary',
          'prompt':
              'Summarize ${widget.book} chapter ${widget.chapter} in 2-3 short sentences for a study pane.',
        },
      );
      final text =
          (res.data as Map?)?['response']?.toString() ?? '';
      if (!mounted) return;
      setState(() {
        _summary = text.isEmpty ? null : text;
        if (_summary != null) _cache[key] = _summary!;
      });
    } catch (e) {
      debugPrint('Chapter summary failed: $e');
      if (mounted) setState(() => _summary = null);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 12, color: Colors.amber.shade800),
              const SizedBox(width: 6),
              Text('CHAPTER SUMMARY',
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.2,
                      color: Colors.amber.shade800)),
            ],
          ),
          const SizedBox(height: 8),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: SizedBox(
                  height: 14,
                  width: 14,
                  child:
                      CircularProgressIndicator(strokeWidth: 2, color: Colors.amber)),
            )
          else if (_summary != null)
            Text(_summary!,
                style: TextStyle(
                    fontSize: 11.5,
                    height: 1.5,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.75)))
          else
            Text('Tap to generate an AI summary of this chapter.',
                style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.4))),
if (!_loading && _summary == null)
            TextButton(
              onPressed: _load,
              child: const Text('GENERATE',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900)),
            ),
        ],
      ),
    );
  }
}

/// "Pray over a verse" sheet — save a journal entry (Notebook, topic Prayer)
/// and/or jump to the Prayer Wall.
class _PrayVerseSheet extends ConsumerStatefulWidget {
  final String reference;
  final String text;
  final bool isDarkTheme;

  const _PrayVerseSheet({
    required this.reference,
    required this.text,
    required this.isDarkTheme,
  });

  @override
  ConsumerState<_PrayVerseSheet> createState() => _PrayVerseSheetState();
}

class _PrayVerseSheetState extends ConsumerState<_PrayVerseSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _saveToJournal(BuildContext sheetContext) async {
    final user = ref.read(authProvider).user;
    if (user != null) {
      try {
        final prayed = _controller.text.trim();
        await ref.read(notebookServiceProvider).createNote(
          user.id,
          'Prayer — ${widget.reference}',
          '${widget.reference}\n\n"${widget.text}"\n\n'
              '${prayed.isEmpty ? '' : 'My prayer:\n$prayed'}',
          topic: 'Prayer',
        );
      } catch (_) {}
    }
    if (sheetContext.mounted) Navigator.pop(sheetContext);
    if (mounted) context.push('/prayer-wall');
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: widget.isDarkTheme ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.church,
                  size: 20,
                  color: Theme.of(context).primaryColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Pray over ${widget.reference}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.amber.withValues(alpha: 0.25),
                ),
              ),
              child: Text(
                widget.text,
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  fontStyle: FontStyle.italic,
                  fontFamily: 'Georgia',
                ),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Write your heart to God (optional)',
                alignLabelWithHint: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                filled: true,
                fillColor: widget.isDarkTheme
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.grey.withValues(alpha: 0.06),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(LucideIcons.flame, size: 18),
                    label: const Text('Save to Journal'),
                    onPressed: () => _saveToJournal(context),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(LucideIcons.users, size: 18),
                    label: const Text('Prayer Wall'),
                    onPressed: () {
                      Navigator.pop(context);
                      context.push('/prayer-wall');
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
