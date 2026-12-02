import 'dart:ui';
import 'package:audioplayers/audioplayers.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'firebase_options.dart';
import 'models/word.dart';
import 'services/database_service.dart';
import 'services/encryption_service.dart';
import 'services/firebase_service.dart';
import 'services/media_cache_service.dart';
import 'services/progress_service.dart';
import 'services/settings_service.dart';
import 'services/sync_service.dart';
import 'services/word_api_service.dart';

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
    if (mounted) setState(() => _status = 'Chargement du dictionnaire (1 000 mots)…');
    await DatabaseService.init();
    await ProgressService().init();
    await SettingsService().init();
    await MediaCacheService.getAppDocsPath();

    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const BootstrapHomeScreen()),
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
            const Icon(Icons.menu_book_rounded, size: 72, color: Color(0xFF6366F1)),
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

/// Phase 2 verification home screen: validates dictionary search, curriculums,
/// bundled WordData loading, and fr-FR / fr-CA Edge TTS playback before Phase 3 UI.
class BootstrapHomeScreen extends StatefulWidget {
  const BootstrapHomeScreen({super.key});

  @override
  State<BootstrapHomeScreen> createState() => _BootstrapHomeScreenState();
}

class _BootstrapHomeScreenState extends State<BootstrapHomeScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final AudioPlayer _player = AudioPlayer();
  List<DictWord> _results = [];
  WordData? _selectedWord;
  bool _loadingWord = false;

  @override
  void initState() {
    super.initState();
    _results = DatabaseService.allWords.take(30).toList();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _player.dispose();
    super.dispose();
  }

  Future<void> _openWord(DictWord word) async {
    setState(() => _loadingWord = true);
    final raw = await WordApiService.fetchWordData(
      word.id.toString(),
      wordText: word.text,
    );
    if (!mounted) return;
    setState(() {
      _selectedWord = raw.isNotEmpty ? WordData.fromJson(word.id, raw) : null;
      _loadingWord = false;
    });
  }

  Future<void> _speakWord(DictWord word, {bool isQuebec = false}) async {
    final path = await WordApiService.getAudioPath(
      word.id.toString(),
      wordText: word.text,
      isQuebec: isQuebec,
    );
    if (path.isNotEmpty) {
      await _player.play(DeviceFileSource(path));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('French Core Playground')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: 'Rechercher un mot (ex: ecole, etre, maison)…',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: const Color(0xFF1E293B),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (q) {
                setState(() {
                  _results = q.trim().isEmpty
                      ? DatabaseService.allWords.take(30).toList()
                      : DatabaseService.searchWords(q);
                });
              },
            ),
            const SizedBox(height: 12),
            if (_loadingWord) const LinearProgressIndicator(),
            if (_selectedWord != null)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            _selectedWord!.word,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (_selectedWord!.badge.isNotEmpty)
                            Chip(label: Text(_selectedWord!.badge)),
                          const SizedBox(width: 8),
                          if (_selectedWord!.ipa.isNotEmpty)
                            Text(
                              '/${_selectedWord!.ipa}/',
                              style: const TextStyle(color: Colors.white60),
                            ),
                        ],
                      ),
                      if (_selectedWord!.senses.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(_selectedWord!.senses.first.de),
                        if (_selectedWord!.senses.first.ex.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '« ${_selectedWord!.senses.first.ex} »',
                              style: const TextStyle(
                                fontStyle: FontStyle.italic,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: _results.length,
                itemBuilder: (context, index) {
                  final w = _results[index];
                  return ListTile(
                    title: Text('${w.text}  ${w.badge}'),
                    subtitle: Text(
                      w.meaning,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.volume_up_rounded),
                      onPressed: () => _speakWord(w),
                    ),
                    onTap: () => _openWord(w),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
