import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'progress_service.dart';

class SyncService {
  static final SyncService _instance = SyncService._internal();
  factory SyncService() => _instance;
  SyncService._internal() {
    if (Firebase.apps.isNotEmpty) {
      FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user != null) {
          _syncDown(user.uid);
        }
      });
    }
  }

  FirebaseFirestore? get _firestoreOrNull =>
      Firebase.apps.isNotEmpty ? FirebaseFirestore.instance : null;

  final ValueNotifier<bool> isSyncing = ValueNotifier(false);
  final ValueNotifier<DateTime?> lastSynced = ValueNotifier(null);
  final ValueNotifier<String?> lastError = ValueNotifier(null);
  final ValueNotifier<String> syncStatus = ValueNotifier('Idle');
  final List<String> logs = [];

  void addLog(String message) {
    final time = DateTime.now().toIso8601String().substring(11, 19);
    logs.add('[$time] $message');
    if (logs.length > 60) logs.removeAt(0);
    debugPrint('SyncService: $message');
  }

  Future<bool> waitForSyncToComplete(Duration timeout) async {
    if (!isSyncing.value) return true;
    final stopwatch = Stopwatch()..start();
    while (isSyncing.value && stopwatch.elapsed < timeout) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return !isSyncing.value;
  }

  DocumentReference? get _syncDocOrNull {
    final fs = _firestoreOrNull;
    if (fs == null) return null;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;
    return fs.collection('users').doc(user.uid).collection('data').doc('syncData');
  }

  Future<void> forceSyncDown() async {
    if (Firebase.apps.isEmpty) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      lastError.value = 'Not logged in';
      addLog('Sync aborted: User not logged in');
      return;
    }
    await _syncDown(user.uid);
  }

  Future<void> forceSyncUp() async {
    if (Firebase.apps.isEmpty) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      lastError.value = 'Not logged in';
      addLog('Upload aborted: User not logged in');
      return;
    }
    isSyncing.value = true;
    syncStatus.value = 'Uploading to Cloud...';
    try {
      await _syncUp(user.uid);
      addLog('Upload completed successfully!');
      lastError.value = null;
    } catch (e) {
      lastError.value = e.toString();
      addLog('Upload failed: $e');
      syncStatus.value = 'Error';
    } finally {
      isSyncing.value = false;
      if (lastError.value == null) {
        syncStatus.value = 'Idle';
      }
    }
  }

  Future<void> flushPendingSync() async {
    if (Firebase.apps.isEmpty) return;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      lastError.value = 'Not logged in';
      addLog('Flush aborted: User not logged in');
      return;
    }
    if (ProgressService().pendingSyncWordIds.isEmpty) {
      addLog('No pending changes to flush.');
      return;
    }
    await forceSyncUp();
  }

  bool get isFullySynced =>
      lastSynced.value != null &&
      lastError.value == null &&
      ProgressService().pendingSyncWordIds.isEmpty;

  Future<void> _syncDown(String uid) async {
    final syncDoc = _syncDocOrNull;
    if (syncDoc == null || isSyncing.value) return;

    isSyncing.value = true;
    syncStatus.value = 'Connecting to Cloud...';
    addLog('Connecting to cloud server (users/$uid/data/syncData)...');
    try {
      final doc = await syncDoc
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 15));

      if (doc.metadata.isFromCache) {
        throw Exception(
          'Cloud unreachable: Read from local cache instead of cloud server.',
        );
      }

      if (doc.exists && doc.data() != null) {
        final data = doc.data() as Map<String, dynamic>;
        final mergeResult = ProgressService().mergeFromCloud(
          cloudProgressMap: data['progressMap'] is Map
              ? Map<String, dynamic>.from(data['progressMap'] as Map)
              : null,
          cloudKnownWords: data['knownWords'] is List
              ? data['knownWords'] as List<dynamic>
              : null,
          cloudQueuedWords: data['queuedWords'] is List
              ? data['queuedWords'] as List<dynamic>
              : null,
          cloudQueuedWordsLastUpdated: data['queuedWordsLastUpdated'] is String
              ? data['queuedWordsLastUpdated'] as String
              : null,
          cloudPreferredImages: data['preferredImages'] is Map
              ? Map<String, dynamic>.from(data['preferredImages'] as Map)
              : null,
          cloudPreferredSenseImages: data['preferredSenseImages'] is Map
              ? Map<String, dynamic>.from(data['preferredSenseImages'] as Map)
              : null,
        );
        addLog(
          'Merged cloud data: ${mergeResult.localUpdatedFromCloud} updated from cloud, '
          '${mergeResult.localKeptNewer} local kept ahead.',
        );
        if (mergeResult.hasLocalChangesToUpload) {
          await _syncUp(uid);
        } else {
          lastSynced.value = DateTime.now();
          lastError.value = null;
        }
      } else {
        await _syncUp(uid);
      }

      await ProgressService().saveAllLocal();
      addLog('Sync completed successfully.');
    } catch (e) {
      final formattedError = e.toString().replaceFirst('Exception: ', '');
      lastError.value = formattedError;
      addLog('Sync down failed: $formattedError');
      syncStatus.value = 'Error';
    } finally {
      isSyncing.value = false;
      if (lastError.value == null) {
        syncStatus.value = 'Idle';
      }
    }
  }

  Future<void> _syncUp(String uid) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;

    syncStatus.value = 'Uploading to Cloud...';
    try {
      final pService = ProgressService();
      final Map<String, dynamic> progressMapData = {
        for (final p in pService.allProgress) p.wordId.toString(): p.toJson(),
      };
      final Map<String, dynamic> imageData = {
        for (final e in pService.preferredImages.entries)
          e.key.toString(): e.value,
      };

      await syncDoc.set({
        'progressMap': progressMapData,
        'knownWords': pService.knownWordIds.toList(),
        'queuedWords': pService.queuedWordsToLearn.toList(),
        'queuedWordsLastUpdated':
            pService.queuedWordsLastUpdated?.toIso8601String() ??
                DateTime.now().toIso8601String(),
        'preferredImages': imageData,
        'preferredSenseImages':
            Map<String, String>.from(pService.preferredSenseImages),
        'lastUpdated': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await fs.waitForPendingWrites().timeout(const Duration(seconds: 15));
      pService.clearAllPendingSync();
      await pService.savePendingSync();
      lastSynced.value = DateTime.now();
      lastError.value = null;
    } catch (e) {
      lastError.value = e.toString().replaceFirst('Exception: ', '');
      syncStatus.value = 'Error';
      rethrow;
    }
  }

  Future<void> pushProgress(int wordId, Map<String, dynamic>? data) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;
    try {
      if (data == null) {
        await syncDoc.set({
          'progressMap': {wordId.toString(): FieldValue.delete()},
        }, SetOptions(merge: true));
      } else {
        await syncDoc.set({
          'progressMap': {wordId.toString(): data},
        }, SetOptions(merge: true));
      }
      await fs.waitForPendingWrites().timeout(const Duration(seconds: 4));
      ProgressService().clearPendingSync([wordId]);
      await ProgressService().savePendingSync();
    } catch (e) {
      addLog('Word $wordId push buffered locally: $e');
    }
  }

  Future<void> pushKnownWord(int wordId, bool isKnown) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;
    try {
      await syncDoc.set({
        'knownWords': isKnown
            ? FieldValue.arrayUnion([wordId])
            : FieldValue.arrayRemove([wordId]),
      }, SetOptions(merge: true));
      await fs.waitForPendingWrites().timeout(const Duration(seconds: 4));
      ProgressService().clearPendingSync([wordId]);
      await ProgressService().savePendingSync();
    } catch (e) {
      addLog('Push known word $wordId buffered locally: $e');
    }
  }

  Future<void> pushQueuedWord(int wordId, bool isQueued) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;
    try {
      await syncDoc.set({
        'queuedWords': isQueued
            ? FieldValue.arrayUnion([wordId])
            : FieldValue.arrayRemove([wordId]),
        'queuedWordsLastUpdated': DateTime.now().toIso8601String(),
      }, SetOptions(merge: true));
      await fs.waitForPendingWrites().timeout(const Duration(seconds: 4));
      ProgressService().clearPendingSync([wordId]);
      await ProgressService().savePendingSync();
    } catch (e) {
      addLog('Push queued word $wordId buffered locally: $e');
    }
  }

  Future<void> pushPreferredImage(int wordId, String imageUrl) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;
    try {
      await syncDoc.set({
        'preferredImages': {wordId.toString(): imageUrl},
      }, SetOptions(merge: true));
      await fs.waitForPendingWrites().timeout(const Duration(seconds: 4));
    } catch (e) {
      addLog('Push preferred image for $wordId buffered locally: $e');
    }
  }

  Future<void> pushPreferredSenseImage(
    int wordId,
    String senseId,
    String? imageUrl,
  ) async {
    final fs = _firestoreOrNull;
    final syncDoc = _syncDocOrNull;
    if (fs == null || syncDoc == null) return;
    try {
      await syncDoc.set({
        'preferredSenseImages': {
          '$wordId:$senseId':
              (imageUrl == null || imageUrl.trim().isEmpty)
                  ? FieldValue.delete()
                  : imageUrl.trim(),
        },
      }, SetOptions(merge: true));
      await fs.waitForPendingWrites().timeout(const Duration(seconds: 4));
    } catch (e) {
      addLog('Push preferred sense image for $wordId:$senseId buffered locally: $e');
    }
  }
}
