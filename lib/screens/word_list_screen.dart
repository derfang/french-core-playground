import 'package:flutter/material.dart';
import '../services/database_service.dart';
import 'word_view_screen.dart';

class WordListScreen extends StatelessWidget {
  final String title;
  final List<DictWord> words;

  const WordListScreen({
    super.key,
    required this.title,
    required this.words,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isKnownList = title.toLowerCase().contains('known') ||
        title.toLowerCase().contains('maîtris');
    final isLearningList = title.toLowerCase().contains('learning') ||
        title.toLowerCase().contains('cours');

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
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
              constraints: const BoxConstraints(maxWidth: 800),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: words.isEmpty
                    ? const Center(
                        child: Text(
                          'Aucun mot dans cette liste pour le moment.',
                          style: TextStyle(color: Colors.white54, fontSize: 16),
                        ),
                      )
                    : ListView.builder(
                        physics: const BouncingScrollPhysics(),
                        itemCount: words.length,
                        itemBuilder: (context, index) {
                          final dictWord = words[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Container(
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.06),
                                ),
                              ),
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 8,
                                ),
                                title: Row(
                                  children: [
                                    Text(
                                      dictWord.text,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 18,
                                        color: isKnownList
                                            ? Colors.greenAccent
                                            : (isLearningList
                                                ? Colors.cyanAccent
                                                : Colors.white),
                                      ),
                                    ),
                                    if (dictWord.badge.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        dictWord.badge,
                                        style: const TextStyle(
                                          color: Colors.white54,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                    if (dictWord.ipa.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        '/${dictWord.ipa}/',
                                        style: const TextStyle(
                                          color: Colors.white38,
                                          fontSize: 12,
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
                                trailing: Icon(
                                  Icons.arrow_forward_ios,
                                  size: 16,
                                  color: theme.colorScheme.primary,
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
                                  );
                                },
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
