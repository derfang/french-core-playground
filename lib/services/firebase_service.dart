import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'encryption_service.dart';

class AppFirebaseService {
  static Future<User?> signInAnonymously() async {
    if (Firebase.apps.isEmpty) return null;
    final auth = FirebaseAuth.instance;
    if (auth.currentUser != null) return auth.currentUser;
    try {
      final cred = await auth.signInAnonymously();
      return cred.user;
    } catch (e) {
      debugPrint('Failed to sign in anonymously: $e');
      return null;
    }
  }

  /// Fetches AES-256 key/IV from Firestore `config/secrets` for approved users
  /// and caches them locally for offline decryption of remote `.enc` word payloads.
  static Future<bool> syncEncryptionKeysFromFirestore() async {
    if (Firebase.apps.isEmpty) return false;
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.isAnonymous) return false;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('config')
          .doc('secrets')
          .get()
          .timeout(const Duration(seconds: 8));
      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        final key = data['key']?.toString();
        final iv = data['iv']?.toString();
        if (key != null && key.isNotEmpty && iv != null && iv.isNotEmpty) {
          await EncryptionService.saveToLocalStorage(key, iv);
          return true;
        }
      }
    } catch (e) {
      debugPrint('Secrets sync note/error (keeping cached key if any): $e');
    }
    return false;
  }
}
