import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SettingsService {
  static final SettingsService _instance = SettingsService._internal();
  factory SettingsService() => _instance;
  SettingsService._internal();

  late SharedPreferences _prefs;

  // Toggles for review question types
  bool enableMeaningQuestion = true;
  bool enableQuoteQuestion = true;
  bool enableSynonymQuestion = true;
  bool enableSpellingQuestion = true;
  bool enableCompareQuestion = true;
  bool enableAntonymQuestion = true;
  bool enableExampleQuestion = true;
  bool enableMisspellingQuestion = true;

  // TTS Providers & French accent preference (false = France fr-FR, true = Québec fr-CA)
  bool enableEdgeTts = true;
  bool enableGoogleTts = true;
  bool preferQuebecAccent = false;

  // Audio Focus behavior: 'duck' or 'pause'
  String audioFocusMode = 'duck';

  // Target translation language for Word View ('en', 'fa', 'off', etc.)
  String translationLanguage = 'en';

  // Word card layout preference ('list', 'grid', or 'slide')
  String? wordCardLayout;

  // UI display language ('en' default matching WordDown, or 'fr')
  String uiLanguage = 'en';
  final ValueNotifier<String> uiLanguageNotifier = ValueNotifier<String>('en');

  // Review mistake penalty: 'step1' or 'oneStep'
  String reviewMistakePenalty = 'step1';

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();

    wordCardLayout = _prefs.getString('wordCardLayout');
    reviewMistakePenalty = _prefs.getString('reviewMistakePenalty') ?? 'step1';
    uiLanguage = _prefs.getString('uiLanguage') ?? 'en';
    uiLanguageNotifier.value = uiLanguage;

    enableMeaningQuestion = _prefs.getBool('enableMeaningQuestion') ?? true;
    enableQuoteQuestion = _prefs.getBool('enableQuoteQuestion') ?? true;
    enableSynonymQuestion = _prefs.getBool('enableSynonymQuestion') ?? true;
    enableSpellingQuestion = _prefs.getBool('enableSpellingQuestion') ?? true;
    enableCompareQuestion = _prefs.getBool('enableCompareQuestion') ?? true;
    enableAntonymQuestion = _prefs.getBool('enableAntonymQuestion') ?? true;
    enableExampleQuestion = _prefs.getBool('enableExampleQuestion') ?? true;
    enableMisspellingQuestion = _prefs.getBool('enableMisspellingQuestion') ?? true;

    enableEdgeTts = _prefs.getBool('enableEdgeTts') ?? true;
    enableGoogleTts = _prefs.getBool('enableGoogleTts') ?? true;
    if (!enableEdgeTts && !enableGoogleTts) {
      enableEdgeTts = true;
    }
    preferQuebecAccent = _prefs.getBool('preferQuebecAccent') ?? false;

    audioFocusMode = _prefs.getString('audioFocusMode') ?? 'duck';
    translationLanguage = _prefs.getString('translationLanguage') ?? 'en';
    updateGlobalAudioContext();
  }

  Future<void> setUiLanguage(String lang) async {
    uiLanguage = lang;
    uiLanguageNotifier.value = lang;
    await _prefs.setString('uiLanguage', lang);
  }

  Future<void> setPreferQuebecAccent(bool val) async {
    preferQuebecAccent = val;
    await _prefs.setBool('preferQuebecAccent', val);
  }

  Future<void> setReviewMistakePenalty(String penalty) async {
    reviewMistakePenalty = penalty;
    await _prefs.setString('reviewMistakePenalty', penalty);
  }

  Future<void> setTranslationLanguage(String lang) async {
    translationLanguage = lang;
    await _prefs.setString('translationLanguage', lang);
  }

  Future<void> setWordCardLayout(String layout) async {
    wordCardLayout = layout;
    await _prefs.setString('wordCardLayout', layout);
  }

  Future<void> setMeaningQuestion(bool val) async {
    enableMeaningQuestion = val;
    await _prefs.setBool('enableMeaningQuestion', val);
  }

  Future<void> setQuoteQuestion(bool val) async {
    enableQuoteQuestion = val;
    await _prefs.setBool('enableQuoteQuestion', val);
  }

  Future<void> setSynonymQuestion(bool val) async {
    enableSynonymQuestion = val;
    await _prefs.setBool('enableSynonymQuestion', val);
  }

  Future<void> setSpellingQuestion(bool val) async {
    enableSpellingQuestion = val;
    await _prefs.setBool('enableSpellingQuestion', val);
  }

  Future<void> setCompareQuestion(bool val) async {
    enableCompareQuestion = val;
    await _prefs.setBool('enableCompareQuestion', val);
  }

  Future<void> setAntonymQuestion(bool val) async {
    enableAntonymQuestion = val;
    await _prefs.setBool('enableAntonymQuestion', val);
  }

  Future<void> setExampleQuestion(bool val) async {
    enableExampleQuestion = val;
    await _prefs.setBool('enableExampleQuestion', val);
  }

  Future<void> setMisspellingQuestion(bool val) async {
    enableMisspellingQuestion = val;
    await _prefs.setBool('enableMisspellingQuestion', val);
  }

  Future<bool> setEdgeTts(bool val) async {
    if (!val && !enableGoogleTts) return false;
    enableEdgeTts = val;
    await _prefs.setBool('enableEdgeTts', val);
    return true;
  }

  Future<bool> setGoogleTts(bool val) async {
    if (!val && !enableEdgeTts) return false;
    enableGoogleTts = val;
    await _prefs.setBool('enableGoogleTts', val);
    return true;
  }

  Future<void> setAudioFocusMode(String mode) async {
    audioFocusMode = mode;
    await _prefs.setString('audioFocusMode', mode);
    updateGlobalAudioContext();
  }

  void updateGlobalAudioContext() {
    final isDuck = audioFocusMode == 'duck';
    final audioContext = AudioContext(
      android: AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: false,
        contentType: AndroidContentType.speech,
        usageType: AndroidUsageType.assistant,
        audioFocus: isDuck
            ? AndroidAudioFocus.gainTransientMayDuck
            : AndroidAudioFocus.gainTransient,
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: isDuck ? {AVAudioSessionOptions.duckOthers} : {},
      ),
    );
    try {
      AudioPlayer.global.setAudioContext(audioContext).catchError((_) {});
    } catch (_) {}
  }
}
