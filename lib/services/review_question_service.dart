import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models/word.dart';
import '../widgets/highlight_text.dart';
import 'database_service.dart';
import 'media_cache_service.dart';
import 'progress_service.dart';
import 'settings_service.dart';
import 'word_api_service.dart';

class ReviewOption {
  final int id;
  final String text;
  final bool isCorrect;
  ReviewOption(this.id, this.text, this.isCorrect);
}

class QuestionTypeVariant {
  final String type;
  final List<ReviewOption> options;
  final dynamic questionData;

  QuestionTypeVariant({
    required this.type,
    required this.options,
    required this.questionData,
  });
}

class PreparedReviewQuestion {
  final DictWord word;
  final WordData? wordData;
  final List<QuestionTypeVariant> variants;
  int currentVariantIndex;
  final String? displayImageUrl;
  final String? wordAudioPath;
  String? exampleAudioPath;
  Future<String?>? exampleAudioFuture;
  final String? exampleText;

  PreparedReviewQuestion({
    required this.word,
    required this.wordData,
    required this.variants,
    this.currentVariantIndex = 0,
    required this.displayImageUrl,
    this.wordAudioPath,
    this.exampleAudioPath,
    this.exampleAudioFuture,
    this.exampleText,
  });

  QuestionTypeVariant get currentVariant => variants[currentVariantIndex];
}

class ReviewQuestionService {
  static final ReviewQuestionService _instance =
      ReviewQuestionService._internal();
  factory ReviewQuestionService() => _instance;
  ReviewQuestionService._internal();

  List<WordProgress> _currentSessionQueue = [];
  final Map<int, Future<PreparedReviewQuestion?>> _preparedQuestions = {};
  final Map<int, PreparedReviewQuestion> _completedQuestions = {};
  final Map<int, Future<PreparedReviewQuestion?>> _preparedQuestionsByWord = {};
  final Map<int, PreparedReviewQuestion> _completedQuestionsByWord = {};
  bool _isSessionActive = false;

  bool get isSessionActive => _isSessionActive;
  List<WordProgress> get currentSessionQueue => _currentSessionQueue;

  PreparedReviewQuestion? getCachedQuestion(int index) =>
      _completedQuestions[index];

  void startReviewSession({BuildContext? context}) {
    _isSessionActive = false;
    prepareReviewSession(context: context, force: true);
    _isSessionActive = true;
  }

  void endReviewSession() {
    _isSessionActive = false;
    for (final q in _completedQuestions.values) {
      _deleteTempTtsAudio(q.exampleAudioPath);
    }
    _currentSessionQueue.clear();
    _preparedQuestions.clear();
    _completedQuestions.clear();
  }

  void prepareReviewSession({BuildContext? context, bool force = false}) {
    if (_isSessionActive && !force) return;

    final due = ProgressService().dueWords;
    if (due.isEmpty) {
      _currentSessionQueue.clear();
      _preparedQuestions.clear();
      _completedQuestions.clear();
      return;
    }

    final dueIds = due.map((e) => e.wordId).toSet();
    final currentIds = _currentSessionQueue.map((e) => e.wordId).toSet();

    if (_currentSessionQueue.isEmpty ||
        dueIds.difference(currentIds).isNotEmpty ||
        currentIds.difference(dueIds).isNotEmpty) {
      _currentSessionQueue = List<WordProgress>.from(due)..shuffle();
      _preparedQuestions.clear();
      _completedQuestions.clear();
    }

    if (_currentSessionQueue.isNotEmpty) {
      getOrPrepareQuestion(0, context: context).then((_) {
        for (int i = 1; i <= 3 && i < _currentSessionQueue.length; i++) {
          getOrPrepareQuestion(i);
        }
      });
    }
  }

