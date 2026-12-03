import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../models/word.dart';
import 'encryption_service.dart';

class MediaCacheService {
  static String? _appDocsPath;
  static const String _cacheFolder = 'french_core_cache';

  static Future<String> getAppDocsPath() async {
    if (_appDocsPath != null) return _appDocsPath!;
    final dir = await getApplicationDocumentsDirectory();
    _appDocsPath = dir.path;
    return _appDocsPath!;
  }

  @visibleForTesting
  static void resetAppDocsPathForTesting() {
    _appDocsPath = null;
  }

  static File? getLocalFileSync(int wordId, String originalUrl) {
    if (_appDocsPath == null) return null;
    try {
      final fileName = _getFileNameFromUrl(originalUrl);
      final file = File('$_appDocsPath/$_cacheFolder/$wordId/$fileName');
      if (file.existsSync()) {
        if (file.lengthSync() > 0) {
          return file;
        } else {
          try {
            file.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<Directory> _getWordCacheDir(int wordId) async {
    final docsPath = await getAppDocsPath();
    final cacheDir = Directory('$docsPath/$_cacheFolder/$wordId');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  static String _getFileNameFromUrl(String url) {
    int stableHash = 0;
    for (int i = 0; i < url.length; i++) {
      stableHash = 31 * stableHash + url.codeUnitAt(i);
      stableHash = stableHash & 0xFFFFFFFF;
    }

    final uri = Uri.parse(url);
    final fileName =
        uri.pathSegments.isNotEmpty ? uri.pathSegments.last : 'unknown';

    String safeName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    if (safeName.length > 50) {
      safeName = safeName.substring(safeName.length - 50);
    }
    return '${stableHash}_$safeName';
  }

  static Future<File?> getLocalFile(int wordId, String originalUrl) async {
    try {
      final cacheDir = await _getWordCacheDir(wordId);
      final fileName = _getFileNameFromUrl(originalUrl);
      final file = File('${cacheDir.path}/$fileName');
      if (await file.exists()) {
        if (await file.length() > 0) {
          return file;
        } else {
          try {
            await file.delete();
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Error getting local file for $originalUrl: $e');
    }
    return null;
  }

  static Future<File?> cacheSingleMedia(int wordId, String url) async {
    try {
      final cacheDir = await _getWordCacheDir(wordId);
      final fileName = _getFileNameFromUrl(url);
      final file = File('${cacheDir.path}/$fileName');
      if (await file.exists() && await file.length() > 0) {
        return file;
      }
      final response = await http
          .get(
            Uri.parse(url),
            headers: {
              'User-Agent':
                  'FrenchCorePlayground/1.0 (https://github.com/derfang/french-core-playground)',
            },
          )
          .timeout(const Duration(seconds: 6));
      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        await file.writeAsBytes(response.bodyBytes);
        return file;
      }
    } catch (e) {
      debugPrint('Failed to cache single media $url: $e');
    }
    return null;
  }

  /// Converts a remote image URL to its encrypted Hugging Face mirror URL,
  /// matching `worddown`'s sharded path layout and `scripts/mirror_media_hf.py`.
  static String? toHuggingFaceUrl(String originalUrl) {
    try {
      final parsed = Uri.parse(originalUrl);
      if (parsed.pathSegments.isEmpty) return null;
      final seg = parsed.pathSegments.last.trim();
      if (seg.isEmpty || !seg.contains('.')) return null;
      var safeName = seg.startsWith('x00') ? 'img_$seg' : seg;
      safeName = safeName
          .replaceAll('/', '_')
          .replaceAll('\\', '_')
          .replaceAll(':', '_');
      final padded = safeName.padRight(4, '_');
      final p1 = padded.substring(0, 2).toLowerCase();
      final p2 = padded.substring(2, 4).toLowerCase();
      return 'https://huggingface.co/datasets/derfang/french-core-media'
          '/resolve/main/images/$p1/$p2/${Uri.encodeComponent('$safeName.enc')}';
    } catch (_) {
      return null;
    }
  }

  static Future<File?> fetchAndDecryptFromHuggingFace(
    int wordId,
    String originalUrl,
  ) async {
    if (!EncryptionService.isInitialized) return null;
    final hfUrl = toHuggingFaceUrl(originalUrl);
    if (hfUrl == null) return null;
    try {
      final response = await http
          .get(Uri.parse(hfUrl))
          .timeout(const Duration(milliseconds: 3500));
      if (response.statusCode != 200) return null;

      final plainBytes = EncryptionService.decryptBytes(response.bodyBytes);
      if (plainBytes == null || plainBytes.isEmpty) return null;

      final cacheDir = await _getWordCacheDir(wordId);
      final fileName = _getFileNameFromUrl(originalUrl);
      final file = File('${cacheDir.path}/$fileName');
      await file.writeAsBytes(plainBytes);
      return file;
    } catch (_) {
      return null;
    }
  }

  static Future<File?> ensureMediaCached(int wordId, String originalUrl) async {
    final local = await getLocalFile(wordId, originalUrl);
    if (local != null && await local.exists() && await local.length() > 0) {
      return local;
    }

    // Prefer our encrypted Hugging Face CDN mirror first when unlocked
    if (EncryptionService.isInitialized) {
      final mirrored = await fetchAndDecryptFromHuggingFace(wordId, originalUrl);
      if (mirrored != null &&
          await mirrored.exists() &&
          await mirrored.length() > 0) {
        return mirrored;
      }
    }

    final downloaded = await cacheSingleMedia(wordId, originalUrl);
    if (downloaded != null &&
        await downloaded.exists() &&
        await downloaded.length() > 0) {
      return downloaded;
    }

    return null;
  }

  static Future<void> cacheWordMedia(int wordId, WordData data) async {
    try {
      final Set<String> urlsToCache = {};

      if (data.imageUrl != null && data.imageUrl!.isNotEmpty) {
        urlsToCache.add(data.imageUrl!);
      }
      for (final sense in data.senses) {
        if (sense.imageUrl != null && sense.imageUrl!.isNotEmpty) {
          urlsToCache.add(sense.imageUrl!);
        }
      }
      for (final quote in data.quotes) {
        if (quote.imageUrl != null && quote.imageUrl!.isNotEmpty) {
          urlsToCache.add(quote.imageUrl!);
        }
      }
      for (final video in data.videos) {
        urlsToCache.add(
          'https://img.youtube.com/vi/${video.youtubeId}/hqdefault.jpg',
        );
      }

      for (final url in urlsToCache) {
        await ensureMediaCached(wordId, url);
      }
    } catch (e) {
      debugPrint('Error in cacheWordMedia for word $wordId: $e');
    }
  }

  static Future<void> clearWordCache(int wordId) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final mediaDir = Directory('${dir.path}/$_cacheFolder/$wordId');
      if (await mediaDir.exists()) {
        await mediaDir.delete(recursive: true);
      }
      final jsonFile = File('${dir.path}/$_cacheFolder/$wordId.json');
      if (await jsonFile.exists()) {
        await jsonFile.delete();
      }
    } catch (e) {
      debugPrint('Error clearing cache for word $wordId: $e');
    }
  }
}
