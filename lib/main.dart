import 'dart:ui';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'firebase_options.dart';
import 'screens/home_screen.dart';
import 'services/database_service.dart';
import 'services/encryption_service.dart';
import 'services/firebase_service.dart';
import 'services/media_cache_service.dart';
import 'services/progress_service.dart';
import 'services/settings_service.dart';
import 'services/sync_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FrenchCoreApp());
}

class FrenchCoreApp extends StatefulWidget {
  const FrenchCoreApp({super.key});

  @override
  State<FrenchCoreApp> createState() => _FrenchCoreAppState();
}

class _FrenchCoreAppState extends State<FrenchCoreApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        if (SyncService().isSyncing.value) {
          await SyncService().waitForSyncToComplete(const Duration(seconds: 3));
        }
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'French Core Playground',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        primaryColor: const Color(0xFF6366F1),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF6366F1),
          secondary: Color(0xFF8B5CF6),
          surface: Color(0xFF1E293B),
        ),
        textTheme: GoogleFonts.outfitTextTheme(ThemeData.dark().textTheme),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.transparent,
          elevation: 0,
          centerTitle: true,
        ),
        cardTheme: CardThemeData(
          color: const Color(0xFF1E293B),
          elevation: 8,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      home: const SplashLoadingScreen(),
    );
  }
}

class SplashLoadingScreen extends StatefulWidget {
  const SplashLoadingScreen({super.key});

  @override
  State<SplashLoadingScreen> createState() => _SplashLoadingScreenState();
}

class _SplashLoadingScreenState extends State<SplashLoadingScreen> {
  String _status = 'Initialisation de French Core Playground…';

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      if (FirebaseAuth.instance.currentUser == null) {
        await AppFirebaseService.signInAnonymously()
            .timeout(const Duration(seconds: 4), onTimeout: () => null);
      }
    } catch (e) {
      debugPrint('Firebase offline/init note: $e');
    }

    await EncryptionService.loadFromLocalStorage();
    if (mounted) {
      setState(() => _status = 'Chargement du dictionnaire (1 000 mots)…');
    }
    await DatabaseService.init();
    await ProgressService().init();
    await SettingsService().init();
    await MediaCacheService.getAppDocsPath();

    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const HomeScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.menu_book_rounded,
              size: 72,
              color: Color(0xFF6366F1),
            ),
            const SizedBox(height: 16),
            const Text(
              'French Core Playground',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(_status, style: const TextStyle(color: Colors.white60)),
          ],
        ),
      ),
    );
  }
}