  Future<PreparedReviewQuestion?> getOrPrepareQuestion(
    int index, {
    BuildContext? context,
  }) {
    if (index >= _currentSessionQueue.length) return Future.value(null);
    if (_completedQuestions.containsKey(index)) {
      return Future.value(_completedQuestions[index]);
    }
    return _preparedQuestions.putIfAbsent(
      index,
      () => _buildPreparedQuestion(
        index,
        _currentSessionQueue[index].wordId,
        context: context,
      ),
    );
  }

  Future<PreparedReviewQuestion?> getOrPrepareQuestionForWord(
    int wordId, {
    BuildContext? context,
  }) {
    if (_completedQuestionsByWord.containsKey(wordId)) {
      return Future.value(_completedQuestionsByWord[wordId]);
    }
    return _preparedQuestionsByWord.putIfAbsent(
      wordId,
      () => _buildPreparedQuestion(null, wordId, context: context),
    );
  }

  void deleteExampleAudio(int index) {
    final q = _completedQuestions[index];
    if (q != null) _deleteTempTtsAudio(q.exampleAudioPath);
  }

  void deleteExampleAudioForWord(int wordId) {
    final q = _completedQuestionsByWord[wordId];
    if (q != null) _deleteTempTtsAudio(q.exampleAudioPath);
  }

  void _deleteTempTtsAudio(String? path) {
    if (kIsWeb ||
        path == null ||
        path.isEmpty ||
        path.startsWith('http') ||
        path.startsWith('data:') ||
        path.contains('french_core_cache')) {
      return;
    }
    try {
      final file = File(path);
      if (file.existsSync()) file.delete().catchError((_) => file);
    } catch (_) {}
  }

  void resetSession() {
    for (final q in _completedQuestions.values) {
      _deleteTempTtsAudio(q.exampleAudioPath);
    }
    for (final q in _completedQuestionsByWord.values) {
      _deleteTempTtsAudio(q.exampleAudioPath);
    }
    _currentSessionQueue.clear();
    _preparedQuestions.clear();
    _completedQuestions.clear();
    _preparedQuestionsByWord.clear();
    _completedQuestionsByWord.clear();
  }

  List<DictWord> getRelevantDistractors(
    int count, {
    required int excludeId,
    Set<String>? excludeWords,
  }) {
    final progress = ProgressService();
    final Set<int> candidateIds = {
      for (final lp in progress.learningWords)
        if (lp.wordId != excludeId) lp.wordId,
      for (final qId in progress.queuedWordsToLearn)
        if (qId != excludeId) qId,
    };

    final lowerExclude =
        excludeWords?.map((e) => e.trim().toLowerCase()).toSet() ?? {};
    lowerExclude.addAll({'none', 'null', 'n/a', 'na'});

    final List<DictWord> pool = [];
    for (final id in candidateIds) {
      final w = DatabaseService.getWordById(id);
      if (w != null && !lowerExclude.contains(w.text.trim().toLowerCase())) {
        pool.add(w);
      }
    }

    pool.shuffle();
    final List<DictWord> results = pool.take(count).toList();

    if (results.length < count) {
      final existingIds = results.map((w) => w.id).toSet()..add(excludeId);
      final randomTop =
          DatabaseService.getRandomWords(count - results.length + 15);
      for (final rw in randomTop) {
        if (!existingIds.contains(rw.id) &&
            !lowerExclude.contains(rw.text.trim().toLowerCase())) {
          results.add(rw);
          existingIds.add(rw.id);
          if (results.length >= count) break;
        }
      }
    }
    return results;
  }

  /// Blanks out [targetWord] and its French inflections in [sentence] for fill-in-the-blank quizzes.
  static String maskTargetInFrenchSentence(String sentence, String targetWord) {
    final tokens = HighlightText.tokenize(sentence, targetWord, const {});
    final buf = StringBuffer();
    bool maskedAny = false;
    for (final t in tokens) {
      if (t.isSelf) {
        buf.write('_____');
        maskedAny = true;
      } else {
        buf.write(t.text);
      }
    }
    return maskedAny ? buf.toString() : sentence;
  }

