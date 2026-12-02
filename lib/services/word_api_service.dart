import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../models/word.dart';
import 'database_service.dart';
import 'edge_tts_service.dart';
import 'encryption_service.dart';
import 'media_cache_service.dart';
import 'progress_service.dart';
import 'settings_service.dart';

Map<String, dynamic> _decodeJsonMap(String content) {
  return json.decode(content) as Map<String, dynamic>;
}

class WordApiService {
  static final Map<String, Map<String, dynamic>> _webMemoryCache = {};
  static final http.Client _client = http.Client();

  static const String _githubApiBaseUrl =
      'https://raw.githubusercontent.com/derfang/french-core-playground/api/words';

  static void clearMemoryCache() {
    _webMemoryCache.clear();
  }

  static Future<File> _getLocalFile(String filename) async {
    final dir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory('${dir.path}/french_core_cache');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return File('${cacheDir.path}/$filename');
  }

  static bool _isValidWordData(Map<String, dynamic>? data) {
    if (data == null || data.isEmpty) return false;
    final senses = data['Senses'];
    return senses is List && senses.isNotEmpty;
  }

  /// Loads word JSON in tiered order:
  /// 1. Local disk cache (`french_core_cache/{id}.json`)
  /// 2. Bundled local asset (`assets/words/{id}.json`)
  /// 3. Remote GitHub `api` branch (`{id}.enc`) for scaled-up words beyond the bundle
  static Future<Map<String, dynamic>> fetchWordData(
    String wordId, {
    String? wordText,
    bool isPrefetch = false,
  }) async {
    Map<String, dynamic>? data;
    File? localFile;

    if (kIsWeb) {
      if (_webMemoryCache.containsKey(wordId) &&
          _isValidWordData(_webMemoryCache[wordId])) {
        data = _webMemoryCache[wordId]!;
      }
    } else {
      localFile = await _getLocalFile('$wordId.json');
      if (await localFile.exists()) {
        try {
          if (await localFile.length() > 2) {
            final contents = await localFile.readAsString();
            final decoded = await compute(_decodeJsonMap, contents);
            if (_isValidWordData(decoded)) {
              data = decoded;
            } else {
              await localFile.delete();
            }
          } else {
            await localFile.delete();
          }
        } catch (_) {
          try {
            await localFile.delete();
          } catch (_) {}
        }
      }
    }

    if (data == null) {
      data = await _loadFromBundledAsset(wordId);
      if (!_isValidWordData(data)) {
        data = await _fetchFromGithubApi(wordId);
      }
      if (_isValidWordData(data)) {
        if (!kIsWeb && localFile != null) {
          await localFile.writeAsString(json.encode(data));
        }
        if (kIsWeb) {
          _webMemoryCache[wordId] = data!;
        }
      }
    }

    if (!isPrefetch) {
      _triggerBackgroundPrefetch();
    }
    return data ?? {};
  }

