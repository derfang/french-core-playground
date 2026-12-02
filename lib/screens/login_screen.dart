import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../services/firebase_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  bool _isLogin = true;
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  static String formatCleanError(String raw) {
    if (raw.contains('403') ||
        raw.contains('Forbidden') ||
        raw.contains('verifyPassword') ||
        raw.contains('signupNewUser') ||
        raw.contains('DOCTYPE') ||
        raw.contains('Json conversion failed') ||
        raw.contains('permission to get URL')) {
      return AppStrings.t(
        'Connection blocked by Google (403 Forbidden).\nPlease ensure Authentication (Email/Password) is enabled in Firebase Console and turn on your VPN or anti-sanction DNS, then try again.',
        'Connexion bloquée par Google (403 Forbidden).\nVérifiez que l’authentification (Email/Mot de passe) est activée dans Firebase Console et activez votre VPN ou DNS, puis réessayez.',
      );
    }
    if (raw.contains('network') ||
        raw.contains('SocketException') ||
        raw.contains('TimeoutException') ||
        raw.contains('ClientException')) {
      return AppStrings.t(
        'Network connection failed. Please check your internet or VPN.',
        'Échec de la connexion réseau. Vérifiez votre connexion Internet ou VPN.',
      );
    }
    return raw;
  }

  Future<void> _submit() async {
    if (Firebase.apps.isEmpty) {
      setState(() {
        _errorMessage = AppStrings.t(
          'Firebase is not initialized on this device.',
          'Firebase n’est pas initialisé sur cet appareil.',
        );
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final auth = FirebaseAuth.instance;
      if (_isLogin) {
        await auth.signInWithEmailAndPassword(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );
      } else {
        final current = auth.currentUser;
        final cred = EmailAuthProvider.credential(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );
        if (current != null && current.isAnonymous) {
          await current.linkWithCredential(cred);
        } else {
          await auth.createUserWithEmailAndPassword(
            email: _emailController.text.trim(),
            password: _passwordController.text,
          );
        }
      }
      await AppFirebaseService.syncEncryptionKeysFromFirestore();
      if (mounted) Navigator.of(context).pop(true);
    } on FirebaseAuthException catch (e) {
      String msg;
      if (e.code == 'user-not-found') {
        msg = AppStrings.t(
          'No user found for that email address.',
          'Aucun utilisateur trouvé pour cette adresse e-mail.',
        );
      } else if (e.code == 'wrong-password') {
        msg = AppStrings.t(
          'Incorrect password. Please try again.',
          'Mot de passe incorrect. Veuillez réessayer.',
        );
      } else if (e.code == 'invalid-email') {
        msg = AppStrings.t(
          'The email address format is invalid.',
          'Le format de l’adresse e-mail est invalide.',
        );
      } else if (e.code == 'network-request-failed') {
        msg = AppStrings.t(
          'Network connection failed. Please check your internet or VPN.',
          'Échec de la connexion réseau. Vérifiez votre connexion Internet ou VPN.',
        );
      } else {
        msg = formatCleanError(e.message ?? e.toString());
      }
      setState(() => _errorMessage = msg);
    } catch (e) {
      setState(() => _errorMessage = formatCleanError(e.toString()));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text(
          _isLogin
              ? AppStrings.t('Sign In', 'Connexion')
              : AppStrings.t('Create Account', 'Créer un compte'),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.cloud_sync,
                  size: 80,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 24),
                Text(
                  _isLogin
                      ? AppStrings.t('Welcome Back', 'Bon retour !')
                      : AppStrings.t(
                          'Join French Core',
                          'Rejoindre French Core',
                        ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  AppStrings.t(
                    'Sync your progress across all devices.',
                    'Synchronisez votre progression sur tous vos appareils.',
                  ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, color: Colors.white70),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: AppStrings.t('Email', 'E-mail'),
                    prefixIcon: const Icon(Icons.email, color: Colors.white54),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: AppStrings.t('Password', 'Mot de passe'),
                    prefixIcon: const Icon(Icons.lock, color: Colors.white54),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
                const SizedBox(height: 24),
                if (_errorMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      _errorMessage!,
                      style: const TextStyle(color: Colors.redAccent),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ElevatedButton(
                  onPressed: _isLoading ? null : _submit,
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: theme.colorScheme.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          _isLogin
                              ? AppStrings.t('Sign In', 'Se connecter')
                              : AppStrings.t('Create Account', 'Créer un compte'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                ),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _isLogin = !_isLogin;
                      _errorMessage = null;
                    });
                  },
                  child: Text(
                    _isLogin
                        ? AppStrings.t(
                            "Don't have an account? Sign Up",
                            'Pas de compte ? S’inscrire',
                          )
                        : AppStrings.t(
                            'Already have an account? Sign In',
                            'Déjà un compte ? Se connecter',
                          ),
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
