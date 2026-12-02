import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import '../services/database_service.dart';
import 'word_view_screen.dart';
import 'settings_screen.dart';
import 'review_screen.dart';
import 'word_list_screen.dart';
import '../services/progress_service.dart';
import '../services/sync_service.dart';
import '../services/word_api_service.dart';
import '../l10n/app_strings.dart';
import 'learning_session_screen.dart';
import 'sync_status_screen.dart';
import '../services/review_question_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  _HomeScreenState createState() => _HomeScreenState();
}

enum WordFilter { all, unlearned, learning, known }

enum WordSort { defaultSort, alphabetical, alphabeticalReverse, byRank }

class _HomeScreenState extends State<HomeScreen> {
  String? _selectedCurriculum;
  List<DictWord> _curriculumWords = [];
  bool _isLoading = false;
  TextEditingController? _searchController;
  FocusNode? _searchFocusNode;

  WordFilter _curriculumFilter = WordFilter.all;
  WordSort _curriculumSort = WordSort.defaultSort;
  int? _keyboardSelectedIndex;
  final ScrollController _scrollController = ScrollController();

  final Map<int, GlobalKey> _itemKeys = {};

  @override
  void initState() {
    super.initState();
    // FirebaseService.signInAnonymously();
    SyncService().lastSynced.addListener(_onSyncComplete);
    SyncService().lastError.addListener(_onSyncComplete);
    ProgressService().pendingSyncCountNotifier.addListener(_onSyncComplete);
    ProgressService().toLearnCountNotifier.addListener(_onSyncComplete);
    _prefetchUpcomingWords();

    // Auto-sync immediately on app home launch
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SyncService().forceSyncDown();
    });
  }

  void _onSyncComplete() {
    if (mounted) {
      setState(() {});
      _prefetchUpcomingWords();
    }
  }

  void _prefetchUpcomingWords() {
    // Proactively prepare Review Session questions & prefetch upcoming words while on Home screen
    Future.microtask(() async {
      try {
        if (mounted) {
          ReviewQuestionService().prepareReviewSession(context: context);
        } else {
          ReviewQuestionService().prepareReviewSession();
        }

        final progress = ProgressService();
        final Set<int> candidateIds = {};

        // 1. First word to learn (from queued words)
        if (progress.queuedWordsToLearn.isNotEmpty) {
          candidateIds.add(progress.queuedWordsToLearn.first);
        }

        // 2. Fallback to first active learning ladder word if no queued words
        if (candidateIds.isEmpty && progress.learningWords.isNotEmpty) {
          candidateIds.add(progress.learningWords.first.wordId);
        }

        for (final id in candidateIds) {
          await WordApiService.prefetchWord(
            id,
            includeMedia: true,
            includeAudio: true,
          );
        }
      } catch (_) {
        // Silent background execution
      }
    });
  }

  @override
  void dispose() {
    SyncService().lastSynced.removeListener(_onSyncComplete);
    SyncService().lastError.removeListener(_onSyncComplete);
    ProgressService().pendingSyncCountNotifier.removeListener(_onSyncComplete);
    ProgressService().toLearnCountNotifier.removeListener(_onSyncComplete);
    _searchController?.dispose();
    _searchFocusNode?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _openWord(int wordId, {String? wordText}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            WordViewScreen(wordId: wordId, wordText: wordText),
      ),
    ).then((_) {
      if (mounted) {
        setState(() {});
        _prefetchUpcomingWords();
      }
    });
  }

  Future<void> _loadCurriculum(String? name) async {
    if (name == null) return;
    setState(() {
      _selectedCurriculum = name;
      _isLoading = true;
    });

    final words = await DatabaseService.getCurriculum(name);

    setState(() {
      _curriculumWords = words;
      _isLoading = false;
    });
  }

  List<DictWord> get _filteredAndSortedCurriculumWords {
    final progress = ProgressService();
    var filtered = _curriculumWords.where((w) {
      if (_curriculumFilter == WordFilter.all) return true;

      final isKnown = progress.knownWordIds.contains(w.id);
      final isLearning =
          progress.isInLearningQueue(w.id) ||
          progress.getProgress(w.id) != null;

      if (_curriculumFilter == WordFilter.known) return isKnown;
      if (_curriculumFilter == WordFilter.learning) return isLearning;
      if (_curriculumFilter == WordFilter.unlearned)
        return !isKnown && !isLearning;
      return true;
    }).toList();

    if (_curriculumSort == WordSort.alphabetical) {
      filtered.sort(
        (a, b) => a.text.toLowerCase().compareTo(b.text.toLowerCase()),
      );
    } else if (_curriculumSort == WordSort.alphabeticalReverse) {
      filtered.sort(
        (a, b) => b.text.toLowerCase().compareTo(a.text.toLowerCase()),
      );
    } else if (_curriculumSort == WordSort.byRank) {
      filtered.sort((a, b) {
        final rankA = DatabaseService.getWordRank(a.id) ?? 999999;
        final rankB = DatabaseService.getWordRank(b.id) ?? 999999;
        return rankA.compareTo(rankB);
      });
    }

    return filtered;
  }

  Widget _buildFilterChip(String label, WordFilter filter, ThemeData theme) {
    final isSelected = _curriculumFilter == filter;
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: ChoiceChip(
        label: Text(label),
        selected: isSelected,
        onSelected: (selected) {
          if (selected) {
            setState(() {
              _curriculumFilter = filter;
            });
          }
        },
        selectedColor: theme.colorScheme.primary,
        backgroundColor: Colors.white.withOpacity(0.1),
        labelStyle: TextStyle(
          color: isSelected ? Colors.white : Colors.white70,
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }

  Widget _buildSortChip(String label, WordSort sort, ThemeData theme) {
    final isSelected = _curriculumSort == sort;
    return Padding(
      padding: const EdgeInsets.only(right: 8.0),
      child: ChoiceChip(
        label: Text(label),
        selected: isSelected,
        onSelected: (selected) {
          if (selected) {
            setState(() {
              _curriculumSort = sort;
            });
          }
        },
        selectedColor: theme.colorScheme.secondary,
        backgroundColor: Colors.white.withOpacity(0.1),
        labelStyle: TextStyle(
          color: isSelected ? Colors.white : Colors.white70,
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }

  void _ensureSelectionVisible(int wordId, bool isDown) {
    final key = _itemKeys[wordId];
    if (key != null && key.currentContext != null) {
      Scrollable.ensureVisible(
        key.currentContext!,
        alignment: 0.5,
        duration: Duration(milliseconds: 200),
      );
    } else {
      if (_scrollController.hasClients) {
        final target = _scrollController.offset + (isDown ? 150.0 : -150.0);
        _scrollController.animateTo(
          target.clamp(0.0, _scrollController.position.maxScrollExtent),
          duration: Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(
          kToolbarHeight +
              (defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            top: defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0,
          ),
          child: AppBar(
            title: Text(
              'French Core',
              style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.5),
            ),
            backgroundColor: Colors.transparent,
            elevation: 0,
            actions: [
              AnimatedBuilder(
                animation: Listenable.merge([
                  SyncService().isSyncing,
                  SyncService().lastSynced,
                  SyncService().lastError,
                  ProgressService().pendingSyncCountNotifier,
                  ProgressService().toLearnCountNotifier,
                ]),
                builder: (context, _) {
                  final sync = SyncService();
                  final isSyncing = sync.isSyncing.value;
                  final lastError = sync.lastError.value;
                  final pendingCount = ProgressService().pendingSyncCountNotifier.value;

                  Widget iconWidget;
                  String tooltipMsg;

                  if (isSyncing) {
                    tooltipMsg = AppStrings.t(
                      'Syncing with cloud...',
                      'Synchronisation avec le cloud...',
                    );
                    iconWidget = SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          Colors.cyanAccent,
                        ),
                      ),
                    );
                  } else if (lastError != null) {
                    tooltipMsg = AppStrings.t(
                      'Sync Error: $lastError (tap to inspect)',
                      'Erreur de synchro : $lastError (toucher pour voir)',
                    );
                    iconWidget = Icon(
                      Icons.cloud_off,
                      size: 22,
                      color: Colors.redAccent,
                    );
                  } else if (pendingCount > 0) {
                    tooltipMsg = AppStrings.t(
                      '$pendingCount offline changes pending sync',
                      '$pendingCount modifications hors ligne en attente',
                    );
                    iconWidget = Icon(
                      Icons.cloud_upload_outlined,
                      size: 22,
                      color: Colors.amberAccent,
                    );
                  } else if (sync.isFullySynced) {
                    tooltipMsg = AppStrings.t(
                      'Cloud Synced (All changes verified on server)',
                      'Synchronisé (toutes les données vérifiées)',
                    );
                    iconWidget = Icon(
                      Icons.cloud_done,
                      size: 22,
                      color: Colors.greenAccent,
                    );
                  } else {
                    tooltipMsg = AppStrings.t(
                      'Not yet synced with cloud (tap to sync)',
                      'Pas encore synchronisé (toucher pour synchroniser)',
                    );
                    iconWidget = Icon(
                      Icons.cloud_queue,
                      size: 22,
                      color: Colors.white60,
                    );
                  }

                  return IconButton(
                    tooltip: tooltipMsg,
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (context) => SyncStatusScreen()),
                      );
                    },
                    icon: iconWidget,
                  );
                },
              ),
              IconButton(
                icon: Icon(Icons.settings),
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (context) => SettingsScreen()),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              theme.scaffoldBackgroundColor,
              Color(0xFF1E1B4B), // Deep indigo
            ],
          ),
        ),
        child: SafeArea(
          child: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (_searchFocusNode?.hasFocus ?? false)
                return KeyEventResult.ignored;
              if (event is KeyDownEvent) {
                final list = _filteredAndSortedCurriculumWords;
                if (list.isNotEmpty) {
                  if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                    setState(() {
                      if (_keyboardSelectedIndex == null) {
                        _keyboardSelectedIndex = 0;
                      } else if (_keyboardSelectedIndex! < list.length - 1) {
                        _keyboardSelectedIndex = _keyboardSelectedIndex! + 1;
                      }
                    });
                    if (_keyboardSelectedIndex != null)
                      _ensureSelectionVisible(
                        list[_keyboardSelectedIndex!].id,
                        true,
                      );
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                    setState(() {
                      if (_keyboardSelectedIndex != null &&
                          _keyboardSelectedIndex! > 0) {
                        _keyboardSelectedIndex = _keyboardSelectedIndex! - 1;
                      }
                    });
                    if (_keyboardSelectedIndex != null)
                      _ensureSelectionVisible(
                        list[_keyboardSelectedIndex!].id,
                        false,
                      );
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.enter ||
                      event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                    if (_keyboardSelectedIndex != null &&
                        _keyboardSelectedIndex! < list.length) {
                      _openWord(
                        list[_keyboardSelectedIndex!].id,
                        wordText: list[_keyboardSelectedIndex!].text,
                      );
                      return KeyEventResult.handled;
                    }
                  }
                }
              }
              return KeyEventResult.ignored;
            },
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 800),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24.0,
                    vertical: 16.0,
                  ),
                  child: CustomScrollView(
                    controller: _scrollController,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              AppStrings.t('Explore', 'Explorer'),
                              style: theme.textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 8),
                            Text(
                              AppStrings.t(
                                'Search for any French word or browse a curriculum.',
                                'Recherchez un mot français ou parcourez un programme.',
                              ),
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: Colors.white70,
                              ),
                            ),
                            SizedBox(height: 32),

                            // Review Banner
                            Builder(
                              builder: (context) {
                                final dueCount =
                                    ProgressService().dueWords.length;
                                if (dueCount == 0) return SizedBox.shrink();
                                return Container(
                                  margin: EdgeInsets.only(bottom: 24),
                                  padding: EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: theme.primaryColor.withOpacity(0.2),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: theme.primaryColor.withOpacity(
                                        0.5,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.access_time_filled,
                                        color: theme.primaryColor,
                                        size: 32,
                                      ),
                                      SizedBox(width: 16),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              AppStrings.t(
                                                'Time to review!',
                                                'C\'est l\'heure de réviser !',
                                              ),
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 16,
                                              ),
                                            ),
                                            Text(
                                              AppStrings.reviewDueSubtitle(
                                                dueCount,
                                              ),
                                              style: TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: theme.primaryColor,
                                          foregroundColor: Colors.white,
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                        ),
                                        onPressed: () {
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (context) =>
                                                  ReviewScreen(),
                                            ),
                                          ).then((_) {
                                            if (mounted) {
                                              setState(() {});
                                              _prefetchUpcomingWords();
                                            }
                                          });
                                        },
                                        child: Text(
                                          AppStrings.t('Review Now', 'Réviser'),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),

                            // Learning Session Banner
                            Builder(
                              builder: (context) {
                                final learnCount =
                                    ProgressService().queuedWordsToLearn.length;
                                if (learnCount == 0) return SizedBox.shrink();
                                return Container(
                                  margin: EdgeInsets.only(bottom: 24),
                                  padding: EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: Colors.cyan.withOpacity(0.2),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: Colors.cyan.withOpacity(0.5),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.queue_play_next,
                                        color: Colors.cyan,
                                        size: 32,
                                      ),
                                      SizedBox(width: 16),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              AppStrings.t(
                                                'New words to learn!',
                                                'Nouveaux mots à apprendre !',
                                              ),
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 16,
                                              ),
                                            ),
                                            Text(
                                              AppStrings.learnQueueSubtitle(
                                                learnCount,
                                              ),
                                              style: TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.cyan,
                                          foregroundColor: Colors.black,
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                        ),
                                        onPressed: () {
                                          Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                              builder: (context) =>
                                                  LearningSessionScreen(),
                                            ),
                                          ).then((_) {
                                            if (mounted) {
                                              setState(() {});
                                              _prefetchUpcomingWords();
                                            }
                                          });
                                        },
                                        child: Text(
                                          AppStrings.t('Learn Now', 'Apprendre'),
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),

                            // Search Bar
                            Container(
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.2),
                                    blurRadius: 15,
                                    offset: Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: Autocomplete<DictWord>(
                                optionsBuilder:
                                    (TextEditingValue textEditingValue) {
                                      return DatabaseService.searchWords(
                                        textEditingValue.text,
                                      );
                                    },
                                displayStringForOption: (DictWord option) =>
                                    option.text,
                                onSelected: (DictWord selection) {
                                  _openWord(
                                    selection.id,
                                    wordText: selection.text,
                                  );
                                },
                                fieldViewBuilder:
                                    (
                                      context,
                                      controller,
                                      focusNode,
                                      onEditingComplete,
                                    ) {
                                      _searchController = controller;
                                      _searchFocusNode = focusNode;
                                      return TextField(
                                        controller: controller,
                                        focusNode: focusNode,
                                        onEditingComplete: onEditingComplete,
                                        style: TextStyle(color: Colors.white),
                                        decoration: InputDecoration(
                                          hintText: AppStrings.t(
                                            'Search for a French word...',
                                            'Rechercher un mot français...',
                                          ),
                                          hintStyle: TextStyle(
                                            color: Colors.white54,
                                          ),
                                          filled: true,
                                          fillColor: Colors.white.withOpacity(
                                            0.1,
                                          ),
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              16,
                                            ),
                                            borderSide: BorderSide.none,
                                          ),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              16,
                                            ),
                                            borderSide: BorderSide(
                                              color: theme.colorScheme.primary,
                                              width: 2,
                                            ),
                                          ),
                                          prefixIcon: Icon(
                                            Icons.search,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      );
                                    },
                                optionsViewBuilder: (context, onSelected, options) {
                                  return Align(
                                    alignment: Alignment.topLeft,
                                    child: Material(
                                      elevation: 8.0,
                                      color: theme.colorScheme.surface,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxHeight: 250,
                                          maxWidth:
                                              MediaQuery.of(
                                                context,
                                              ).size.width -
                                              48,
                                        ),
                                        child: ListView.separated(
                                          padding: EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                          shrinkWrap: true,
                                          itemCount: options.length,
                                          separatorBuilder: (context, index) =>
                                              Divider(
                                                color: Colors.white12,
                                                height: 1,
                                              ),
                                          itemBuilder:
                                              (
                                                BuildContext context,
                                                int index,
                                              ) {
                                                final option = options
                                                    .elementAt(index);
                                                final isKnown =
                                                    ProgressService()
                                                        .knownWordIds
                                                        .contains(option.id);
                                                final isLearning =
                                                    ProgressService()
                                                        .isInLearningQueue(
                                                          option.id,
                                                        ) ||
                                                    ProgressService()
                                                            .getProgress(
                                                              option.id,
                                                            ) !=
                                                        null;
                                                final wordColor = isKnown
                                                    ? Colors.greenAccent
                                                    : (isLearning
                                                          ? Colors.cyanAccent
                                                          : Colors.white);
                                                final rank =
                                                    DatabaseService.getWordRank(
                                                      option.id,
                                                    );
                                                final rankText = rank != null
                                                    ? '#$rank'
                                                    : '';
                                                return ListTile(
                                                  title: Row(
                                                    children: [
                                                      Flexible(
                                                        child: Text(
                                                          option.text,
                                                          style: TextStyle(
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            color: wordColor,
                                                          ),
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                        ),
                                                      ),
                                                      if (option.badge.isNotEmpty)
                                                        Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                left: 8,
                                                              ),
                                                          child: Container(
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 6,
                                                                  vertical: 2,
                                                                ),
                                                            decoration: BoxDecoration(
                                                              color: Colors
                                                                  .white
                                                                  .withOpacity(
                                                                    0.08,
                                                                  ),
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    6,
                                                                  ),
                                                            ),
                                                            child: Text(
                                                              option.badge,
                                                              style: TextStyle(
                                                                color: Colors
                                                                    .white70,
                                                                fontSize: 11,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      if (option.ipa.isNotEmpty)
                                                        Flexible(
                                                          child: Padding(
                                                            padding:
                                                                const EdgeInsets.only(
                                                                  left: 8,
                                                                ),
                                                            child: Text(
                                                              '/${option.ipa}/',
                                                              style: TextStyle(
                                                                color: Colors
                                                                    .white38,
                                                                fontSize: 12,
                                                              ),
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  subtitle: Text(
                                                    option.meaning,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: Colors.white60,
                                                    ),
                                                  ),
                                                  trailing: Text(
                                                    rankText,
                                                    style: TextStyle(
                                                      color: Colors.white30,
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                  onTap: () {
                                                    _openWord(
                                                      option.id,
                                                      wordText: option.text,
                                                    );
                                                  },
                                                );
                                              },
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            SizedBox(height: 24),
                            Text(
                              AppStrings.t('My Progress', 'Ma progression'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 16),
                            _buildProgressTabs(theme),
                            SizedBox(height: 24),

                            Text(
                              AppStrings.t('Curriculums', 'Programmes'),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(height: 16),
                            // Curriculum Dropdown
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                color: Colors.white.withOpacity(0.05),
                                border: Border.all(color: Colors.white12),
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 4,
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<String>(
                                  value: _selectedCurriculum,
                                  hint: Text(
                                    AppStrings.t(
                                      'Browse Curriculum',
                                      'Parcourir un programme',
                                    ),
                                    style: TextStyle(color: Colors.white70),
                                  ),
                                  isExpanded: true,
                                  dropdownColor: theme.colorScheme.surface,
                                  icon: Icon(
                                    Icons.keyboard_arrow_down,
                                    color: Colors.white70,
                                  ),
                                  items: DatabaseService.availableCurriculums
                                      .map((String name) {
                                        final label =
                                            DatabaseService
                                                .curriculumLabels[name] ??
                                            name
                                                .replaceAll('_', ' ')
                                                .toUpperCase();
                                        return DropdownMenuItem<String>(
                                          value: name,
                                          child: Text(
                                            label,
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                              letterSpacing: 0.5,
                                            ),
                                          ),
                                        );
                                      })
                                      .toList(),
                                  onChanged: _loadCurriculum,
                                ),
                              ),
                            ),
                            if (_selectedCurriculum != null &&
                                !_isLoading &&
                                _curriculumWords.isNotEmpty)
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(height: 16),
                                  SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: Row(
                                      children: [
                                        _buildFilterChip(
                                          AppStrings.t('All', 'Tous'),
                                          WordFilter.all,
                                          theme,
                                        ),
                                        _buildFilterChip(
                                          AppStrings.t('Unlearned', 'Nouveaux'),
                                          WordFilter.unlearned,
                                          theme,
                                        ),
                                        _buildFilterChip(
                                          AppStrings.t('Learning', 'En cours'),
                                          WordFilter.learning,
                                          theme,
                                        ),
                                        _buildFilterChip(
                                          AppStrings.t('Known', 'Maîtrisés'),
                                          WordFilter.known,
                                          theme,
                                        ),
                                      ],
                                    ),
                                  ),
                                  SizedBox(height: 8),
                                  SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: Row(
                                      children: [
                                        _buildSortChip(
                                          AppStrings.t('Default Sort', 'Par défaut'),
                                          WordSort.defaultSort,
                                          theme,
                                        ),
                                        _buildSortChip(
                                          'A-Z',
                                          WordSort.alphabetical,
                                          theme,
                                        ),
                                        _buildSortChip(
                                          'Z-A',
                                          WordSort.alphabeticalReverse,
                                          theme,
                                        ),
                                        _buildSortChip(
                                          AppStrings.t('By Rank', 'Par rang'),
                                          WordSort.byRank,
                                          theme,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            SizedBox(height: 24),
                          ],
                        ),
                      ),
                      // Curriculum List
                      _isLoading
                          ? SliverFillRemaining(
                              child: Center(
                                child: CircularProgressIndicator(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            )
                          : _curriculumWords.isEmpty
                          ? SliverFillRemaining(
                              child: Center(
                                child: SingleChildScrollView(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.auto_awesome_mosaic,
                                        size: 64,
                                        color: Colors.white24,
                                      ),
                                      SizedBox(height: 16),
                                      Text(
                                        AppStrings.t(
                                          'Select a curriculum to start learning.',
                                          'Sélectionnez un programme pour commencer.',
                                        ),
                                        style: TextStyle(
                                          color: Colors.white54,
                                          fontSize: 16,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : _filteredAndSortedCurriculumWords.isEmpty
                          ? SliverFillRemaining(
                              child: Center(
                                child: Text(
                                  AppStrings.t(
                                    'No words match this filter.',
                                    'Aucun mot ne correspond à ce filtre.',
                                  ),
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 16,
                                  ),
                                ),
                              ),
                            )
                          : SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  final word =
                                      _filteredAndSortedCurriculumWords[index];
                                  final progress = ProgressService()
                                      .getProgress(word.id);
                                  final isKnown = ProgressService().knownWordIds
                                      .contains(word.id);
                                  final isLearning =
                                      ProgressService().isInLearningQueue(
                                        word.id,
                                      ) ||
                                      progress != null;
                                  final wordColor = isKnown
                                      ? Colors.greenAccent
                                      : (isLearning
                                            ? Colors.cyanAccent
                                            : Colors.white);
                                  return Padding(
                                    key: _itemKeys.putIfAbsent(
                                      word.id,
                                      () => GlobalKey(),
                                    ),
                                    padding: const EdgeInsets.only(
                                      bottom: 12.0,
                                    ),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.surface,
                                        borderRadius: BorderRadius.circular(16),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black12,
                                            blurRadius: 8,
                                            offset: Offset(0, 4),
                                          ),
                                        ],
                                        border: Border.all(
                                          color: Colors.white.withOpacity(0.05),
                                        ),
                                      ),
                                      child: Material(
                                        color: Colors.transparent,
                                        child: ListTile(
                                          contentPadding: EdgeInsets.symmetric(
                                            horizontal: 20,
                                            vertical: 8,
                                          ),
                                          title: Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  word.text,
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 18,
                                                    color: wordColor,
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              if (word.badge.isNotEmpty)
                                                Padding(
                                                  padding: const EdgeInsets.only(
                                                    left: 8,
                                                  ),
                                                  child: Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 7,
                                                          vertical: 2,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: Colors.white
                                                          .withOpacity(0.08),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            6,
                                                          ),
                                                    ),
                                                    child: Text(
                                                      word.badge,
                                                      style: TextStyle(
                                                        color: Colors.white70,
                                                        fontSize: 11,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              if (word.ipa.isNotEmpty)
                                                Flexible(
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(
                                                      left: 8,
                                                    ),
                                                    child: Text(
                                                      '/${word.ipa}/',
                                                      style: TextStyle(
                                                        color: Colors.white38,
                                                        fontSize: 12,
                                                      ),
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                          subtitle: Padding(
                                            padding: const EdgeInsets.only(
                                              top: 8.0,
                                            ),
                                            child: Text(
                                              word.meaning,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white70,
                                                height: 1.3,
                                              ),
                                            ),
                                          ),
                                          trailing: IconButton(
                                            icon: Icon(
                                              Icons.add_circle_outline,
                                              color: theme.primaryColor,
                                            ),
                                            onPressed: () {
                                              ProgressService().addWordToLearn(
                                                word.id,
                                              );
                                              setState(() {});
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    AppStrings.t(
                                                      'Added to learning queue!',
                                                      'Ajouté à la file d\'apprentissage !',
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                          onTap: () => _openWord(
                                            word.id,
                                            wordText: word.text,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                                childCount:
                                    _filteredAndSortedCurriculumWords.length,
                              ),
                            ),
                    ], // slivers
                  ), // CustomScrollView
                ), // Padding
              ), // ConstrainedBox
            ), // Center
          ), // Focus
        ), // SafeArea
      ), // Container
    ); // Scaffold
  }

  Widget _buildProgressTabs(ThemeData theme) {
    final learning = ProgressService().learningWords;
    final knownIds = ProgressService().knownWordIds;

    final learningDictWords = learning
        .map((p) => DatabaseService.getWordById(p.wordId))
        .whereType<DictWord>()
        .toList();
    final knownDictWords = knownIds
        .map((id) => DatabaseService.getWordById(id))
        .whereType<DictWord>()
        .toList();

    // Quick summary
    return Row(
      children: [
        Expanded(
          child: _buildStatCard(
            AppStrings.t('Learning', 'En cours'),
            learningDictWords.length.toString(),
            Colors.cyanAccent,
            () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => WordListScreen(
                    title: AppStrings.t('Learning Words', 'Mots en cours'),
                    words: learningDictWords,
                  ),
                ),
              );
            },
          ),
        ),
        SizedBox(width: 16),
        Expanded(
          child: _buildStatCard(
            AppStrings.t('Known', 'Maîtrisés'),
            knownDictWords.length.toString(),
            Colors.greenAccent,
            () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => WordListScreen(
                    title: AppStrings.t('Known Words', 'Mots maîtrisés'),
                    words: knownDictWords,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildStatCard(
    String title,
    String count,
    Color color,
    VoidCallback onTap,
  ) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(
          children: [
            Text(
              count,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            SizedBox(height: 4),
            Text(title, style: TextStyle(color: Colors.white70, fontSize: 14)),
          ],
        ),
      ),
    );
  }
}
