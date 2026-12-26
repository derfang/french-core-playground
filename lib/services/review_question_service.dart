import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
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

  QuestionTypeVariant get currentVariant {
    if (variants.isEmpty) {
      return QuestionTypeVariant(
        type: 'meaning',
        options: [ReviewOption(word.id, word.meaning.isNotEmpty ? word.meaning : word.text, true)],
        questionData: null,
      );
    }
    final safeIdx = currentVariantIndex.clamp(0, variants.length - 1);
    return variants[safeIdx];
  }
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
  }) async {
    if (index < 0 || index >= _currentSessionQueue.length) return null;
    if (_completedQuestions.containsKey(index)) {
      return _completedQuestions[index];
    }
    final future = _preparedQuestions.putIfAbsent(
      index,
      () => _buildPreparedQuestion(
        index,
        _currentSessionQueue[index].wordId,
        context: context,
      ),
    );
    try {
      final result = await future;
      if (result == null) {
        _preparedQuestions.remove(index);
      }
      return result;
    } catch (_) {
      _preparedQuestions.remove(index);
      return null;
    }
  }

  Future<PreparedReviewQuestion?> getOrPrepareQuestionForWord(
    int wordId, {
    BuildContext? context,
  }) async {
    if (_completedQuestionsByWord.containsKey(wordId)) {
      return _completedQuestionsByWord[wordId];
    }
    final future = _preparedQuestionsByWord.putIfAbsent(
      wordId,
      () => _buildPreparedQuestion(null, wordId, context: context),
    );
    try {
      final result = await future;
      if (result == null) {
        _preparedQuestionsByWord.remove(wordId);
      }
      return result;
    } catch (_) {
      _preparedQuestionsByWord.remove(wordId);
      return null;
    }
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

  /// Builds a local fallback [WordData] from [DictWord] so words remain
  /// reviewable even when offline or when remote word JSONs lack rich senses.
  static WordData buildFallbackWordData(DictWord word) {
    final def = word.meaning.trim().isNotEmpty ? word.meaning.trim() : word.text;
    return WordData(
      wordId: word.id,
      word: word.text,
      badge: word.badge,
      ipa: word.ipa,
      senses: [
        WordSense(
          id: 'fallback_${word.id}',
          de: def,
          ex: '',
          ty: word.badge,
        ),
      ],
      quotes: const [],
      videos: const [],
      audioSentences: const [],
      comparisons: const [],
      usage: '',
      wisdom: const [],
      facts: const [],
      collocations: const [],
      misspellings: '',
      phrases: const [],
      compounds: const [],
    );
  }

  /// Selects the best review quiz image, preferring the quizzed sense's own
  /// attached photo (or manual override) before falling back to the word cover.
  static String? selectDisplayImage(
    WordData wordData, {
    String? preferredUrl,
    int? targetSenseIndex,
    Map<String, String> senseOverrides = const {},
  }) {
    final uniqueImages = wordData.allImageUrls;
    if (uniqueImages.isEmpty) return null;

    if (targetSenseIndex != null) {
      final senseImages = wordData.imagesForSense(
        targetSenseIndex,
        senseOverrides: senseOverrides,
      );
      if (senseImages.isNotEmpty) {
        return senseImages.first;
      }
    }

    if (preferredUrl != null && uniqueImages.contains(preferredUrl)) {
      return preferredUrl;
    }

    if (wordData.senses.isNotEmpty) {
      final s0Images = wordData.imagesForSense(
        0,
        senseOverrides: senseOverrides,
      );
      if (s0Images.isNotEmpty) {
        return s0Images.first;
      }
    }

    return uniqueImages.first;
  }

  Future<PreparedReviewQuestion?> _buildPreparedQuestion(
    int? index,
    int wordId, {
    BuildContext? context,
  }) async {
    try {
      final word = DatabaseService.getWordById(wordId);
      if (word == null || word.text.trim().isEmpty) return null;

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
      } catch (e) {
        debugPrint('WordData fetch/parse fallback for word $wordId: $e');
      }

      if (wordData == null || wordData.senses.isEmpty) {
        if (word.meaning.trim().isEmpty && word.text.trim().isEmpty) {
          return null;
        }
        wordData = buildFallbackWordData(word);
      }

      String? exampleText;
      int? targetSenseIndex;
      AudioSentence? nativeSentence;
      if (wordData.audioSentences.isNotEmpty) {
        final list = wordData.audioSentences.toList()..shuffle();
        nativeSentence = list.first;
        exampleText = nativeSentence.text;
      } else {
        final indexedSensesWithEx = <MapEntry<int, String>>[];
        for (int i = 0; i < wordData.senses.length; i++) {
          final ex = wordData.senses[i].ex.trim();
          if (ex.isNotEmpty) {
            indexedSensesWithEx.add(MapEntry(i, ex));
          }
        }
        if (indexedSensesWithEx.isNotEmpty) {
          indexedSensesWithEx.shuffle();
          targetSenseIndex = indexedSensesWithEx.first.key;
          exampleText = indexedSensesWithEx.first.value;
        }
      }

      String? displayImageUrl;
      final preferredUrl = ProgressService().getPreferredImage(word.id);
      final senseOverrides =
          ProgressService().getSenseImageOverridesForWord(word.id);
      displayImageUrl = selectDisplayImage(
        wordData,
        preferredUrl: preferredUrl,
        targetSenseIndex: targetSenseIndex,
        senseOverrides: senseOverrides,
      );
      if (displayImageUrl != null && displayImageUrl.isNotEmpty) {
        try {
          final cached = await MediaCacheService.ensureMediaCached(
            word.id,
            displayImageUrl,
          );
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

      final hasMeaning = word.meaning.trim().isNotEmpty ||
          wordData.senses.any((s) => s.de.trim().isNotEmpty);
      final settings = SettingsService();
      final List<String> types = [];
      if (settings.enableMeaningQuestion && hasMeaning) types.add('meaning');
      if (settings.enableQuoteQuestion && wordData.quotes.isNotEmpty) {
        types.add('quote');
      }
      if (settings.enableSynonymQuestion &&
          wordData.senses.any((s) => s.sy.trim().isNotEmpty)) {
        types.add('synonym');
      }
      if (settings.enableAntonymQuestion &&
          wordData.senses.any((s) => s.op.trim().isNotEmpty)) {
        types.add('antonym');
      }
      if (settings.enableExampleQuestion &&
          (wordData.audioSentences.isNotEmpty ||
              wordData.senses.any((s) => s.ex.trim().isNotEmpty))) {
        types.add('example');
      }
      if (settings.enableMisspellingQuestion) {
        types.add('misspelling');
      }
      if (settings.enableSpellingQuestion && hasMeaning) {
        types.add('listening');
        types.add('spelling');
      }
      if (settings.enableCompareQuestion && wordData.comparisons.isNotEmpty) {
        types.add('compare');
      }

      if (types.isEmpty) types.add(hasMeaning ? 'meaning' : 'misspelling');
      types.shuffle();

      final List<QuestionTypeVariant> variants = [];
      for (final type in types) {
        try {
          final v = await _generateVariant(type, word, wordData);
          if (v != null && v.options.isNotEmpty) {
            variants.add(v);
          }
        } catch (e) {
          debugPrint('Variant $type skipped for word $wordId: $e');
        }
      }
      if (variants.isEmpty) {
        try {
          final fallbackType = hasMeaning ? 'meaning' : 'misspelling';
          final fallback = await _generateVariant(fallbackType, word, wordData);
          if (fallback != null && fallback.options.isNotEmpty) {
            variants.add(fallback);
          }
        } catch (_) {}
      }
      if (variants.isEmpty) {
        final fallbackMean = word.meaning.trim().isNotEmpty
            ? word.meaning.trim()
            : wordData.senses.first.de;
        variants.add(
          QuestionTypeVariant(
            type: 'meaning',
            options: [
              ReviewOption(word.id, fallbackMean.isNotEmpty ? fallbackMean : word.text, true),
              ...getRelevantDistractors(3, excludeId: word.id)
                  .where((d) => d.meaning.trim().isNotEmpty)
                  .map((d) => ReviewOption(d.id, d.meaning, false)),
            ]..shuffle(),
            questionData: null,
          ),
        );
      }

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
    } catch (e) {
      debugPrint('Failed building review question for word $wordId: $e');
      return null;
    }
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
      final targetMeaning = word.meaning.trim().isNotEmpty
          ? word.meaning.trim()
          : (data.senses.isNotEmpty ? data.senses.first.de.trim() : word.text);
      if (targetMeaning.isEmpty) return null;
      options.add(ReviewOption(word.id, targetMeaning, true));
      for (final d in distractors) {
        if (d.meaning.trim().isNotEmpty) {
          options.add(ReviewOption(d.id, d.meaning, false));
        }
      }
      if (options.length < 2) {
        for (final rw in DatabaseService.getRandomWords(6, excludeId: word.id)) {
          if (rw.meaning.trim().isNotEmpty &&
              !options.any((o) => o.id == rw.id)) {
            options.add(ReviewOption(rw.id, rw.meaning, false));
            if (options.length >= 4) break;
          }
        }
      }
    } else if (type == 'spelling') {
      final targetMeaning = word.meaning.trim().isNotEmpty
          ? word.meaning.trim()
          : (data.senses.isNotEmpty ? data.senses.first.de.trim() : word.text);
      questionData = targetMeaning;
      options.add(ReviewOption(word.id, word.text, true));
    } else if (type == 'quote' || type == 'example') {
      if (type == 'quote') {
        if (data.quotes.isEmpty) return null;
        final validQuotes =
            data.quotes.where((q) => q.text.trim().isNotEmpty).toList();
        if (validQuotes.isEmpty) return null;
        validQuotes.shuffle();
        questionData = validQuotes.first;
      } else {
        if (data.audioSentences.isNotEmpty) {
          final validAudio = data.audioSentences
              .where((a) => a.text.trim().isNotEmpty)
              .toList();
          if (validAudio.isNotEmpty) {
            validAudio.shuffle();
            questionData = validAudio.first.text.trim();
          }
        }
        if (questionData == null) {
          final sensesWithEx =
              data.senses.where((s) => s.ex.trim().isNotEmpty).toList();
          if (sensesWithEx.isEmpty) return null;
          sensesWithEx.shuffle();
          questionData = sensesWithEx.first.ex.trim();
        }
      }
      options.add(ReviewOption(word.id, word.text, true));
      for (final d in distractors) {
        if (d.text.trim().isNotEmpty) {
          options.add(ReviewOption(d.id, d.text, false));
        }
      }
    } else if (type == 'synonym' || type == 'antonym') {
      final isSynonym = type == 'synonym';
      final validSenses = data.senses
          .where((s) => isSynonym ? s.sy.trim().isNotEmpty : s.op.trim().isNotEmpty)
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
                (s) => isSynonym ? s.sy.trim().isNotEmpty : s.op.trim().isNotEmpty,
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

      int fallbackAttempts = 0;
      while (distractorTexts.length < 3 && fallbackAttempts < 15) {
        fallbackAttempts++;
        final fakes = DatabaseService.getRandomWords(6, excludeId: word.id)
            .map((w) => w.text.trim())
            .where((w) => w.isNotEmpty && w.toLowerCase() != word.text.toLowerCase())
            .take(3)
            .toList();
        if (fakes.isNotEmpty) {
          final text = fakes.join(', ');
          if (!distractorTexts.contains(text) && text != correctText) {
            distractorTexts.add(text);
          }
        }
      }

      if (distractorTexts.isEmpty) return null;
      final usableCount = distractors.isNotEmpty
          ? math.min(distractorTexts.length, math.max(distractors.length, 1))
          : distractorTexts.length;
      for (int i = 0; i < usableCount && i < 3; i++) {
        final optId = i < distractors.length ? distractors[i].id : -(i + 2);
        options.add(ReviewOption(optId, distractorTexts[i], false));
      }
      if (options.length < 2) return null;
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
