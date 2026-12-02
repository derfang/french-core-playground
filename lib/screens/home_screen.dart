import 'package:flutter/material.dart';
import '../services/database_service.dart';
import '../services/progress_service.dart';
import '../services/review_question_service.dart';
import '../services/sync_service.dart';
import '../services/word_api_service.dart';
import 'learning_session_screen.dart';
import 'review_screen.dart';
import 'settings_screen.dart';
import 'sync_status_screen.dart';
import 'word_list_screen.dart';
import 'word_view_screen.dart';

enum WordFilter { all, unlearned, learning, known }

enum WordSort { defaultSort, alphabetical, alphabeticalReverse, byRank }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _selectedCurriculum;
  List<DictWord> _curriculumWords = [];
  bool _isLoadingCurriculum = false;
  final TextEditingController _searchCtrl = TextEditingController();
  List<DictWord> _searchResults = [];

  WordFilter _curriculumFilter = WordFilter.all;
  WordSort _curriculumSort = WordSort.defaultSort;

  @override
  void initState() {
    super.initState();
    SyncService().lastSynced.addListener(_onSyncUpdate);
    SyncService().lastError.addListener(_onSyncUpdate);
    ProgressService().pendingSyncCountNotifier.addListener(_onSyncUpdate);
    ProgressService().toLearnCountNotifier.addListener(_onSyncUpdate);
    _prefetchUpcomingWords();
    _loadCurriculum(DatabaseService.availableCurriculums.first);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      SyncService().forceSyncDown();
    });
  }

  @override
  void dispose() {
    SyncService().lastSynced.removeListener(_onSyncUpdate);
    SyncService().lastError.removeListener(_onSyncUpdate);
    ProgressService().pendingSyncCountNotifier.removeListener(_onSyncUpdate);
    ProgressService().toLearnCountNotifier.removeListener(_onSyncUpdate);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSyncUpdate() {
    if (mounted) {
      setState(() {});
      _prefetchUpcomingWords();
    }
  }

  void _prefetchUpcomingWords() {
    Future.microtask(() async {
      try {
        if (mounted) {
          ReviewQuestionService().prepareReviewSession(context: context);
        } else {
          ReviewQuestionService().prepareReviewSession();
        }
        final progress = ProgressService();
        if (progress.queuedWordsToLearn.isNotEmpty) {
          await WordApiService.prefetchWord(progress.queuedWordsToLearn.first);
        } else if (progress.learningWords.isNotEmpty) {
          await WordApiService.prefetchWord(
            progress.learningWords.first.wordId,
          );
        }
      } catch (_) {}
    });
  }

  void _openWord(int wordId, {String? wordText}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WordViewScreen(wordId: wordId, wordText: wordText),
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
      _isLoadingCurriculum = true;
    });
    final words = await DatabaseService.getCurriculum(name);
    if (!mounted) return;
    setState(() {
      _curriculumWords = words;
      _isLoadingCurriculum = false;
    });
  }

  List<DictWord> get _filteredCurriculumWords {
    final progress = ProgressService();
    final filtered = _curriculumWords.where((w) {
      if (_curriculumFilter == WordFilter.all) return true;
      final isKnown = progress.knownWordIds.contains(w.id);
      final isLearning = progress.isInLearningQueue(w.id) ||
          progress.getProgress(w.id) != null;
      if (_curriculumFilter == WordFilter.known) return isKnown;
      if (_curriculumFilter == WordFilter.learning) return isLearning;
      return !isKnown && !isLearning;
    }).toList();

    if (_curriculumSort == WordSort.alphabetical) {
      filtered.sort((a, b) => a.folded.compareTo(b.folded));
    } else if (_curriculumSort == WordSort.alphabeticalReverse) {
      filtered.sort((a, b) => b.folded.compareTo(a.folded));
    } else if (_curriculumSort == WordSort.byRank) {
      filtered.sort((a, b) {
        final rA = DatabaseService.getWordRank(a.id) ?? 999999;
        final rB = DatabaseService.getWordRank(b.id) ?? 999999;
        return rA.compareTo(rB);
      });
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = ProgressService();
    final dueCount = progress.dueWords.length;
    final queuedCount = progress.queuedWordsToLearn.length;
    final learningCount = progress.learningWords.length + queuedCount;
    final knownCount = progress.knownWordIds.length;
    final isSearching = _searchCtrl.text.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'French Core Playground',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            icon: Icon(
              SyncService().lastError.value != null
                  ? Icons.cloud_off
                  : Icons.cloud_done_outlined,
              color: SyncService().lastError.value != null
                  ? Colors.orangeAccent
                  : Colors.greenAccent,
            ),
            tooltip: 'Sync Cloud',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SyncStatusScreen()),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsScreen()),
              ).then((_) {
                if (mounted) setState(() {});
              });
            },
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [theme.scaffoldBackgroundColor, const Color(0xFF1E1B4B)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        hintText:
                            'Rechercher un mot français (ex: ecole, suis, maison)…',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: isSearching
                            ? IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchResults = []);
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: theme.colorScheme.surface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (q) {
                        setState(() {
                          _searchResults = DatabaseService.searchWords(q);
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    if (isSearching)
                      Expanded(child: _buildSearchList())
                    else ...[
                      if (dueCount > 0)
                        _buildBanner(
                          color: const Color(0xFF6366F1),
                          icon: Icons.bolt_rounded,
                          title: 'Révision prête ($dueCount mots)',
                          subtitle: 'Consolidez votre mémoire à long terme.',
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const ReviewScreen(),
                              ),
                            ).then((_) => setState(() {}));
                          },
                        ),
                      if (queuedCount > 0)
                        _buildBanner(
                          color: const Color(0xFF0EA5E9),
                          icon: Icons.school_rounded,
                          title: 'Apprendre ($queuedCount en attente)',
                          subtitle: 'Session active par cartes et rappels.',
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const LearningSessionScreen(),
                              ),
                            ).then((_) => setState(() {}));
                          },
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: _buildStatCard(
                              'En cours',
                              learningCount,
                              Colors.cyanAccent,
                              () {
                                final ids = {
                                  ...progress.queuedWordsToLearn,
                                  ...progress.learningWords.map((p) => p.wordId),
                                };
                                final list = ids
                                    .map(DatabaseService.getWordById)
                                    .whereType<DictWord>()
                                    .toList();
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => WordListScreen(
                                      title: 'Mots en cours',
                                      words: list,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildStatCard(
                              'Maîtrisés',
                              knownCount,
                              Colors.greenAccent,
                              () {
                                final list = progress.knownWordIds
                                    .map(DatabaseService.getWordById)
                                    .whereType<DictWord>()
                                    .toList();
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => WordListScreen(
                                      title: 'Mots maîtrisés',
                                      words: list,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _buildCurriculumControls(theme),
                      const SizedBox(height: 8),
                      Expanded(child: _buildCurriculumList()),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBanner({
    required Color color,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: color.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(14),
        child: ListTile(
          leading: Icon(icon, color: Colors.white, size: 30),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.arrow_forward_ios, size: 16),
          onTap: onTap,
        ),
      ),
    );
  }

  Widget _buildStatCard(
    String label,
    int count,
    Color accent,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCurriculumControls(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                initialValue: _selectedCurriculum,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: theme.colorScheme.surface,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
                items: DatabaseService.availableCurriculums
                    .map(
                      (c) => DropdownMenuItem(
                        value: c,
                        child: Text(DatabaseService.curriculumLabels[c] ?? c),
                      ),
                    )
                    .toList(),
                onChanged: _loadCurriculum,
              ),
            ),
            const SizedBox(width: 10),
            PopupMenuButton<WordSort>(
              icon: const Icon(Icons.sort),
              onSelected: (s) => setState(() => _curriculumSort = s),
              itemBuilder: (_) => const [
                PopupMenuItem(value: WordSort.defaultSort, child: Text('Ordre du pack')),
                PopupMenuItem(value: WordSort.byRank, child: Text('Fréquence')),
                PopupMenuItem(value: WordSort.alphabetical, child: Text('A → Z')),
                PopupMenuItem(value: WordSort.alphabeticalReverse, child: Text('Z → A')),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _filterChip('Tous', WordFilter.all),
              _filterChip('Nouveaux', WordFilter.unlearned),
              _filterChip('En cours', WordFilter.learning),
              _filterChip('Maîtrisés', WordFilter.known),
            ],
          ),
        ),
      ],
    );
  }

  Widget _filterChip(String label, WordFilter f) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: _curriculumFilter == f,
        onSelected: (_) => setState(() => _curriculumFilter = f),
      ),
    );
  }

  Widget _buildSearchList() {
    if (_searchResults.isEmpty) {
      return const Center(child: Text('Aucun résultat.'));
    }
    return ListView.builder(
      itemCount: _searchResults.length,
      itemBuilder: (_, i) => _wordRow(_searchResults[i]),
    );
  }

  Widget _buildCurriculumList() {
    if (_isLoadingCurriculum) {
      return const Center(child: CircularProgressIndicator());
    }
    final list = _filteredCurriculumWords;
    if (list.isEmpty) {
      return const Center(child: Text('Aucun mot dans ce filtre.'));
    }
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (_, i) => _wordRow(list[i]),
    );
  }

  Widget _wordRow(DictWord w) {
    final progress = ProgressService();
    final isKnown = progress.knownWordIds.contains(w.id);
    final isQueued = progress.isInLearningQueue(w.id);
    final inProgress = progress.getProgress(w.id) != null;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        title: Row(
          children: [
            Text(
              w.text,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isKnown
                    ? Colors.greenAccent
                    : (inProgress || isQueued ? Colors.cyanAccent : Colors.white),
              ),
            ),
            if (w.badge.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                w.badge,
                style: const TextStyle(color: Colors.white54, fontSize: 13),
              ),
            ],
            if (w.ipa.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                '/${w.ipa}/',
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ],
          ],
        ),
        subtitle: Text(
          w.meaning,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white70),
        ),
        trailing: IconButton(
          icon: Icon(
            isKnown
                ? Icons.check_circle
                : (isQueued || inProgress
                    ? Icons.hourglass_bottom
                    : Icons.add_circle_outline),
            color: isKnown
                ? Colors.greenAccent
                : (isQueued || inProgress ? Colors.cyanAccent : Colors.white70),
          ),
          onPressed: () async {
            if (!isKnown && !isQueued && !inProgress) {
              await progress.addWordToLearn(w.id);
              if (mounted) setState(() {});
            } else {
              _openWord(w.id, wordText: w.text);
            }
          },
        ),
        onTap: () => _openWord(w.id, wordText: w.text),
      ),
    );
  }
}
