import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import '../services/cache_manager_service.dart';
import '../services/settings_service.dart';
import 'login_screen.dart';
import 'sync_status_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final SettingsService _settings = SettingsService();
  AppCacheStats? _cacheStats;
  bool _loadingStats = false;

  static const Map<String, String> _languages = {
    'en': 'English',
    'fa': 'Persian (فارسی)',
    'ar': 'Arabic (العربية)',
    'es': 'Spanish (Español)',
    'de': 'German (Deutsch)',
    'tr': 'Turkish (Türkçe)',
    'ru': 'Russian (Русский)',
    'it': 'Italian (Italiano)',
    'off': 'Désactivée (Off)',
  };

  @override
  void initState() {
    super.initState();
    _refreshStats();
  }

  Future<void> _refreshStats() async {
    setState(() => _loadingStats = true);
    final stats = await CacheManagerService.getCacheStats();
    if (!mounted) return;
    setState(() {
      _cacheStats = stats;
      _loadingStats = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user =
        Firebase.apps.isNotEmpty ? FirebaseAuth.instance.currentUser : null;

    return Scaffold(
      appBar: AppBar(title: const Text('Paramètres')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                'Compte & Cloud',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.person_outline),
                      title: Text(
                        user?.email ??
                            (user?.isAnonymous == true
                                ? 'Compte anonyme'
                                : 'Hors ligne'),
                      ),
                      subtitle: const Text(
                        'Connectez-vous pour synchroniser entre Windows et Android',
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          if (user != null && !user.isAnonymous) {
                            await FirebaseAuth.instance.signOut();
                            if (mounted) setState(() {});
                          } else {
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const LoginScreen(),
                              ),
                            );
                            if (mounted) setState(() {});
                          }
                        },
                        child: Text(
                          user != null && !user.isAnonymous
                              ? 'Déconnexion'
                              : 'Connexion',
                        ),
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.sync_rounded),
                      title: const Text('Diagnostics de synchronisation'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const SyncStatusScreen(),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Prononciation & Traduction',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('Accent par défaut : Québec (fr-CA)'),
                      subtitle: const Text(
                        'Désactivé = Français de France (fr-FR)',
                      ),
                      value: _settings.preferQuebecAccent,
                      onChanged: (v) async {
                        await _settings.setPreferQuebecAccent(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Edge Neural TTS'),
                      value: _settings.enableEdgeTts,
                      onChanged: (v) async {
                        await _settings.setEdgeTts(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Google TTS (Secours)'),
                      value: _settings.enableGoogleTts,
                      onChanged: (v) async {
                        await _settings.setGoogleTts(v);
                        setState(() {});
                      },
                    ),
                    ListTile(
                      title: const Text('Langue de traduction (Fiche mot)'),
                      trailing: DropdownButton<String>(
                        value: _languages.containsKey(_settings.translationLanguage)
                            ? _settings.translationLanguage
                            : 'en',
                        items: _languages.entries
                            .map(
                              (e) => DropdownMenuItem(
                                value: e.key,
                                child: Text(e.value),
                              ),
                            )
                            .toList(),
                        onChanged: (val) async {
                          if (val != null) {
                            await _settings.setTranslationLanguage(val);
                            setState(() {});
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Modes de révision',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('Définition (Sens)'),
                      value: _settings.enableMeaningQuestion,
                      onChanged: (v) async {
                        await _settings.setMeaningQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Orthographe & Écoute'),
                      value: _settings.enableSpellingQuestion,
                      onChanged: (v) async {
                        await _settings.setSpellingQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Pièges & Homophones'),
                      value: _settings.enableMisspellingQuestion,
                      onChanged: (v) async {
                        await _settings.setMisspellingQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Citations littéraires'),
                      value: _settings.enableQuoteQuestion,
                      onChanged: (v) async {
                        await _settings.setQuoteQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Phrases en contexte'),
                      value: _settings.enableExampleQuestion,
                      onChanged: (v) async {
                        await _settings.setExampleQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Synonymes'),
                      value: _settings.enableSynonymQuestion,
                      onChanged: (v) async {
                        await _settings.setSynonymQuestion(v);
                        setState(() {});
                      },
                    ),
                    SwitchListTile(
                      title: const Text('Antonymes'),
                      value: _settings.enableAntonymQuestion,
                      onChanged: (v) async {
                        await _settings.setAntonymQuestion(v);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Stockage & Cache local',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      title: const Text('Taille totale du cache'),
                      subtitle: Text(
                        _loadingStats
                            ? 'Calcul…'
                            : '${_cacheStats?.formattedTotalSize ?? '0 B'} (${_cacheStats?.totalCount ?? 0} fichiers)',
                      ),
                      trailing: TextButton(
                        onPressed: () async {
                          await CacheManagerService.clearAllCache();
                          await _refreshStats();
                        },
                        child: const Text(
                          'Tout vider',
                          style: TextStyle(color: Colors.redAccent),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