  static Future<Map<String, dynamic>?> _loadFromBundledAsset(
    String wordId,
  ) async {
    try {
      final raw = await rootBundle.loadString('assets/words/$wordId.json');
      return await compute(_decodeJsonMap, raw);
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _fetchFromGithubApi(
    String wordId,
  ) async {
    try {
      final url = Uri.parse('$_githubApiBaseUrl/$wordId.enc');
      final response =
          await _client.get(url).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        final decryptedJson = EncryptionService.decryptFile(response.bodyBytes);
        final decoded = json.decode(decryptedJson);
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<void> _triggerBackgroundPrefetch() async {
    try {
      final progress = ProgressService();
      final candidateIds = <int>{
        ...progress.queuedWordsToLearn,
        ...progress.learningWords.map((p) => p.wordId),
      };

      int prefetchedCount = 0;
      for (final id in candidateIds) {
        if (prefetchedCount >= 2) break;
        bool isCached = false;
        if (kIsWeb) {
          isCached = _webMemoryCache.containsKey(id.toString());
        } else {
          final file = await _getLocalFile('$id.json');
          isCached = await file.exists();
        }
        if (!isCached) {
          final word = DatabaseService.getWordById(id);
          fetchWordData(
            id.toString(),
            wordText: word?.text,
            isPrefetch: true,
          ).catchError((_) => <String, dynamic>{});
          prefetchedCount++;
        }
      }
    } catch (_) {}
  }

  static Future<void> prefetchWord(
    int wordId, {
    bool includeMedia = true,
    bool includeAudio = true,
  }) async {
    try {
      final word = DatabaseService.getWordById(wordId);
      final wordText = word?.text;
      final jsonMap = await fetchWordData(
        wordId.toString(),
        wordText: wordText,
        isPrefetch: true,
      );

      if (includeMedia && jsonMap.isNotEmpty) {
        try {
          final wordData = WordData.fromJson(wordId, jsonMap);
          MediaCacheService.cacheWordMedia(wordId, wordData).catchError((_) {});
        } catch (_) {}
      }

      if (includeAudio && wordText != null && wordText.isNotEmpty) {
        getAudioPath(
          wordId.toString(),
          wordText: wordText,
          isQuebec: SettingsService().preferQuebecAccent,
          useGoogleTts: false,
        ).catchError((_) => '');
      }
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> testCloudApi() async {
    final stopwatch = Stopwatch()..start();
    try {
      final url = Uri.parse(
        '$_githubApiBaseUrl/1.enc?t=${DateTime.now().millisecondsSinceEpoch}',
      );
      final response =
          await _client.get(url).timeout(const Duration(seconds: 5));
      stopwatch.stop();
      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        final decryptedJson = EncryptionService.decryptFile(response.bodyBytes);
        final decoded = json.decode(decryptedJson);
        if (decoded is Map<String, dynamic>) {
          return {
            'success': true,
            'source': 'GitHub Cloud API',
            'latencyMs': stopwatch.elapsedMilliseconds,
            'bytes': response.bodyBytes.length,
            'word': decoded['Word']?.toString() ?? 'de',
            'senses': (decoded['Senses'] as List?)?.length ?? 0,
          };
        }
      }
      // Fallback check: verify bundled offline core dataset is intact
      final bundled = await _loadFromBundledAsset('1');
      if (bundled != null && bundled.isNotEmpty) {
        return {
          'success': true,
          'source': 'Bundled Offline Core (1,000 words)',
          'latencyMs': stopwatch.elapsedMilliseconds,
          'bytes': 0,
          'word': bundled['Word']?.toString() ?? 'de',
          'senses': (bundled['Senses'] as List?)?.length ?? 0,
          'note': 'Remote api branch returned HTTP ${response.statusCode}; local bundle active.',
        };
      }
      return {
        'success': false,
        'error': 'HTTP ${response.statusCode}: ${response.reasonPhrase}',
        'latencyMs': stopwatch.elapsedMilliseconds,
      };
    } catch (e) {
      stopwatch.stop();
      final bundled = await _loadFromBundledAsset('1');
      if (bundled != null && bundled.isNotEmpty) {
        return {
          'success': true,
          'source': 'Bundled Offline Core (1,000 words)',
          'latencyMs': stopwatch.elapsedMilliseconds,
          'bytes': 0,
          'word': bundled['Word']?.toString() ?? 'de',
          'senses': (bundled['Senses'] as List?)?.length ?? 0,
          'note': 'Remote check failed ($e); local bundle active.',
        };
      }
      return {
        'success': false,
        'error': e.toString(),
        'latencyMs': stopwatch.elapsedMilliseconds,
      };
    }
  }

  static Future<int> clearLocalCache() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final cacheDir = Directory('${dir.path}/french_core_cache');
      if (await cacheDir.exists()) {
        final files = cacheDir.listSync();
        final count = files.length;
        await cacheDir.delete(recursive: true);
        _webMemoryCache.clear();
        return count;
      }
    } catch (_) {}
    return 0;
  }

  /// Resolves dictionary word pronunciation via Edge Neural French TTS
  /// (`fr-FR` or `fr-CA`) with Google TTS (`tl=fr`) fallback.
  static Future<String> getAudioPath(
    String wordId, {
    String? wordText,
    bool isQuebec = false,
    bool useGoogleTts = false,
  }) async {
    final text = wordText ?? 'mot';
    final lang = isQuebec ? 'fr-ca' : 'fr-fr';

    if (useGoogleTts) {
      return _fetchGoogleSentenceAudio(text, isQuebec: isQuebec);
    }

    final voice = isQuebec ? 'fr-CA-SylvieNeural' : 'fr-FR-DeniseNeural';
    final file = await _getLocalFile('${wordId}_dict_$lang.mp3');
    if (!kIsWeb && await file.exists()) {
      if (await file.length() > 0) {
        return file.path;
      } else {
        try {
          await file.delete();
        } catch (_) {}
      }
    }

    try {
      final audioBytes = await EdgeTtsService.synthesize(
        text,
        isQuebec: isQuebec,
        voice: voice,
        timeout: const Duration(seconds: 4),
      );
      if (audioBytes.isNotEmpty) {
        if (kIsWeb) {
          return 'data:audio/mp3;base64,${base64Encode(audioBytes)}';
        }
        await file.writeAsBytes(audioBytes);
        return file.path;
      }
    } catch (e) {
      debugPrint('Edge Neural French TTS failed for "$text" ($e), falling back to Google TTS...');
    }

    try {
      final googleAudio =
          await _fetchGoogleSentenceAudio(text, isQuebec: isQuebec);
      if (!kIsWeb && googleAudio.startsWith('data:audio/mp3;base64,')) {
        final b64 = googleAudio.substring('data:audio/mp3;base64,'.length);
        final bytes = base64Decode(b64);
        if (bytes.isNotEmpty) {
          await file.writeAsBytes(bytes);
          return file.path;
        }
      }
      return googleAudio;
    } catch (_) {
      return '';
    }
  }

  /// Resolves a Tatoeba native speaker MP3 URL into a cached local path.
  static Future<String?> getNativeSentenceAudioPath(
    int wordId,
    String audioUrl,
  ) async {
    final file = await MediaCacheService.ensureMediaCached(wordId, audioUrl);
    return file?.path;
  }

  static List<String> _splitTextForTts(
    String text, {
    int maxChunkLength = 200,
  }) {
    final List<String> chunks = [];
    final sentences = text.split(RegExp(r'(?<=[.;:?!,])\s+'));

    String current = '';
    for (final s in sentences) {
      final candidate = current.isEmpty ? s : '$current $s';
      if (candidate.length <= maxChunkLength) {
        current = candidate;
      } else {
        if (current.isNotEmpty) chunks.add(current);
        if (s.length > maxChunkLength) {
          final words = s.split(' ');
          current = '';
          for (final w in words) {
            final wordCandidate = current.isEmpty ? w : '$current $w';
            if (wordCandidate.length <= maxChunkLength) {
              current = wordCandidate;
            } else {
              if (current.isNotEmpty) chunks.add(current);
              current = w;
            }
          }
        } else {
          current = s;
        }
      }
    }
    if (current.isNotEmpty) chunks.add(current);
    return chunks;
  }

  static Future<String> _fetchGoogleSentenceAudio(
    String text, {
    bool isQuebec = false,
  }) async {
    final tl = isQuebec ? 'fr-CA' : 'fr';
    final baseUrl =
        'https://translate.google.com/translate_tts?ie=UTF-8&tl=$tl&client=tw-ob&q=';
    final chunks = (text.length <= 200)
        ? [text]
        : _splitTextForTts(text, maxChunkLength: 200);

    final headers = {
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36',
    };

    final responses = await Future.wait(
      chunks.map((chunk) {
        final url = '$baseUrl${Uri.encodeComponent(chunk)}';
        return http
            .get(Uri.parse(url), headers: headers)
            .timeout(const Duration(seconds: 5));
      }),
    );

    final List<int> combinedBytes = [];
    for (final response in responses) {
      if (response.statusCode == 200) {
        combinedBytes.addAll(response.bodyBytes);
      } else {
        throw Exception(
          'Failed to load Google TTS audio (${response.statusCode})',
        );
      }
    }

    if (combinedBytes.isNotEmpty) {
      return 'data:audio/mp3;base64,${base64Encode(combinedBytes)}';
    }
    throw Exception('Failed to load Google TTS audio');
  }

  static Future<String> getSentenceAudioPath(
    String text, {
    bool isQuebec = false,
  }) async {
    final settings = SettingsService();
    final enableEdge = settings.enableEdgeTts;
    final enableGoogle = settings.enableGoogleTts;

    if (enableEdge) {
      try {
        final audioBytes = await EdgeTtsService.synthesize(
          text,
          isQuebec: isQuebec,
          timeout: const Duration(seconds: 4),
        );
        if (audioBytes.isNotEmpty) {
          return 'data:audio/mp3;base64,${base64Encode(audioBytes)}';
        }
      } catch (e) {
        debugPrint('Edge TTS sentence failed ($e), falling back to Google TTS...');
        if (!enableGoogle) rethrow;
      }
    }

    return await _fetchGoogleSentenceAudio(text, isQuebec: isQuebec);
  }
}
