import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'media_cache_service.dart';
import 'settings_service.dart';
import 'sync_service.dart';

class WordProgress {
  final int wordId;
  int rememberCount; // 0 to 11 (11 -> Mastered/Known)
  DateTime practiceDue;
  DateTime? lastReviewed;

  WordProgress({
    required this.wordId,
    required this.rememberCount,
    required this.practiceDue,
    this.lastReviewed,
  });

  factory WordProgress.fromJson(Map<String, dynamic> json) {
    DateTime? reviewed;
    if (json['LastReviewed'] != null) {
      try {
        reviewed = DateTime.parse(json['LastReviewed'].toString());
      } catch (_) {}
    }
    return WordProgress(
      wordId: (json['WordId'] as num?)?.toInt() ?? 0,
      rememberCount: (json['RememberCount'] as num?)?.toInt() ?? 0,
      practiceDue: json['PracticeDue'] != null
          ? DateTime.parse(json['PracticeDue'].toString())
          : DateTime.now(),
      lastReviewed: reviewed,
    );
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'WordId': wordId,
      'RememberCount': rememberCount,
      'PracticeDue': practiceDue.toIso8601String(),
    };
    if (lastReviewed != null) {
      map['LastReviewed'] = lastReviewed!.toIso8601String();
    }
    return map;
  }
}

class SyncMergeResult {
  final int cloudEntriesProcessed;
  final int localUpdatedFromCloud;
  final int localKeptNewer;
  final int masteredCleaned;
  final bool hasLocalChangesToUpload;

  SyncMergeResult({
    required this.cloudEntriesProcessed,
    required this.localUpdatedFromCloud,
    required this.localKeptNewer,
    required this.masteredCleaned,
    required this.hasLocalChangesToUpload,
  });
}

class ProgressService {
  static final ProgressService _instance = ProgressService._internal();
  factory ProgressService() => _instance;
  ProgressService._internal();

  final Map<int, WordProgress> _progressMap = {};
  final Set<int> _knownWordIds = {};
  Set<int> _queuedWordsToLearn = {};
  DateTime? _queuedWordsLastUpdated;
  DateTime? get queuedWordsLastUpdated => _queuedWordsLastUpdated;
  final ValueNotifier<int> toLearnCountNotifier = ValueNotifier<int>(0);
  final Map<int, String> _preferredImages = {};
  final Map<String, String> _preferredSenseImages = {};
  Set<int> _pendingSyncWordIds = {};
  final ValueNotifier<int> pendingSyncCountNotifier = ValueNotifier<int>(0);

  final List<Duration> stepIntervals = const [
    Duration(days: 0),
    Duration(days: 1),
    Duration(days: 2),
    Duration(days: 3),
    Duration(days: 4),
    Duration(days: 7),
    Duration(days: 14),
    Duration(days: 30),
    Duration(days: 60),
    Duration(days: 90),
    Duration(days: 180),
    Duration(days: 365),
  ];

  Future<String> _getAppDir() async {
    final Directory dir;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      dir = await getApplicationSupportDirectory();
    } else {
      dir = await getApplicationDocumentsDirectory();
    }
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  @visibleForTesting
  void resetForTesting() {
    _progressMap.clear();
    _knownWordIds.clear();
    _queuedWordsToLearn.clear();
    _queuedWordsLastUpdated = null;
    _preferredImages.clear();
    _preferredSenseImages.clear();
    _pendingSyncWordIds.clear();
    pendingSyncCountNotifier.value = 0;
    toLearnCountNotifier.value = 0;
  }

  Future<File> _getSaveFile(String filename) async {
    final dir = await _getAppDir();
    return File('$dir/$filename');
  }

