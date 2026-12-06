import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/settings_service.dart';
import '../services/encryption_service.dart';
import '../services/word_api_service.dart';
import '../services/cache_manager_service.dart';
import '../l10n/app_strings.dart';
import 'login_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  _SettingsScreenState createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final SettingsService _settingsService = SettingsService();
  AppCacheStats? _cacheStats;
  bool _loadingStats = false;

  @override
  void initState() {
    super.initState();
    _refreshCacheStats();
  }

  Future<void> _refreshCacheStats() async {
    if (!mounted) return;
    setState(() => _loadingStats = true);
    final stats = await CacheManagerService.getCacheStats();
    if (!mounted) return;
    setState(() {
      _cacheStats = stats;
      _loadingStats = false;
    });
  }

  Future<void> _clearWordDefinitions() async {
    final stats = await CacheManagerService.clearWordDefinitions();
    await _refreshCacheStats();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          AppStrings.t(
            'Cleared ${stats.count} word definitions (${stats.formattedSize}). Words will re-fetch fresh when viewed.',
            '${stats.count} définitions supprimées (${stats.formattedSize}). Les mots seront rechargés à la consultation.',
          ),
        ),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  Future<void> _clearPronunciations() async {
    final stats = await CacheManagerService.clearPronunciations();
    await _refreshCacheStats();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          AppStrings.t(
            'Cleared ${stats.count} pronunciation audio files (${stats.formattedSize}).',
            '${stats.count} fichiers audio supprimés (${stats.formattedSize}).',
          ),
        ),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  Future<void> _clearMedia() async {
    final stats = await CacheManagerService.clearMedia();
    await _refreshCacheStats();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          AppStrings.t(
            'Cleared ${stats.count} images and media illustrations (${stats.formattedSize}).',
            '${stats.count} images et illustrations supprimées (${stats.formattedSize}).',
          ),
        ),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  Future<void> _confirmAndClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            const SizedBox(width: 8),
            Text(
              AppStrings.t('Clear All Cache?', 'Vider tout le cache ?'),
              style: const TextStyle(color: Colors.white, fontSize: 18),
            ),
          ],
        ),
        content: Text(
          AppStrings.t(
            'This will remove all downloaded word definitions, pronunciation audio, and media illustrations.\n\nYour learning progress, streaks, and account data will NOT be affected.',
            'Cela supprimera toutes les définitions, audios de prononciation et illustrations téléchargés.\n\nVotre progression, vos séries et vos données de compte ne seront PAS affectées.',
          ),
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              AppStrings.t('Cancel', 'Annuler'),
              style: const TextStyle(color: Colors.white60),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(AppStrings.t('Clear All', 'Tout vider')),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final freed = await CacheManagerService.clearAllCache();
      await _refreshCacheStats();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.t(
              'Cleared all cache (${freed.formattedTotalSize} freed across ${freed.totalCount} items).',
              'Tout le cache vidé (${freed.formattedTotalSize} libérés sur ${freed.totalCount} éléments).',
            ),
          ),
          backgroundColor: const Color(0xFF1E293B),
        ),
      );
    }
  }

  static const Map<String, String> _languages = {
    'fa': 'Persian (فارسی)',
    'ar': 'Arabic (العربية)',
    'es': 'Spanish (Español)',
    'fr': 'French (Français)',
    'de': 'German (Deutsch)',
    'tr': 'Turkish (Türkçe)',
    'ru': 'Russian (Русский)',
    'it': 'Italian (Italiano)',
    'zh-CN': 'Chinese (中文)',
    'ja': 'Japanese (日本語)',
    'ko': 'Korean (한국어)',
    'hi': 'Hindi (हिन्दी)',
    'off': 'Disabled (Off)',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(kToolbarHeight + (defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0)),
        child: Padding(
          padding: EdgeInsets.only(top: defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0),
          child: AppBar(
            title: Text(AppStrings.t('Settings', 'Paramètres'), style: const TextStyle(fontWeight: FontWeight.w800)),
            backgroundColor: Colors.transparent,
            elevation: 0,
          ),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              theme.scaffoldBackgroundColor,
              Color(0xFF1E1B4B), // Deep indigo
            ],
          ),
        ),
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 800),
              child: ListView(
                cacheExtent: 1500,
                padding: const EdgeInsets.all(24.0),
            children: [
              Text(
                AppStrings.t(
                  'App Interface Language',
                  'Langue de l\'interface',
                ),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Choose the language used for menus, buttons, and labels.',
                  'Choisissez la langue des menus, boutons et libellés.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                margin: const EdgeInsets.only(bottom: 24),
                color: Colors.white.withOpacity(0.05),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.1)),
                ),
                child: Column(
                  children: [
                    RadioListTile<String>(
                      title: const Text(
                        'English',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      subtitle: const Text(
                        'Default WordDown-style interface',
                        style: TextStyle(color: Colors.white70),
                      ),
                      value: 'en',
                      groupValue: _settingsService.uiLanguage,
                      activeColor: theme.primaryColor,
                      onChanged: (val) async {
                        if (val != null) {
                          await _settingsService.setUiLanguage(val);
                          if (mounted) setState(() {});
                        }
                      },
                    ),
                    const Divider(color: Colors.white12, height: 1),
                    RadioListTile<String>(
                      title: const Text(
                        'Français',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      subtitle: const Text(
                        'Interface en français',
                        style: TextStyle(color: Colors.white70),
                      ),
                      value: 'fr',
                      groupValue: _settingsService.uiLanguage,
                      activeColor: theme.primaryColor,
                      onChanged: (val) async {
                        if (val != null) {
                          await _settingsService.setUiLanguage(val);
                          if (mounted) setState(() {});
                        }
                      },
                    ),
                  ],
                ),
              ),
              Text(
                AppStrings.t('Account', 'Compte'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 16),
              StreamBuilder<User?>(
                initialData: FirebaseAuth.instance.currentUser,
                stream: FirebaseAuth.instance.authStateChanges(),
                builder: (context, snapshot) {
                  final user = snapshot.data ?? FirebaseAuth.instance.currentUser;
                  if (user != null) {
                    return Container(
                      padding: EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.05),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.account_circle, size: 40, color: theme.primaryColor),
                          SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(AppStrings.t('Logged in as', 'Connecté en tant que'), style: const TextStyle(color: Colors.white54, fontSize: 12)),
                                Text(user.email ?? AppStrings.t('Unknown', 'Inconnu'), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () async {
                              await EncryptionService.clearLocalStorage();
                              await FirebaseAuth.instance.signOut();
                            },
                            child: Text(AppStrings.t('Log Out', 'Se déconnecter'), style: const TextStyle(color: Colors.redAccent)),
                          )
                        ],
                      ),
                    );
                  } else {
                    return ElevatedButton.icon(
                      onPressed: () {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => LoginScreen()));
                      },
                      icon: Icon(Icons.cloud_sync, color: Colors.black87),
                      label: Text(AppStrings.t('Sign In to Sync Progress', 'Se connecter pour synchroniser'), style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: theme.primaryColor,
                        padding: EdgeInsets.symmetric(vertical: 16),
                      ),
                    );
                  }
                },
              ),
              SizedBox(height: 32),
              Text(
                AppStrings.t('Question Types', 'Types de questions'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 16),
              _buildToggle(
                AppStrings.t('Meaning Selection', 'Choix de la définition'),
                AppStrings.t(
                  'Choose the correct definition from 4 options.',
                  'Choisissez la bonne définition parmi 4 options.',
                ),
                _settingsService.enableMeaningQuestion,
                (val) {
                  setState(() => _settingsService.setMeaningQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Quote Fill-in-the-Blank', 'Citation à compléter'),
                AppStrings.t(
                  'Complete famous quotes with the missing word.',
                  'Complétez des citations célèbres avec le mot manquant.',
                ),
                _settingsService.enableQuoteQuestion,
                (val) {
                  setState(() => _settingsService.setQuoteQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Synonym / Antonym Matching', 'Association synonyme / antonyme'),
                AppStrings.t(
                  'Identify related or opposite words.',
                  'Identifiez des mots proches ou opposés.',
                ),
                _settingsService.enableSynonymQuestion,
                (val) {
                  setState(() => _settingsService.setSynonymQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Audio Listening Challenge', 'Défi d\'écoute audio'),
                AppStrings.t(
                  'Listen to the word and select the correct meaning.',
                  'Écoutez le mot et sélectionnez sa signification.',
                ),
                _settingsService.enableSpellingQuestion,
                (val) {
                  setState(() => _settingsService.setSpellingQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Compare With', 'Comparer avec'),
                AppStrings.t(
                  'Distinguish between two easily confused words.',
                  'Distinguez deux mots souvent confondus.',
                ),
                _settingsService.enableCompareQuestion,
                (val) {
                  setState(() => _settingsService.setCompareQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Antonym Questions', 'Questions d\'antonymes'),
                AppStrings.t(
                  'Identify opposites of the target word.',
                  'Identifiez le contraire du mot cible.',
                ),
                _settingsService.enableAntonymQuestion,
                (val) {
                  setState(() => _settingsService.setAntonymQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Example Questions', 'Phrases d\'exemple'),
                AppStrings.t(
                  'Fill in the blank for dictionary example sentences.',
                  'Complétez le mot manquant dans des phrases d\'exemple.',
                ),
                _settingsService.enableExampleQuestion,
                (val) {
                  setState(() => _settingsService.setExampleQuestion(val));
                }
              ),
              _buildToggle(
                AppStrings.t('Misspelling Questions', 'Pièges orthographiques'),
                AppStrings.t(
                  'Identify the correct spelling from common misspellings.',
                  'Repérez la bonne orthographe parmi des erreurs courantes.',
                ),
                _settingsService.enableMisspellingQuestion,
                (val) {
                  setState(() => _settingsService.setMisspellingQuestion(val));
                }
              ),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Review Mistake Penalty', 'Pénalité d\'erreur en révision'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Choose how the app adjusts a word\'s review schedule when you make a mistake on a review quiz.',
                  'Choisissez comment l\'application ajuste le calendrier de révision après une erreur.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                color: Colors.white.withOpacity(0.05),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.1)),
                ),
                child: Column(
                  children: [
                    RadioListTile<String>(
                      title: Text(AppStrings.t('Reset to Step 1 (1 day)', 'Revenir à l\'étape 1 (1 jour)'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                      subtitle: Text(
                        AppStrings.t(
                          'Recommended. Return to day 1 to re-learn the forgotten word immediately (traditional Leitner/Anki spaced repetition).',
                          'Recommandé. Repartir au jour 1 pour réapprendre immédiatement le mot oublié (répétition espacée classique).',
                        ),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      value: 'step1',
                      groupValue: _settingsService.reviewMistakePenalty,
                      activeColor: theme.primaryColor,
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _settingsService.setReviewMistakePenalty(val));
                        }
                      },
                    ),
                    Divider(color: Colors.white12, height: 1),
                    RadioListTile<String>(
                      title: Text(AppStrings.t('Demote 1 Step', 'Reculer d\'1 étape'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                      subtitle: Text(
                        AppStrings.t(
                          'Gentle penalty: decrease interval by one step (e.g. from 6 months to 3 months).',
                          'Pénalité douce : réduit l\'intervalle d\'un palier (ex. de 6 mois à 3 mois).',
                        ),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      value: 'oneStep',
                      groupValue: _settingsService.reviewMistakePenalty,
                      activeColor: theme.primaryColor,
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _settingsService.setReviewMistakePenalty(val));
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Text-to-Speech (TTS)', 'Synthèse vocale (TTS)'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Edge Neural voices power the primary word pronunciations and natural sentence readings. When both providers are enabled, sentence examples alternate naturally.',
                  'Les voix neuronales Edge assurent la prononciation principale et la lecture naturelle des phrases. Si les deux fournisseurs sont activés, ils alternent naturellement.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              _buildToggle(
                AppStrings.t('Edge Neural Voices', 'Voix neuronales Edge'),
                AppStrings.t(
                  'Natural, high-definition French neural voices (Denise, Henri, Sylvie, Jean).',
                  'Voix françaises haute définition (Denise, Henri, Sylvie, Jean).',
                ),
                _settingsService.enableEdgeTts,
                (val) async {
                  final success = await _settingsService.setEdgeTts(val);
                  if (!context.mounted) return;
                  if (!success) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          AppStrings.t(
                            'At least one TTS provider must remain enabled.',
                            'Au moins un fournisseur TTS doit rester activé.',
                          ),
                        ),
                      ),
                    );
                  }
                  setState(() {});
                },
              ),
              _buildToggle(
                AppStrings.t('Google Translate TTS', 'Synthèse Google Translate'),
                AppStrings.t('Classic web synthesizer.', 'Synthétiseur web classique.'),
                _settingsService.enableGoogleTts,
                (val) async {
                  final success = await _settingsService.setGoogleTts(val);
                  if (!context.mounted) return;
                  if (!success) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          AppStrings.t(
                            'At least one TTS provider must remain enabled.',
                            'Au moins un fournisseur TTS doit rester activé.',
                          ),
                        ),
                      ),
                    );
                  }
                  setState(() {});
                },
              ),
              _buildToggle(
                AppStrings.t('Prefer Québec Accent (fr-CA)', 'Accent québécois (fr-CA)'),
                AppStrings.t(
                  'Use Canadian French voices by default instead of Metropolitan France (fr-FR).',
                  'Utiliser les voix canadiennes par défaut au lieu de la France (fr-FR).',
                ),
                _settingsService.preferQuebecAccent,
                (val) async {
                  await _settingsService.setPreferQuebecAccent(val);
                  setState(() {});
                },
              ),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Word Translation', 'Traduction des mots'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Show a concise native translation next to the word in the word view screen.',
                  'Affiche une traduction concise à côté du mot dans la fiche du mot.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                color: Colors.white.withOpacity(0.05),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.1)),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Icon(Icons.translate, color: theme.primaryColor),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(AppStrings.t('Native Language', 'Langue maternelle'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                            const SizedBox(height: 2),
                            Text(
                              _languages[_settingsService.translationLanguage] ?? 'Persian (فارسی)',
                              style: const TextStyle(color: Colors.white70, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _languages.containsKey(_settingsService.translationLanguage)
                              ? _settingsService.translationLanguage
                              : 'fa',
                          dropdownColor: const Color(0xFF1E1B4B),
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                          icon: const Icon(Icons.arrow_drop_down, color: Colors.white70),
                          items: _languages.entries.map((entry) {
                            return DropdownMenuItem<String>(
                              value: entry.key,
                              child: Text(entry.value, style: const TextStyle(color: Colors.white)),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _settingsService.setTranslationLanguage(val));
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Background Music Behavior', 'Comportement audio en arrière-plan'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Choose how the app interacts with other media players (Spotify, YouTube Music, Podcasts) when playing pronunciations.',
                  'Choisissez comment l\'application interagit avec les autres lecteurs audio pendant la prononciation.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                color: Colors.white.withOpacity(0.05),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.1)),
                ),
                child: Column(
                  children: [
                    RadioListTile<String>(
                      title: Text(AppStrings.t('Duck Music (Lower Volume)', 'Baisser le volume de la musique'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                      subtitle: Text(
                        AppStrings.t(
                          'Temporarily lowers background music volume while the word or sentence is pronounced, then restores it.',
                          'Baisse temporairement la musique de fond pendant la prononciation, puis la rétablit.',
                        ),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      value: 'duck',
                      groupValue: _settingsService.audioFocusMode,
                      activeColor: theme.primaryColor,
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _settingsService.setAudioFocusMode(val));
                        }
                      },
                    ),
                    Divider(color: Colors.white12, height: 1),
                    RadioListTile<String>(
                      title: Text(AppStrings.t('Pause & Resume Music', 'Mettre en pause et reprendre'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                      subtitle: Text(
                        AppStrings.t(
                          'Temporarily pauses background music while pronunciation plays, and resumes it when done.',
                          'Met en pause la musique pendant la prononciation, puis la reprend ensuite.',
                        ),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      value: 'pause',
                      groupValue: _settingsService.audioFocusMode,
                      activeColor: theme.primaryColor,
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _settingsService.setAudioFocusMode(val));
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Storage & Cache', 'Stockage et cache'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Inspect and manage offline cached definitions, pronunciations, and media illustrations.',
                  'Inspectez et gérez les définitions, prononciations et illustrations en cache hors ligne.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              _buildCacheManagementCard(theme),
              const SizedBox(height: 32),
              Text(
                AppStrings.t('Cloud API & Diagnostics', 'API Cloud et diagnostics'),
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppStrings.t(
                  'Verify connection to your live GitHub Encrypted REST API.',
                  'Vérifiez la connexion à votre API REST chiffrée sur GitHub.',
                ),
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
              const SizedBox(height: 16),
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                color: Colors.white.withOpacity(0.05),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(color: Colors.white.withOpacity(0.1)),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.primaryColor.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.cloud_done, color: theme.primaryColor),
                    ),
                    title: Text(AppStrings.t('Test GitHub Cloud API', 'Tester l\'API Cloud GitHub'), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                    subtitle: Text(
                      AppStrings.t(
                        'Sends a test ping to your encrypted API and tests AES decryption.',
                        'Envoie un test à votre API chiffrée et vérifie le déchiffrement AES.',
                      ),
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    trailing: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: theme.primaryColor,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () async {
                        showDialog(
                          context: context,
                          barrierDismissible: false,
                          builder: (_) => const Center(child: CircularProgressIndicator()),
                        );
                        final res = await WordApiService.testCloudApi();
                        if (!context.mounted) return;
                        Navigator.of(context).pop();

                        showDialog(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            backgroundColor: const Color(0xFF1E293B),
                            title: Row(
                              children: [
                                Icon(
                                  res['success'] == true ? Icons.check_circle : Icons.error,
                                  color: res['success'] == true ? Colors.greenAccent : Colors.redAccent,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  res['success'] == true
                                      ? AppStrings.t('Cloud API Working!', 'API Cloud opérationnelle !')
                                      : AppStrings.t('Connection Failed', 'Échec de connexion'),
                                  style: const TextStyle(fontSize: 18),
                                ),
                              ],
                            ),
                            content: Text(
                              res['success'] == true
                                  ? 'Successfully fetched and decrypted word #${res['word']} from GitHub in ${res['latencyMs']}ms!\n\nPayload Size: ${res['bytes']} bytes\nSenses: ${res['senses']}\n\nYour encrypted Cloud REST API is 100% operational.'
                                  : 'Error: ${res['error']}\nLatency: ${res['latencyMs']}ms\n\nApp will use bundled local assets automatically.',
                              style: const TextStyle(color: Colors.white70),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(ctx).pop(),
                                child: const Text('OK'),
                              ),
                            ],
                          ),
                        );
                      },
                      child: Text(AppStrings.t('Test Ping', 'Tester')),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  ),
);
  }

  Widget _buildCacheManagementCard(ThemeData theme) {
    final stats = _cacheStats;
    final totalBytes = stats?.totalBytes ?? 0;
    final totalCount = stats?.totalCount ?? 0;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: Colors.white.withOpacity(0.05),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withOpacity(0.1)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: Total footprint and refresh button
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(Icons.storage_rounded, color: theme.primaryColor, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        AppStrings.t('Total Cache Footprint', 'Espace total du cache'),
                        style: const TextStyle(color: Colors.white60, fontSize: 12, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            _loadingStats ? AppStrings.t('Calculating...', 'Calcul...') : (stats?.formattedTotalSize ?? '0 B'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                            ),
                          ),
                          if (!_loadingStats && stats != null) ...[
                            const SizedBox(width: 8),
                            Text(
                              AppStrings.t('($totalCount items)', '($totalCount éléments)'),
                              style: const TextStyle(color: Colors.white54, fontSize: 13),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: _loadingStats
                      ? SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: theme.primaryColor),
                        )
                      : const Icon(Icons.refresh, color: Colors.white70),
                  tooltip: AppStrings.t('Refresh Cache Metrics', 'Actualiser le cache'),
                  onPressed: _loadingStats ? null : _refreshCacheStats,
                ),
              ],
            ),

            const SizedBox(height: 18),

            // Storage Proportion Progress Bar
            if (totalBytes > 0 && stats != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  height: 8,
                  child: Row(
                    children: [
                      if (stats.wordDefinitions.bytes > 0)
                        Expanded(
                          flex: (stats.wordDefinitions.bytes * 1000 / totalBytes).round().clamp(1, 1000),
                          child: Container(color: Colors.cyanAccent),
                        ),
                      if (stats.pronunciations.bytes > 0)
                        Expanded(
                          flex: (stats.pronunciations.bytes * 1000 / totalBytes).round().clamp(1, 1000),
                          child: Container(color: const Color(0xFFA855F7)), // Purple
                        ),
                      if (stats.media.bytes > 0)
                        Expanded(
                          flex: (stats.media.bytes * 1000 / totalBytes).round().clamp(1, 1000),
                          child: Container(color: Colors.amberAccent),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Legend row
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _buildLegendItem(AppStrings.t('Word Data', 'Définitions'), Colors.cyanAccent),
                  _buildLegendItem(AppStrings.t('Pronunciations', 'Prononciations'), const Color(0xFFA855F7)),
                  _buildLegendItem(AppStrings.t('Illustrations & Media', 'Illustrations et médias'), Colors.amberAccent),
                ],
              ),
            ] else ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  AppStrings.t(
                    'No offline cache files stored on device.',
                    'Aucun fichier en cache hors ligne sur cet appareil.',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ),
            ],

            const Divider(color: Colors.white12, height: 28),

            // 1. Word Definitions Tile
            _buildCategoryRow(
              icon: Icons.article_outlined,
              iconColor: Colors.cyanAccent,
              title: AppStrings.t('Word Definitions (JSON)', 'Définitions des mots (JSON)'),
              subtitle: AppStrings.t(
                '${stats?.wordDefinitions.count ?? 0} words • ${stats?.wordDefinitions.formattedSize ?? '0 B'}',
                '${stats?.wordDefinitions.count ?? 0} mots • ${stats?.wordDefinitions.formattedSize ?? '0 B'}',
              ),
              hasItems: (stats?.wordDefinitions.count ?? 0) > 0,
              onClear: _clearWordDefinitions,
            ),

            const Divider(color: Colors.white12, height: 16),

            // 2. Pronunciations Tile
            _buildCategoryRow(
              icon: Icons.volume_up_outlined,
              iconColor: const Color(0xFFA855F7),
              title: AppStrings.t('Pronunciation Audio (MP3)', 'Audio de prononciation (MP3)'),
              subtitle: AppStrings.t(
                '${stats?.pronunciations.count ?? 0} audio files • ${stats?.pronunciations.formattedSize ?? '0 B'}',
                '${stats?.pronunciations.count ?? 0} fichiers audio • ${stats?.pronunciations.formattedSize ?? '0 B'}',
              ),
              hasItems: (stats?.pronunciations.count ?? 0) > 0,
              onClear: _clearPronunciations,
            ),

            const Divider(color: Colors.white12, height: 16),

            // 3. Media & Illustrations Tile
            _buildCategoryRow(
              icon: Icons.image_outlined,
              iconColor: Colors.amberAccent,
              title: AppStrings.t('Illustrations & Media', 'Illustrations et médias'),
              subtitle: AppStrings.t(
                '${stats?.media.count ?? 0} media files • ${stats?.media.formattedSize ?? '0 B'}',
                '${stats?.media.count ?? 0} fichiers média • ${stats?.media.formattedSize ?? '0 B'}',
              ),
              hasItems: (stats?.media.count ?? 0) > 0,
              onClear: _clearMedia,
            ),

            const Divider(color: Colors.white12, height: 28),

            // Clear All Cache Action Button
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: totalCount > 0 ? Colors.redAccent : Colors.white24,
                  side: BorderSide(
                    color: totalCount > 0 ? Colors.redAccent.withOpacity(0.5) : Colors.white12,
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: Icon(
                  Icons.delete_sweep_outlined,
                  color: totalCount > 0 ? Colors.redAccent : Colors.white24,
                  size: 20,
                ),
                label: Text(
                  AppStrings.t('Clear All Cache', 'Vider tout le cache'),
                  style: TextStyle(
                    color: totalCount > 0 ? Colors.redAccent : Colors.white24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: totalCount > 0 ? _confirmAndClearAll : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLegendItem(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11)),
      ],
    );
  }

  Widget _buildCategoryRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool hasItems,
    required VoidCallback onClear,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: iconColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: iconColor, size: 20),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600, color: Colors.white, fontSize: 14),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: hasItems ? Colors.white70 : Colors.white24,
              side: BorderSide(color: hasItems ? Colors.white24 : Colors.white10),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: hasItems ? onClear : null,
            child: Text(AppStrings.t('Clear', 'Vider'), style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildToggle(String title, String subtitle, bool value, ValueChanged<bool> onChanged) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      color: Colors.white.withOpacity(0.05),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Colors.white.withOpacity(0.1)),
      ),
      child: SwitchListTile(
        title: Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
        subtitle: Text(subtitle, style: TextStyle(color: Colors.white70)),
        value: value,
        onChanged: onChanged,
        activeColor: Theme.of(context).primaryColor,
      ),
    );
  }
}
