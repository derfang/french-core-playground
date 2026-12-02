import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'word_api_service.dart';

class CacheCategoryStats {
  final int count;
  final int bytes;

  const CacheCategoryStats({required this.count, required this.bytes});

  static const empty = CacheCategoryStats(count: 0, bytes: 0);

  String get formattedSize => CacheManagerService.formatBytes(bytes);
}

class AppCacheStats {
  final CacheCategoryStats wordDefinitions;
  final CacheCategoryStats pronunciations;
  final CacheCategoryStats media;

  const AppCacheStats({
    required this.wordDefinitions,
    required this.pronunciations,
    required this.media,
  });

  static const empty = AppCacheStats(
    wordDefinitions: CacheCategoryStats.empty,
    pronunciations: CacheCategoryStats.empty,
    media: CacheCategoryStats.empty,
  );

  int get totalBytes => wordDefinitions.bytes + pronunciations.bytes + media.bytes;
  int get totalCount => wordDefinitions.count + pronunciations.count + media.count;
  String get formattedTotalSize => CacheManagerService.formatBytes(totalBytes);
}

class CacheManagerService {
  static Future<Directory?> _getCacheDir() async {
    if (kIsWeb) return null;
    try {
      final appDocs = await getApplicationDocumentsDirectory();
      return Directory('${appDocs.path}/french_core_cache');
    } catch (_) {
      return null;
    }
  }

  static Future<AppCacheStats> getCacheStats() async {
    if (kIsWeb) return AppCacheStats.empty;
    try {
      final cacheDir = await _getCacheDir();
      if (cacheDir == null || !await cacheDir.exists()) {
        return AppCacheStats.empty;
      }

      int defCount = 0;
      int defBytes = 0;
      int audioCount = 0;
      int audioBytes = 0;
      int mediaCount = 0;
      int mediaBytes = 0;

      await for (final entity in cacheDir.list(followLinks: false)) {
        try {
          if (entity is File) {
            final name = entity.uri.pathSegments.isNotEmpty
                ? entity.uri.pathSegments.last
                : '';
            final stat = await entity.stat();
            if (name.endsWith('.json')) {
              defCount++;
              defBytes += stat.size;
            } else if (name.endsWith('.mp3')) {
              audioCount++;
              audioBytes += stat.size;
            }
          } else if (entity is Directory) {
            await for (final sub
                in entity.list(recursive: true, followLinks: false)) {
              if (sub is File) {
                final stat = await sub.stat();
                if (sub.path.endsWith('.mp3')) {
                  audioCount++;
                  audioBytes += stat.size;
                } else {
                  mediaCount++;
                  mediaBytes += stat.size;
                }
              }
            }
          }
        } catch (_) {}
      }

      return AppCacheStats(
        wordDefinitions: CacheCategoryStats(count: defCount, bytes: defBytes),
        pronunciations: CacheCategoryStats(count: audioCount, bytes: audioBytes),
        media: CacheCategoryStats(count: mediaCount, bytes: mediaBytes),
      );
    } catch (e) {
      debugPrint('Error computing cache stats: $e');
      return AppCacheStats.empty;
    }
  }

  static Future<CacheCategoryStats> clearWordDefinitions() async {
    if (kIsWeb) {
      WordApiService.clearMemoryCache();
      return CacheCategoryStats.empty;
    }
    int deletedCount = 0;
    int freedBytes = 0;
    try {
      WordApiService.clearMemoryCache();
      final cacheDir = await _getCacheDir();
      if (cacheDir == null || !await cacheDir.exists()) {
        return CacheCategoryStats.empty;
      }
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.json')) {
          try {
            final stat = await entity.stat();
            await entity.delete();
            deletedCount++;
            freedBytes += stat.size;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return CacheCategoryStats(count: deletedCount, bytes: freedBytes);
  }

  static Future<CacheCategoryStats> clearPronunciations() async {
    if (kIsWeb) return CacheCategoryStats.empty;
    int deletedCount = 0;
    int freedBytes = 0;
    try {
      final cacheDir = await _getCacheDir();
      if (cacheDir == null || !await cacheDir.exists()) {
        return CacheCategoryStats.empty;
      }
      await for (final entity
          in cacheDir.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.endsWith('.mp3')) {
          try {
            final stat = await entity.stat();
            await entity.delete();
            deletedCount++;
            freedBytes += stat.size;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return CacheCategoryStats(count: deletedCount, bytes: freedBytes);
  }

  static Future<CacheCategoryStats> clearMedia() async {
    if (kIsWeb) return CacheCategoryStats.empty;
    int deletedCount = 0;
    int freedBytes = 0;
    try {
      final cacheDir = await _getCacheDir();
      if (cacheDir == null || !await cacheDir.exists()) {
        return CacheCategoryStats.empty;
      }
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is Directory) {
          try {
            await for (final sub
                in entity.list(recursive: true, followLinks: false)) {
              if (sub is File && !sub.path.endsWith('.mp3')) {
                final stat = await sub.stat();
                deletedCount++;
                freedBytes += stat.size;
                await sub.delete();
              }
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    return CacheCategoryStats(count: deletedCount, bytes: freedBytes);
  }

  static Future<AppCacheStats> clearAllCache() async {
    if (kIsWeb) {
      WordApiService.clearMemoryCache();
      return AppCacheStats.empty;
    }
    final initialStats = await getCacheStats();
    try {
      WordApiService.clearMemoryCache();
      final cacheDir = await _getCacheDir();
      if (cacheDir != null && await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
        await cacheDir.create(recursive: true);
      }
    } catch (_) {}
    return initialStats;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