  Future<void> _loadPendingSync() async {
    try {
      final file = await _getSaveFile('local_pending_sync.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          final List<dynamic> data = json.decode(content);
          _pendingSyncWordIds = data.map((e) => (e as num).toInt()).toSet();
          pendingSyncCountNotifier.value = _pendingSyncWordIds.length;
        }
      }
    } catch (e) {
      debugPrint('Error loading pending sync words: $e');
    }
  }

  Future<void> savePendingSync() async {
    final file = await _getSaveFile('local_pending_sync.json');
    await file.writeAsString(json.encode(_pendingSyncWordIds.toList()));
  }

  Set<int> get pendingSyncWordIds => Set.unmodifiable(_pendingSyncWordIds);

  void markPendingSync(int wordId) {
    _pendingSyncWordIds.add(wordId);
    pendingSyncCountNotifier.value = _pendingSyncWordIds.length;
  }

  void clearPendingSync(Iterable<int> wordIds) {
    _pendingSyncWordIds.removeAll(wordIds);
    pendingSyncCountNotifier.value = _pendingSyncWordIds.length;
  }

  void clearAllPendingSync() {
    _pendingSyncWordIds.clear();
    pendingSyncCountNotifier.value = 0;
  }

  Future<void> _loadKnownWords() async {
    try {
      final file = await _getSaveFile('local_known_words.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          final List<dynamic> data = json.decode(content);
          _knownWordIds
            ..clear()
            ..addAll(data.map((e) => (e as num).toInt()));
        }
      }
    } catch (e) {
      debugPrint('Error loading known words: $e');
    }
  }

  Future<void> _saveKnownWords() async {
    final file = await _getSaveFile('local_known_words.json');
    await file.writeAsString(json.encode(_knownWordIds.toList()));
  }

  Future<void> _loadToLearnWords() async {
    try {
      final file = await _getSaveFile('local_to_learn.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          final dynamic data = json.decode(content);
          if (data is List) {
            _queuedWordsToLearn = data.map((e) => (e as num).toInt()).toSet();
          } else if (data is Map) {
            final list = data['words'] as List?;
            if (list != null) {
              _queuedWordsToLearn = list.map((e) => (e as num).toInt()).toSet();
            }
            if (data['lastUpdated'] != null) {
              _queuedWordsLastUpdated =
                  DateTime.tryParse(data['lastUpdated'].toString());
            }
          }
          toLearnCountNotifier.value = _queuedWordsToLearn.length;
        }
      }
    } catch (e) {
      debugPrint('Error loading to-learn words: $e');
    }
  }

  Future<void> _saveToLearnWords() async {
    final file = await _getSaveFile('local_to_learn.json');
    final Map<String, dynamic> data = {
      'words': _queuedWordsToLearn.toList(),
      'lastUpdated': _queuedWordsLastUpdated?.toIso8601String() ??
          DateTime.now().toIso8601String(),
    };
    await file.writeAsString(json.encode(data));
    toLearnCountNotifier.value = _queuedWordsToLearn.length;
  }

  Future<void> _loadPreferredImages() async {
    try {
      final file = await _getSaveFile('local_preferred_images.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          final Map<String, dynamic> data = json.decode(content);
          _preferredImages
            ..clear()
            ..addAll(data.map((k, v) => MapEntry(int.parse(k), v.toString())));
        }
      }
    } catch (e) {
      debugPrint('Error loading preferred images: $e');
    }
  }

  Future<void> _savePreferredImages() async {
    final file = await _getSaveFile('local_preferred_images.json');
    await file.writeAsString(
      json.encode(_preferredImages.map((k, v) => MapEntry(k.toString(), v))),
    );
  }

  Future<void> _loadPreferredSenseImages() async {
    try {
      final file = await _getSaveFile('local_sense_images.json');
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          final Map<String, dynamic> data = json.decode(content);
          _preferredSenseImages
            ..clear()
            ..addAll(data.map((k, v) => MapEntry(k, v.toString())));
        }
      }
    } catch (e) {
      debugPrint('Error loading preferred sense images: $e');
    }
  }

  Future<void> _savePreferredSenseImages() async {
    final file = await _getSaveFile('local_sense_images.json');
    await file.writeAsString(json.encode(_preferredSenseImages));
  }

  Future<void> init({bool attachSync = true}) async {
    await _loadKnownWords();
    await _loadToLearnWords();
    await _loadPreferredImages();
    await _loadPreferredSenseImages();
    await _loadPendingSync();
    final file = await _getSaveFile('local_progress.json');
    if (await file.exists()) {
      final jsonString = await file.readAsString();
      if (jsonString.isNotEmpty) {
        final List<dynamic> data = json.decode(jsonString);
        for (final item in data) {
          final p = WordProgress.fromJson(Map<String, dynamic>.from(item as Map));
          _progressMap[p.wordId] = p;
        }
      }
    }
    if (attachSync) {
      SyncService();
    }
  }

  Future<int> importFromExternalStorage() async {
    int imported = 0;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          final dir = await _getAppDir();
          for (final name in const [
            'local_progress.json',
            'local_known_words.json',
            'local_to_learn.json',
            'local_preferred_images.json',
            'local_pending_sync.json',
          ]) {
            final src = File('${extDir.path}/$name');
            if (await src.exists() && await src.length() > 10) {
              final dst = File('$dir/$name');
              await dst.writeAsBytes(await src.readAsBytes());
              imported++;
            }
          }
        }
      } catch (e) {
        debugPrint('Error importing from external storage: $e');
      }
    }
    if (imported > 0) {
      await _loadKnownWords();
      await _loadToLearnWords();
      await _loadPreferredImages();
      await _loadPreferredSenseImages();
      await _loadPendingSync();
      final pFile = await _getSaveFile('local_progress.json');
      if (await pFile.exists()) {
        final jsonString = await pFile.readAsString();
        if (jsonString.isNotEmpty) {
          _progressMap.clear();
          final List<dynamic> data = json.decode(jsonString);
          for (final item in data) {
            final p =
                WordProgress.fromJson(Map<String, dynamic>.from(item as Map));
            _progressMap[p.wordId] = p;
          }
        }
      }
      for (final p in _progressMap.values) {
        markPendingSync(p.wordId);
      }
      await savePendingSync();
    }
    return imported;
  }

  Future<void> save() async {
    final file = await _getSaveFile('local_progress.json');
    final data = _progressMap.values.map((p) => p.toJson()).toList();
    await file.writeAsString(json.encode(data));
  }

  SyncMergeResult mergeFromCloud({
    Map<String, dynamic>? cloudProgressMap,
    List<dynamic>? cloudKnownWords,
    List<dynamic>? cloudQueuedWords,
    String? cloudQueuedWordsLastUpdated,
    Map<String, dynamic>? cloudPreferredImages,
    Map<String, dynamic>? cloudPreferredSenseImages,
  }) {
    int updatedFromCloud = 0;
    int keptLocalNewer = 0;
    int masteredCleaned = 0;
    bool hasLocalChanges = _pendingSyncWordIds.isNotEmpty;

    if (cloudKnownWords != null) {
      for (final wordIdNum in cloudKnownWords) {
        _knownWordIds.add((wordIdNum as num).toInt());
      }
    }

    for (final knownId in _knownWordIds) {
      if (_progressMap.remove(knownId) != null) {
        masteredCleaned++;
        hasLocalChanges = true;
      }
      if (_queuedWordsToLearn.remove(knownId)) {
        hasLocalChanges = true;
      }
    }

    if (cloudProgressMap != null) {
      for (final entry in cloudProgressMap.entries) {
        final wordId = int.tryParse(entry.key.toString());
        if (wordId == null) continue;
        if (_knownWordIds.contains(wordId)) {
          hasLocalChanges = true;
          continue;
        }

        final cloudProgress =
            WordProgress.fromJson(Map<String, dynamic>.from(entry.value as Map));
        final localProgress = _progressMap[wordId];

        if (localProgress == null) {
          _progressMap[wordId] = cloudProgress;
          _queuedWordsToLearn.remove(wordId);
          updatedFromCloud++;
        } else {
          if (_pendingSyncWordIds.contains(wordId)) {
            keptLocalNewer++;
            hasLocalChanges = true;
            continue;
          }

          final cloudReviewed = cloudProgress.lastReviewed;
          final localReviewed = localProgress.lastReviewed;

          if (cloudReviewed != null && localReviewed != null) {
            if (cloudReviewed.isAfter(localReviewed)) {
              _progressMap[wordId] = cloudProgress;
              _queuedWordsToLearn.remove(wordId);
              updatedFromCloud++;
            } else if (localReviewed.isAfter(cloudReviewed)) {
              keptLocalNewer++;
              hasLocalChanges = true;
            } else if (cloudProgress.practiceDue.isAfter(localProgress.practiceDue)) {
              _progressMap[wordId] = cloudProgress;
              _queuedWordsToLearn.remove(wordId);
              updatedFromCloud++;
            } else if (localProgress.practiceDue.isAfter(cloudProgress.practiceDue)) {
              keptLocalNewer++;
              hasLocalChanges = true;
            }
          } else if (cloudReviewed != null && localReviewed == null) {
            _progressMap[wordId] = cloudProgress;
            _queuedWordsToLearn.remove(wordId);
            updatedFromCloud++;
          } else if (localReviewed != null && cloudReviewed == null) {
            keptLocalNewer++;
            hasLocalChanges = true;
          } else {
            if (cloudProgress.rememberCount > localProgress.rememberCount) {
              _progressMap[wordId] = cloudProgress;
              _queuedWordsToLearn.remove(wordId);
              updatedFromCloud++;
            } else if (localProgress.rememberCount > cloudProgress.rememberCount) {
              keptLocalNewer++;
              hasLocalChanges = true;
            } else if (cloudProgress.practiceDue.isAfter(localProgress.practiceDue)) {
              _progressMap[wordId] = cloudProgress;
              _queuedWordsToLearn.remove(wordId);
              updatedFromCloud++;
            } else if (localProgress.practiceDue.isAfter(cloudProgress.practiceDue)) {
              keptLocalNewer++;
              hasLocalChanges = true;
            }
          }
        }
      }

      for (final localWordId in _progressMap.keys) {
        if (!cloudProgressMap.containsKey(localWordId.toString())) {
          hasLocalChanges = true;
          break;
        }
      }
    }

    for (final inProgressId in _progressMap.keys) {
      if (_queuedWordsToLearn.remove(inProgressId)) {
        hasLocalChanges = true;
      }
    }

    if (cloudQueuedWords != null) {
      final cloudSet = cloudQueuedWords
          .map((e) => (e as num).toInt())
          .where((id) => !_knownWordIds.contains(id) && !_progressMap.containsKey(id))
          .toSet();

      final cloudQueueTime = cloudQueuedWordsLastUpdated != null
          ? DateTime.tryParse(cloudQueuedWordsLastUpdated)
          : null;

      if (cloudQueueTime != null &&
          (_queuedWordsLastUpdated == null ||
              cloudQueueTime.isAfter(_queuedWordsLastUpdated!))) {
        if (!setEquals(_queuedWordsToLearn, cloudSet)) {
          _queuedWordsToLearn = Set<int>.from(cloudSet);
          _queuedWordsLastUpdated = cloudQueueTime;
          updatedFromCloud++;
        }
      } else if (_queuedWordsLastUpdated != null &&
          (cloudQueueTime == null ||
              _queuedWordsLastUpdated!.isAfter(cloudQueueTime))) {
        for (final qId in cloudSet) {
          if (_queuedWordsToLearn.add(qId)) {
            updatedFromCloud++;
          }
        }
        if (!setEquals(_queuedWordsToLearn, cloudSet)) {
          hasLocalChanges = true;
        }
      } else if (!setEquals(_queuedWordsToLearn, cloudSet)) {
        for (final qId in cloudSet) {
          if (_queuedWordsToLearn.add(qId)) {
            updatedFromCloud++;
          }
        }
        if (!cloudSet.containsAll(_queuedWordsToLearn)) {
          hasLocalChanges = true;
        }
      }
      toLearnCountNotifier.value = _queuedWordsToLearn.length;
    }

    if (cloudPreferredImages != null) {
      for (final entry in cloudPreferredImages.entries) {
        final wordId = int.tryParse(entry.key.toString());
        if (wordId != null && !_preferredImages.containsKey(wordId)) {
          _preferredImages[wordId] = entry.value.toString();
        }
      }
    }

    if (cloudPreferredSenseImages != null) {
      for (final entry in cloudPreferredSenseImages.entries) {
        final key = entry.key.toString().trim();
        final val = entry.value?.toString().trim() ?? '';
        if (key.isNotEmpty &&
            val.isNotEmpty &&
            !_preferredSenseImages.containsKey(key)) {
          _preferredSenseImages[key] = val;
        }
      }
    }

    return SyncMergeResult(
      cloudEntriesProcessed: cloudProgressMap?.length ?? 0,
      localUpdatedFromCloud: updatedFromCloud,
      localKeptNewer: keptLocalNewer,
      masteredCleaned: masteredCleaned,
      hasLocalChangesToUpload: hasLocalChanges,
    );
  }

  Future<void> saveAllLocal() async {
    await save();
    await _saveKnownWords();
    await _saveToLearnWords();
    await _savePreferredImages();
    await _savePreferredSenseImages();
    await savePendingSync();
  }

  WordProgress? getProgress(int wordId) => _progressMap[wordId];

  Future<void> addWordToLearn(int wordId) async {
    if (!_progressMap.containsKey(wordId) && !_knownWordIds.contains(wordId)) {
      _queuedWordsToLearn.add(wordId);
      _queuedWordsLastUpdated = DateTime.now();
      toLearnCountNotifier.value = _queuedWordsToLearn.length;
      markPendingSync(wordId);
      await _saveToLearnWords();
      await savePendingSync();
      SyncService().pushQueuedWord(wordId, true);
    }
  }

  Future<void> graduateWord(int wordId) async {
    _queuedWordsToLearn.remove(wordId);
    _queuedWordsLastUpdated = DateTime.now();
    toLearnCountNotifier.value = _queuedWordsToLearn.length;
    markPendingSync(wordId);
    await _saveToLearnWords();
    SyncService().pushQueuedWord(wordId, false);

    if (!_progressMap.containsKey(wordId)) {
      _progressMap[wordId] = WordProgress(
        wordId: wordId,
        rememberCount: 1,
        practiceDue: DateTime.now().add(stepIntervals[1]),
        lastReviewed: DateTime.now(),
      );
      await save();
      await savePendingSync();
      SyncService().pushProgress(wordId, _progressMap[wordId]!.toJson());
    }
  }

  bool isInLearningQueue(int wordId) => _queuedWordsToLearn.contains(wordId);

  List<int> get queuedWordsToLearn => _queuedWordsToLearn.toList();

  Future<void> markAsKnown(int wordId) async {
    _progressMap.remove(wordId);
    _knownWordIds.add(wordId);
    _queuedWordsToLearn.remove(wordId);
    _queuedWordsLastUpdated = DateTime.now();
    toLearnCountNotifier.value = _queuedWordsToLearn.length;
    markPendingSync(wordId);
    await _saveKnownWords();
    await _saveToLearnWords();
    await save();
    await savePendingSync();
    MediaCacheService.clearWordCache(wordId);
    SyncService().pushKnownWord(wordId, true);
    SyncService().pushProgress(wordId, null);
    SyncService().pushQueuedWord(wordId, false);
  }

  Future<void> markAsToLearn(int wordId) async {
    _progressMap.remove(wordId);
    _knownWordIds.remove(wordId);
    _queuedWordsToLearn.add(wordId);
    _queuedWordsLastUpdated = DateTime.now();
    toLearnCountNotifier.value = _queuedWordsToLearn.length;
    markPendingSync(wordId);
    await _saveKnownWords();
    await _saveToLearnWords();
    await save();
    await savePendingSync();
    SyncService().pushKnownWord(wordId, false);
    SyncService().pushProgress(wordId, null);
    SyncService().pushQueuedWord(wordId, true);
  }

  Future<void> recordReview(int wordId, bool isCorrect) async {
    var p = _progressMap[wordId];
    if (p == null) {
      p = WordProgress(
        wordId: wordId,
        rememberCount: 0,
        practiceDue: DateTime.now(),
        lastReviewed: DateTime.now(),
      );
      _progressMap[wordId] = p;
    }

    p.lastReviewed = DateTime.now();

    if (isCorrect) {
      if (p.rememberCount >= 11) {
        _progressMap.remove(wordId);
        _knownWordIds.add(wordId);
        markPendingSync(wordId);
        await _saveKnownWords();
        await save();
        await savePendingSync();
        MediaCacheService.clearWordCache(wordId);
        SyncService().pushKnownWord(wordId, true);
        SyncService().pushProgress(wordId, null);
        return;
      } else {
        p.rememberCount++;
      }
    } else {
      final penaltyMode = SettingsService().reviewMistakePenalty;
      if (penaltyMode == 'oneStep') {
        if (p.rememberCount > 1) p.rememberCount--;
      } else {
        p.rememberCount = 1;
      }
    }

    if (p.rememberCount <= 11) {
      p.practiceDue = DateTime.now().add(stepIntervals[p.rememberCount]);
    }

    markPendingSync(wordId);
    await save();
    await savePendingSync();
    SyncService().pushProgress(wordId, p.toJson());
  }

  Future<void> overrideReviewOutcome(
    int wordId,
    int initialStep,
    bool treatedAsCorrect,
  ) async {
    if (treatedAsCorrect) {
      if (initialStep >= 11) {
        _progressMap.remove(wordId);
        _knownWordIds.add(wordId);
        markPendingSync(wordId);
        await _saveKnownWords();
        await save();
        await savePendingSync();
        MediaCacheService.clearWordCache(wordId);
        SyncService().pushKnownWord(wordId, true);
        SyncService().pushProgress(wordId, null);
        return;
      }

      _knownWordIds.remove(wordId);
      final newCount = initialStep + 1;
      var p = _progressMap[wordId];
      if (p == null) {
        p = WordProgress(
          wordId: wordId,
          rememberCount: newCount,
          practiceDue: DateTime.now().add(stepIntervals[newCount]),
          lastReviewed: DateTime.now(),
        );
        _progressMap[wordId] = p;
      } else {
        p.rememberCount = newCount;
        p.lastReviewed = DateTime.now();
        p.practiceDue = DateTime.now().add(stepIntervals[newCount]);
      }

      markPendingSync(wordId);
      await save();
      await savePendingSync();
      SyncService().pushProgress(wordId, p.toJson());
      SyncService().pushKnownWord(wordId, false);
    } else {
      if (_knownWordIds.remove(wordId)) {
        await _saveKnownWords();
        SyncService().pushKnownWord(wordId, false);
      }

      final penaltyMode = SettingsService().reviewMistakePenalty;
      final int newCount = penaltyMode == 'oneStep'
          ? (initialStep > 1 ? initialStep - 1 : 1)
          : 1;

      var p = _progressMap[wordId];
      if (p == null) {
        p = WordProgress(
          wordId: wordId,
          rememberCount: newCount,
          practiceDue: DateTime.now().add(stepIntervals[newCount]),
          lastReviewed: DateTime.now(),
        );
        _progressMap[wordId] = p;
      } else {
        p.rememberCount = newCount;
        p.lastReviewed = DateTime.now();
        p.practiceDue = DateTime.now().add(stepIntervals[newCount]);
      }

      markPendingSync(wordId);
      await save();
      await savePendingSync();
      SyncService().pushProgress(wordId, p.toJson());
    }
  }

  List<WordProgress> get dueWords {
    final now = DateTime.now();
    return _progressMap.values
        .where((p) => p.rememberCount <= 11 && p.practiceDue.isBefore(now))
        .toList();
  }

  List<WordProgress> get learningWords => _progressMap.values
      .where((p) => p.rememberCount > 0 && p.rememberCount <= 11)
      .toList();

  List<WordProgress> get allProgress => _progressMap.values.toList();

  Set<int> get knownWordIds => _knownWordIds;

  Map<int, String> get preferredImages => _preferredImages;

  String? getPreferredImage(int wordId) => _preferredImages[wordId];

  Future<void> setPreferredImage(int wordId, String imageUrl) async {
    _preferredImages[wordId] = imageUrl;
    await _savePreferredImages();
    SyncService().pushPreferredImage(wordId, imageUrl);
  }

  Map<String, String> get preferredSenseImages =>
      Map.unmodifiable(_preferredSenseImages);

  String? getPreferredSenseImage(int wordId, String senseId) =>
      _preferredSenseImages['$wordId:$senseId'];

  Map<String, String> getSenseImageOverridesForWord(int wordId) {
    final prefix = '$wordId:';
    return Map.fromEntries(
      _preferredSenseImages.entries.where((e) => e.key.startsWith(prefix)),
    );
  }

  Future<void> setPreferredSenseImage(
    int wordId,
    String senseId,
    String? imageUrl,
  ) async {
    final targetKey = '$wordId:$senseId';
    final cleanUrl = imageUrl?.trim() ?? '';
    if (cleanUrl.isEmpty) {
      _preferredSenseImages.remove(targetKey);
      await _savePreferredSenseImages();
      SyncService().pushPreferredSenseImage(wordId, senseId, null);
      return;
    }

    // Reassign cleanly if this same image was previously pinned to another sense of the same word.
    final prefix = '$wordId:';
    final clearedSenseIds = <String>[];
    final keysToRemove = <String>[];
    _preferredSenseImages.forEach((k, v) {
      if (k.startsWith(prefix) && k != targetKey && v.trim() == cleanUrl) {
        keysToRemove.add(k);
        clearedSenseIds.add(k.substring(prefix.length));
      }
    });
    for (final k in keysToRemove) {
      _preferredSenseImages.remove(k);
    }

    _preferredSenseImages[targetKey] = cleanUrl;
    await _savePreferredSenseImages();
    for (final oldSenseId in clearedSenseIds) {
      SyncService().pushPreferredSenseImage(wordId, oldSenseId, null);
    }
    SyncService().pushPreferredSenseImage(wordId, senseId, cleanUrl);
  }
}
