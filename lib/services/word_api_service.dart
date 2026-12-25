import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
  static final Set<String> _refreshingWordIds = {};
  static final http.Client _client = http.Client();
  static Uint8List? _remoteVersionsBytes;
  static int _writesSinceTrim = 0;

  static const String _githubApiRootUrl =
      'https://raw.githubusercontent.com/derfang/french-core-playground/api';
  static const String _githubApiBaseUrl = '$_githubApiRootUrl/words';
  static const int maxCachedWordFiles = 2500;
  static const Duration _manifestCheckInterval = Duration(hours: 6);
  static const String _prefManifestCheckedAt = 'api_manifest_checked_at';
  static const String _prefBundleHash = 'api_bundle_hash';

  static void clearMemoryCache() {
    _webMemoryCache.clear();
  }

  @visibleForTesting
  static void setRemoteVersionsForTesting(Uint8List? bytes) {
    _remoteVersionsBytes = bytes;
  }

  /// Reads the 16-bit content revision for [wordId] from an `FCV1` binary payload.
  /// Returns null if missing, corrupt, out of range, or slot equals 0.
  static int? parseRemoteRevisionFromBytes(Uint8List? bytes, int wordId) {
    if (bytes == null || bytes.length < 8 || wordId < 1) return null;
    // 'FCV1'
    if (bytes[0] != 70 || bytes[1] != 67 || bytes[2] != 86 || bytes[3] != 49) {
      return null;
    }
    final data = ByteData.sublistView(bytes);
    final maxId = data.getUint32(4, Endian.little);
    if (wordId > maxId) return null;
    final offset = 8 + (wordId - 1) * 2;
    if (offset + 2 > bytes.length) return null;
    final rev = data.getUint16(offset, Endian.little);
    return rev == 0 ? null : rev;
  }

  static int? getRemoteRevision(int wordId) {
    return parseRemoteRevisionFromBytes(_remoteVersionsBytes, wordId);
  }

  static Future<void> loadCachedVersions() async {
    if (kIsWeb) return;
    try {
      final file = await _getLocalFile('versions.bin');
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        if (bytes.length >= 8 &&
            bytes[0] == 70 &&
            bytes[1] == 67 &&
            bytes[2] == 86 &&
            bytes[3] == 49) {
          _remoteVersionsBytes = bytes;
        }
      }
    } catch (_) {}
  }

  /// Checks `api/manifest.json` (~150 B) at most once per 6 hours and downloads
  /// `api/versions.bin` (~42 KB) only when `bundleHash` changes.
  static Future<bool> syncCloudManifest({bool force = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastMs = prefs.getInt(_prefManifestCheckedAt) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!force &&
          _remoteVersionsBytes != null &&
          nowMs - lastMs < _manifestCheckInterval.inMilliseconds) {
        return false;
      }

      final manifestUrl = Uri.parse('$_githubApiRootUrl/manifest.json');
      final mResp =
          await _client.get(manifestUrl).timeout(const Duration(seconds: 4));
      await prefs.setInt(_prefManifestCheckedAt, nowMs);
      if (mResp.statusCode != 200 || mResp.body.isEmpty) {
        return false;
      }

      final manifest = json.decode(mResp.body);
      if (manifest is! Map) return false;
      final remoteHash = manifest['bundleHash']?.toString() ?? '';
      final localHash = prefs.getString(_prefBundleHash) ?? '';
      if (remoteHash.isNotEmpty &&
          remoteHash == localHash &&
          _remoteVersionsBytes != null) {
        return false;
      }

      final verUrl = Uri.parse('$_githubApiRootUrl/versions.bin');
      final vResp =
          await _client.get(verUrl).timeout(const Duration(seconds: 8));
      if (vResp.statusCode != 200 || vResp.bodyBytes.length < 8) {
        return false;
      }
      final vBytes = vResp.bodyBytes;
      if (vBytes[0] != 70 ||
          vBytes[1] != 67 ||
          vBytes[2] != 86 ||
          vBytes[3] != 49) {
        return false;
      }
      _remoteVersionsBytes = vBytes;
      if (!kIsWeb) {
        final vFile = await _getLocalFile('versions.bin');
        await vFile.writeAsBytes(vBytes, flush: true);
      }
      if (remoteHash.isNotEmpty) {
        await prefs.setString(_prefBundleHash, remoteHash);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Trims numeric cached `{id}.json` files in [cacheDir] down to [maxFiles]
  /// by oldest modified timestamp, never evicting [protectedWordIds].
  @visibleForTesting
  static Future<int> trimWordCacheInDirectory(
    Directory cacheDir, {
    required Set<int> protectedWordIds,
    int maxFiles = maxCachedWordFiles,
  }) async {
    if (!await cacheDir.exists()) return 0;
    final numericEntries = <MapEntry<int, File>>[];
    await for (final entity in cacheDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : '';
      if (!name.endsWith('.json')) continue;
      final stem = name.substring(0, name.length - 5);
      final id = int.tryParse(stem);
      if (id == null) continue;
      numericEntries.add(MapEntry(id, entity));
    }
    if (numericEntries.length <= maxFiles) return 0;

    final candidates = <MapEntry<DateTime, File>>[];
    for (final entry in numericEntries) {
      if (protectedWordIds.contains(entry.key)) continue;
      try {
        final stat = await entry.value.stat();
        candidates.add(MapEntry(stat.modified, entry.value));
      } catch (_) {}
    }
    candidates.sort((a, b) => a.key.compareTo(b.key));

    var remaining = numericEntries.length;
    var deleted = 0;
    for (final cand in candidates) {
      if (remaining <= maxFiles) break;
      try {
        await cand.value.delete();
        remaining--;
        deleted++;
      } catch (_) {}
    }
    return deleted;
  }

  static Future<void> _trimWordCacheLru() async {
    if (kIsWeb) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final cacheDir = Directory('${dir.path}/french_core_cache');
      final progress = ProgressService();
      final protectedIds = <int>{
        ...progress.learningWords.map((p) => p.wordId),
        ...progress.queuedWordsToLearn,
      };
      await trimWordCacheInDirectory(
        cacheDir,
        protectedWordIds: protectedIds,
      );
    } catch (_) {}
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

  static void _refreshWordInBackground(
    String wordId,
    File? localFile,
    void Function(Map<String, dynamic>)? onBackgroundUpdate,
  ) {
    if (_refreshingWordIds.contains(wordId) ||
        !EncryptionService.isInitialized) {
      return;
    }
    _refreshingWordIds.add(wordId);
    _fetchFromGithubApi(wordId).then((fresh) async {
      if (_isValidWordData(fresh)) {
        if (!kIsWeb && localFile != null) {
          await localFile.writeAsString(json.encode(fresh));
        }
        if (kIsWeb) {
          _webMemoryCache[wordId] = fresh!;
        }
        onBackgroundUpdate?.call(fresh!);
      }
    }).catchError((_) {}).whenComplete(() {
      _refreshingWordIds.remove(wordId);
    });
  }

  /// Loads word JSON in cloud-first tiered order:
  /// 1. Local disk cache (`french_core_cache/{id}.json`) — returns in 0 ms,
  ///    and silently refreshes in background if `versions.bin` reports a newer `Rev`.
  /// 2. Remote GitHub `api` branch (`words/{id}.enc`, ~5–10 KB encrypted JSON).
  static Future<Map<String, dynamic>> fetchWordData(
    String wordId, {
    String? wordText,
    bool isPrefetch = false,
    void Function(Map<String, dynamic>)? onBackgroundUpdate,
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
              localFile
                  .setLastModified(DateTime.now())
                  .catchError((_) => localFile!);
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

    if (data != null) {
      final intId = int.tryParse(wordId);
      final remoteRev = intId != null ? getRemoteRevision(intId) : null;
      final cachedRev = (data['Rev'] as num?)?.toInt();
      if (remoteRev != null &&
          cachedRev != remoteRev &&
          EncryptionService.isInitialized) {
        _refreshWordInBackground(wordId, localFile, onBackgroundUpdate);
      }
    } else if (EncryptionService.isInitialized) {
      data = await _fetchFromGithubApi(wordId);
      if (_isValidWordData(data)) {
        if (!kIsWeb && localFile != null) {
          await localFile.writeAsString(json.encode(data));
          _writesSinceTrim++;
          if (_writesSinceTrim >= 50) {
            _writesSinceTrim = 0;
            _trimWordCacheLru();
          }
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

  static Future<Map<String, dynamic>?> _fetchFromGithubApi(
    String wordId,
  ) async {
    try {
      final url = Uri.parse('$_githubApiBaseUrl/$wordId.enc');
      final response =
          await _client.get(url).timeout(const Duration(seconds: 6));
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
    if (!EncryptionService.isInitialized) {
      stopwatch.stop();
      return {
        'success': false,
        'error': 'Signed out — sign in to unlock encrypted cloud words.',
        'latencyMs': stopwatch.elapsedMilliseconds,
      };
    }
    try {
      await syncCloudManifest(force: true);
      final url = Uri.parse(
        '$_githubApiBaseUrl/1.enc?t=${DateTime.now().millisecondsSinceEpoch}',
      );
      final response =
          await _client.get(url).timeout(const Duration(seconds: 6));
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
            'word': decoded['Word']?.toString() ?? 'être',
            'senses': (decoded['Senses'] as List?)?.length ?? 0,
            'rev': decoded['Rev'],
          };
        }
      }
      return {
        'success': false,
        'error': 'HTTP ${response.statusCode}: ${response.reasonPhrase}',
        'latencyMs': stopwatch.elapsedMilliseconds,
      };
    } catch (e) {
      stopwatch.stop();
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
