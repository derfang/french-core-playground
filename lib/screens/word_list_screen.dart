import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../services/database_service.dart';
import '../services/progress_service.dart';
import 'word_view_screen.dart';

class WordListScreen extends StatefulWidget {
  final String title;
  final List<DictWord> words;

  const WordListScreen({super.key, required this.title, required this.words});

  @override
  State<WordListScreen> createState() => _WordListScreenState();
}

class _WordListScreenState extends State<WordListScreen> {
  late List<DictWord> _words;

  @override
  void initState() {
    super.initState();
    _words = List.from(widget.words);
  }

  void _refreshList() {
    setState(() {
      final lower = widget.title.toLowerCase();
      if (lower.contains('known') || lower.contains('maîtris')) {
        _words = ProgressService()
            .knownWordIds
            .map(DatabaseService.getWordById)
            .whereType<DictWord>()
            .toList();
      } else if (lower.contains('learning') || lower.contains('cours')) {
        final ids = {
          ...ProgressService().queuedWordsToLearn,
          ...ProgressService().learningWords.map((p) => p.wordId),
        };
        _words = ids
            .map(DatabaseService.getWordById)
            .whereType<DictWord>()
            .toList();
      }
    });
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
              widget.title,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            backgroundColor: Colors.transparent,
            elevation: 0,
          ),
        ),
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
          child: _words.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.list_alt,
                        size: 64,
                        color: Colors.white24,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        AppStrings.t(
                          'No words in this list yet.',
                          'Aucun mot dans cette liste pour le moment.',
                        ),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(24),
                  itemCount: _words.length,
                  itemBuilder: (context, index) {
                    final dictWord = _words[index];
                    final isKnown =
                        ProgressService().knownWordIds.contains(dictWord.id);
                    final isLearning =
                        ProgressService().isInLearningQueue(dictWord.id) ||
                        ProgressService().getProgress(dictWord.id) != null;
                    final wordColor = isKnown
                        ? Colors.greenAccent
                        : (isLearning ? Colors.cyanAccent : Colors.white);

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Container(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black12,
                              blurRadius: 8,
                              offset: Offset(0, 4),
                            ),
                          ],
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.05),
                          ),
                        ),
                        child: Material(
                          color: Colors.transparent,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 8,
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    dictWord.text,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 18,
                                      color: wordColor,
                                    ),
                                  ),
                                ),
                                if (dictWord.badge.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      dictWord.badge,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: Colors.white70,
                                      ),
                                    ),
                                  ),
                                ],
                                if (dictWord.ipa.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Text(
                                    '/${dictWord.ipa}/',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.white38,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                dictWord.meaning,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  height: 1.3,
                                ),
                              ),
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primary.withValues(
                                  alpha: 0.2,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.arrow_forward_ios,
                                size: 14,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => WordViewScreen(
                                    wordId: dictWord.id,
                                    wordText: dictWord.text,
                                  ),
                                ),
                              ).then((_) => _refreshList());
                            },
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}