  Future<PreparedReviewQuestion?> _buildPreparedQuestion(
    int? index,
    int wordId, {
    BuildContext? context,
  }) async {
    final word = DatabaseService.getWordById(wordId);
    if (word == null) return null;

    WordData? wordData;
    try {
      final raw = await WordApiService.fetchWordData(
        word.id.toString(),
        wordText: word.text,
        isPrefetch: true,
      );
      if (raw.isNotEmpty) {
        wordData = WordData.fromJson(word.id, raw);
      }
    } catch (_) {}

    if (wordData == null || wordData.senses.isEmpty) {
      return null;
    }

    String? displayImageUrl;
    final availableImages = <String>[];
    if (wordData.imageUrl != null && wordData.imageUrl!.isNotEmpty) {
      availableImages.add(wordData.imageUrl!);
    }
    for (final sense in wordData.senses) {
      if (sense.imageUrl != null && sense.imageUrl!.isNotEmpty) {
        availableImages.add(sense.imageUrl!);
      }
    }
    final uniqueImages = availableImages.toSet().toList();
    if (uniqueImages.isNotEmpty) {
      final preferredUrl = ProgressService().getPreferredImage(word.id);
      displayImageUrl =
          (preferredUrl != null && uniqueImages.contains(preferredUrl))
              ? preferredUrl
              : uniqueImages.first;
      try {
        final cached =
            await MediaCacheService.ensureMediaCached(word.id, displayImageUrl);
        final provider = (cached != null && cached.existsSync())
            ? FileImage(cached) as ImageProvider
            : NetworkImage(displayImageUrl);
        if (context != null && context.mounted) {
          await precacheImage(provider, context).catchError((_) {});
        }
      } catch (_) {}
    }

    String? wordAudioPath;
    try {
      wordAudioPath = await WordApiService.getAudioPath(
        word.id.toString(),
        wordText: word.text,
        isQuebec: SettingsService().preferQuebecAccent,
        useGoogleTts: false,
      );
    } catch (_) {}

    String? exampleText;
    AudioSentence? nativeSentence;
    if (wordData.audioSentences.isNotEmpty) {
      final list = wordData.audioSentences.toList()..shuffle();
      nativeSentence = list.first;
      exampleText = nativeSentence.text;
    } else {
      final sensesWithEx =
          wordData.senses.where((s) => s.ex.trim().isNotEmpty).toList();
      if (sensesWithEx.isNotEmpty) {
        sensesWithEx.shuffle();
        exampleText = sensesWithEx.first.ex.trim();
      }
    }

    final settings = SettingsService();
    final List<String> types = [];
    if (settings.enableMeaningQuestion) types.add('meaning');
    if (settings.enableQuoteQuestion && wordData.quotes.isNotEmpty) {
      types.add('quote');
    }
    if (settings.enableSynonymQuestion &&
        wordData.senses.any((s) => s.sy.isNotEmpty)) {
      types.add('synonym');
    }
    if (settings.enableAntonymQuestion &&
        wordData.senses.any((s) => s.op.isNotEmpty)) {
      types.add('antonym');
    }
    if (settings.enableExampleQuestion &&
        (wordData.audioSentences.isNotEmpty ||
            wordData.senses.any((s) => s.ex.isNotEmpty))) {
      types.add('example');
    }
    if (settings.enableMisspellingQuestion) {
      types.add('misspelling');
    }
    if (settings.enableSpellingQuestion) {
      types.add('listening');
      types.add('spelling');
    }
    if (settings.enableCompareQuestion && wordData.comparisons.isNotEmpty) {
      types.add('compare');
    }

    if (types.isEmpty) types.add('meaning');
    types.shuffle();

    final List<QuestionTypeVariant> variants = [];
    for (final type in types) {
      final v = await _generateVariant(type, word, wordData);
      if (v != null) variants.add(v);
    }
    if (variants.isEmpty) {
      final fallback = await _generateVariant('meaning', word, wordData);
      if (fallback != null) variants.add(fallback);
    }
    if (variants.isEmpty) return null;

    final prepared = PreparedReviewQuestion(
      word: word,
      wordData: wordData,
      variants: variants,
      currentVariantIndex: 0,
      displayImageUrl: displayImageUrl,
      wordAudioPath: wordAudioPath,
      exampleAudioPath: null,
      exampleText: exampleText,
    );

    if (nativeSentence != null) {
      prepared.exampleAudioFuture = () async {
        try {
          final path = await WordApiService.getNativeSentenceAudioPath(
            word.id,
            nativeSentence!.audioUrl,
          );
          prepared.exampleAudioPath = path;
          return path;
        } catch (_) {
          return null;
        }
      }();
    } else if (exampleText != null && exampleText.isNotEmpty) {
      final sentenceText = 'Par exemple, $exampleText';
      prepared.exampleAudioFuture = () async {
        try {
          final path = await WordApiService.getSentenceAudioPath(
            sentenceText,
            isQuebec: SettingsService().preferQuebecAccent,
          );
          prepared.exampleAudioPath = path;
          return path;
        } catch (_) {
          return null;
        }
      }();
    }

    if (index != null) _completedQuestions[index] = prepared;
    _completedQuestionsByWord[wordId] = prepared;
    return prepared;
  }

  Future<QuestionTypeVariant?> _generateVariant(
    String type,
    DictWord word,
    WordData data,
  ) async {
    dynamic questionData;
    final List<ReviewOption> options = [];
    final distractors = getRelevantDistractors(3, excludeId: word.id);

    if (type == 'meaning' || type == 'listening') {
      options.add(ReviewOption(word.id, word.meaning, true));
      for (final d in distractors) {
        options.add(ReviewOption(d.id, d.meaning, false));
      }
    } else if (type == 'spelling') {
      questionData = word.meaning;
      options.add(ReviewOption(word.id, word.text, true));
    } else if (type == 'quote' || type == 'example') {
      if (type == 'quote') {
        if (data.quotes.isEmpty) return null;
        questionData = (data.quotes.toList()..shuffle()).first;
      } else {
        if (data.audioSentences.isNotEmpty) {
          questionData = (data.audioSentences.toList()..shuffle()).first.text;
        } else {
          final sensesWithEx =
              data.senses.where((s) => s.ex.isNotEmpty).toList();
          if (sensesWithEx.isEmpty) return null;
          sensesWithEx.shuffle();
          questionData = sensesWithEx.first.ex;
        }
      }
      options.add(ReviewOption(word.id, word.text, true));
      for (final d in distractors) {
        options.add(ReviewOption(d.id, d.text, false));
      }
    } else if (type == 'synonym' || type == 'antonym') {
      final isSynonym = type == 'synonym';
      final validSenses = data.senses
          .where((s) => isSynonym ? s.sy.isNotEmpty : s.op.isNotEmpty)
          .toList();
      if (validSenses.isEmpty) return null;
      final sense = validSenses.first;
      final rawList = isSynonym ? sense.sy : sense.op;
      final targetWords = rawList
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty && e.toLowerCase() != word.text.toLowerCase())
          .toList()
        ..shuffle();
      if (targetWords.isEmpty) return null;
      final correctText = targetWords.take(3).join(', ');
      questionData = correctText;
      options.add(ReviewOption(word.id, correctText, true));

      final potential = getRelevantDistractors(10, excludeId: word.id);
      final List<String> distractorTexts = [];
      await Future.wait(
        potential.map((d) async {
          if (distractorTexts.length >= 3) return;
          try {
            final raw = await WordApiService.fetchWordData(
              d.id.toString(),
              wordText: d.text,
              isPrefetch: true,
            );
            if (raw.isNotEmpty) {
              final wd = WordData.fromJson(d.id, raw);
              final ds = wd.senses.firstWhere(
                (s) => isSynonym ? s.sy.isNotEmpty : s.op.isNotEmpty,
                orElse: () => WordSense(id: '', de: '', ex: '', ty: ''),
              );
              final dRaw = isSynonym ? ds.sy : ds.op;
              if (dRaw.isNotEmpty) {
                final dw = dRaw
                    .split(',')
                    .map((e) => e.trim())
                    .where((w) => w.isNotEmpty)
                    .toList()
                  ..shuffle();
                if (dw.isNotEmpty) {
                  final text = dw.take(3).join(', ');
                  if (!distractorTexts.contains(text) &&
                      text != correctText &&
                      distractorTexts.length < 3) {
                    distractorTexts.add(text);
                  }
                }
              }
            }
          } catch (_) {}
        }),
      );

      while (distractorTexts.length < 3) {
        final fakes = DatabaseService.getRandomWords(6, excludeId: word.id)
            .map((w) => w.text.trim())
            .where((w) => w.isNotEmpty && w.toLowerCase() != word.text.toLowerCase())
            .take(3)
            .toList();
        if (fakes.length == 3) {
          final text = fakes.join(', ');
          if (!distractorTexts.contains(text) && text != correctText) {
            distractorTexts.add(text);
          }
        }
      }

      for (int i = 0; i < 3; i++) {
        options.add(ReviewOption(distractors[i].id, distractorTexts[i], false));
      }
    } else if (type == 'compare') {
      if (data.comparisons.isEmpty) return null;
      final comp = (data.comparisons.toList()..shuffle()).first;
      questionData = comp;
      final exclude = data.comparisons.map((c) => c.word.toLowerCase()).toSet()
        ..add(word.text.toLowerCase());
      options.add(ReviewOption(word.id, word.text, true));
      for (final d
          in getRelevantDistractors(3, excludeId: word.id, excludeWords: exclude)) {
        options.add(ReviewOption(d.id, d.text, false));
      }
    } else if (type == 'misspelling') {
      final miss = data.misspellings
          .split(RegExp(r'[,|]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty && e.toLowerCase() != word.text.toLowerCase())
          .toList();
      miss.shuffle();
      final selectedMiss = miss.take(3).toList();
      int attempts = 0;
      while (selectedMiss.length < 3 && attempts < 12) {
        attempts++;
        final trap = _generateFrenchTrap(word.text, attempts);
        if (!selectedMiss.contains(trap) && trap != word.text) {
          selectedMiss.add(trap);
        }
      }
      if (selectedMiss.length < 3) return null;
      options.add(ReviewOption(word.id, word.text, true));
      for (final m in selectedMiss) {
        options.add(ReviewOption(-1, m, false));
      }
    }

    options.shuffle();
    return QuestionTypeVariant(
      type: type,
      options: options,
      questionData: questionData,
    );
  }

  String _generateFrenchTrap(String word, int seed) {
    final lower = word.toLowerCase();
    // 1. Swap/strip French diacritics for realistic accent traps
    const swaps = {
      'é': ['è', 'ê', 'e'],
      'è': ['é', 'ê', 'e'],
      'ê': ['é', 'è', 'e'],
      'à': ['a', 'â'],
      'â': ['a', 'à'],
      'ç': ['c', 'ss'],
      'î': ['i', 'ï'],
      'ô': ['o'],
      'û': ['u', 'ù'],
      'œ': ['oe', 'e'],
    };
    if (seed == 1) {
      for (final entry in swaps.entries) {
        if (lower.contains(entry.key)) {
          return lower.replaceFirst(entry.key, entry.value.first);
        }
      }
    }
    // 2. Common French silent-letter / double-consonant variations
    if (seed == 2 && lower.endsWith('e') && lower.length > 3) {
      return '${lower.substring(0, lower.length - 1)}es';
    }
    if (seed == 3 && lower.length > 3) {
      return '${lower}e';
    }
    // 3. Adjacent character transposition
    if (lower.length > 3) {
      final idx = 1 + (seed % (lower.length - 2));
      final chars = lower.split('');
      final tmp = chars[idx];
      chars[idx] = chars[idx + 1];
      chars[idx + 1] = tmp;
      return chars.join();
    }
    return '${lower}s';
  }
}
