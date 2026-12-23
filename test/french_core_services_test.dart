import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:french_core_playground/l10n/app_strings.dart';
import 'package:french_core_playground/models/word.dart';
import 'package:french_core_playground/services/database_service.dart';
import 'package:french_core_playground/services/edge_tts_service.dart';
import 'package:french_core_playground/services/encryption_service.dart';
import 'package:french_core_playground/services/media_cache_service.dart';
import 'package:french_core_playground/services/progress_service.dart';
import 'package:french_core_playground/services/review_question_service.dart';
import 'package:french_core_playground/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DatabaseService French folding & models', () {
    test('foldFrench normalizes accents, ligatures, and apostrophes', () {
      expect(DatabaseService.foldFrench('École'), 'ecole');
      expect(DatabaseService.foldFrench('Français'), 'francais');
      expect(DatabaseService.foldFrench('Cœur'), 'coeur');
      expect(DatabaseService.foldFrench('Æquo'), 'aequo');
      expect(DatabaseService.foldFrench('J’habite'), "j'habite");
      expect(DatabaseService.foldFrench('À côté'), 'a cote');
    });

    test('WordData parses real exported French asset (158.json - maison)', () {
      final file = File('assets/words/158.json');
      expect(file.existsSync(), isTrue);

      final decoded =
          json.decode(file.readAsStringSync()) as Map<String, dynamic>;
      final data = WordData.fromJson(158, decoded);

      expect(data.wordId, 158);
      expect(data.word, 'maison');
      expect(data.badge, 'n.f.');
      expect(data.ipa, 'me.zɔ̃');
      expect(data.senses, isNotEmpty);
      expect(data.senses.first.sy, contains('demeure'));
      expect(data.phrases, isNotEmpty);
      expect(data.quotes, isNotEmpty);
      expect(data.quotes.first.imageUrl, isNotNull);
      expect(data.audioSentences, isNotEmpty);
      expect(data.audioSentences.first.audioUrl, startsWith('https://audio.tatoeba.org/'));
      expect(data.imageUrl, isNotNull);
    });
  });

  group('EdgeTtsService French configuration', () {
    test('provides distinct France and Quebec voice pools', () {
      expect(EdgeTtsService.franceVoices, contains('fr-FR-DeniseNeural'));
      expect(EdgeTtsService.quebecVoices, contains('fr-CA-SylvieNeural'));
      expect(
        EdgeTtsService.franceVoices,
        contains(EdgeTtsService.getRandomVoice(isQuebec: false)),
      );
      expect(
        EdgeTtsService.quebecVoices,
        contains(EdgeTtsService.getRandomVoice(isQuebec: true)),
      );
    });

    test('generateSecMsGecV2 produces deterministic 64-bit + SHA256 token', () {
      final token = EdgeTtsService.generateSecMsGecV2(1700000000.0);
      expect(token, matches(RegExp(r'^[0-9A-F]{16}-[0-9A-F]{64}$')));
      expect(token, EdgeTtsService.generateSecMsGecV2(1700000000.0));
    });
  });

  group('ProgressService SRS & cloud merge', () {
    test('stepIntervals defines 12 stages (0 to 365 days)', () {
      final ps = ProgressService();
      ps.resetForTesting();
      expect(ps.stepIntervals.length, 12);
      expect(ps.stepIntervals.first, Duration.zero);
      expect(ps.stepIntervals.last, const Duration(days: 365));
    });

    test('mergeFromCloud preserves known words and resolves newer timestamps', () {
      final ps = ProgressService();
      ps.resetForTesting();

      final older = DateTime.utc(2026, 1, 1, 10, 0);
      final newer = DateTime.utc(2026, 1, 2, 10, 0);

      final res1 = ps.mergeFromCloud(
        cloudProgressMap: {
          '158': {
            'WordId': 158,
            'RememberCount': 3,
            'PracticeDue': newer.toIso8601String(),
            'LastReviewed': newer.toIso8601String(),
          },
          '99': {
            'WordId': 99,
            'RememberCount': 2,
            'PracticeDue': older.toIso8601String(),
            'LastReviewed': older.toIso8601String(),
          },
        },
        cloudKnownWords: [99],
      );

      expect(res1.localUpdatedFromCloud, 1);
      expect(ps.getProgress(158)?.rememberCount, 3);
      expect(ps.knownWordIds.contains(99), isTrue);
      expect(ps.getProgress(99), isNull);
    });
  });

  group('UI Parity Localization & Curriculums', () {
    test('DatabaseService provides labels for all available curriculums', () {
      for (final c in DatabaseService.availableCurriculums) {
        expect(DatabaseService.curriculumLabels[c], isNotNull);
        expect(DatabaseService.curriculumLabels[c]!.trim(), isNotEmpty);
      }
    });

    test('SettingsService defaults uiLanguage to en and AppStrings switches live', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService();
      await settings.init();

      expect(settings.uiLanguage, 'en');
      expect(AppStrings.isFrench, isFalse);
      expect(AppStrings.t('Explore', 'Explorer'), 'Explore');
      expect(AppStrings.countWords(1), '1 word');
      expect(AppStrings.countWords(3), '3 words');

      await settings.setUiLanguage('fr');
      expect(settings.uiLanguageNotifier.value, 'fr');
      expect(AppStrings.isFrench, isTrue);
      expect(AppStrings.t('Explore', 'Explorer'), 'Explorer');
      expect(AppStrings.countWords(1), '1 mot');
      expect(AppStrings.countWords(3), '3 mots');

      await settings.setUiLanguage('en');
    });

    test('EncryptionService decrypts Python AES-256-CBC PKCS7 payload', () {
      const key = 'MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY=';
      const iv = 'YWJjZGVmMDEyMzQ1Njc4OQ==';
      final encBytes = base64Decode('r0DmmMEDl+0DVhAqMzBCNdGnCmACy8hJ+If/JZ0Ceks=');
      EncryptionService.initialize(key, iv);
      final plain = EncryptionService.decryptFile(encBytes);
      expect(json.decode(plain), {'Word': 'maison'});
    });

    test('MediaCacheService.toHuggingFaceUrl builds sharded HF dataset URL', () {
      const wmUrl =
          'https://thumb.wikimedia.org/wikipedia/commons/thumb/8/80/MaisonCausapscal.JPG/500px-MaisonCausapscal.JPG?utm_source=fr.wikipedia.org';
      expect(
        MediaCacheService.toHuggingFaceUrl(wmUrl),
        'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/50/0p/500px-MaisonCausapscal.JPG.enc',
      );
      expect(
        MediaCacheService.toHuggingFaceUrl('https://example.com/a.jpg'),
        'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/a./jp/a.jpg.enc',
      );
      expect(
        MediaCacheService.toHuggingFaceUrl(
          'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/a1/b2/a1b2_concept_12345.png',
        ),
        'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/a1/b2/a1b2_concept_12345.png.enc',
      );
    });
  });

  group('Data resilience & multi-image support', () {
    test('WordData.fromJson handles GalleryImages and malformed partial JSON safely', () {
      final malformedJson = <String, dynamic>{
        'Word': 'chat',
        'Senses': [
          {'id': 's1', 'de': 'Animal domestique', 'ex': '', 'ty': 'nom'},
          'not-a-map',
        ],
        'ZannSenses': [
          'bad-entry',
          {
            'id': 's1',
            'ImageSrc': 'https://example.com/s1.jpg',
            'Tips': ['bad-tip'],
          },
        ],
        'ZannQuotes': ['bad-quote', null],
        'GalleryImages': [
          'https://example.com/g1.jpg',
          'https://example.com/s1.jpg',
          'https://example.com/g2.jpg',
        ],
      };

      final data = WordData.fromJson(42, malformedJson);
      expect(data.senses.length, 1);
      expect(
        data.allImageUrls,
        [
          'https://example.com/s1.jpg',
          'https://example.com/g1.jpg',
          'https://example.com/g2.jpg',
        ],
      );
    });

    test('ReviewQuestionService builds DictWord fallback and handles empty variants safely', () {
      final dictWord = DictWord(
        id: 99999,
        text: 'bonjour',
        folded: 'bonjour',
        meaning: 'Salutation du jour',
        badge: 'interj.',
        ipa: 'bɔ̃.ʒuʁ',
      );

      final fallbackData = ReviewQuestionService.buildFallbackWordData(dictWord);
      expect(fallbackData.senses, isNotEmpty);
      expect(fallbackData.senses.first.de, 'Salutation du jour');

      final emptyPrepared = PreparedReviewQuestion(
        word: dictWord,
        wordData: fallbackData,
        variants: const [],
        displayImageUrl: null,
      );
      expect(emptyPrepared.currentVariant.type, 'meaning');
      expect(emptyPrepared.currentVariant.options, isNotEmpty);
    });

    test('ReviewQuestionService index bounds remain safe for high rememberCount', () {
      final ps = ProgressService();
      ps.resetForTesting();
      expect(ps.stepIntervals[12.clamp(0, ps.stepIntervals.length - 1)], const Duration(days: 365));
    });

    test('WordData parses bilingual Usage, Collocations, Comparisons, Wisdom, Facts, and Tips', () {
      final enriched = <String, dynamic>{
        'Word': 'savoir',
        'Badge': 'v.',
        'Ipa': 'sa.vwaʁ',
        'EnglishMeaning': 'to know',
        'Usage': 'Suivi d\'un infinitif ou d\'une proposition (to know a fact / how to).',
        'Senses': [
          {
            'id': 's1',
            'de': 'Connaître un fait ou une technique',
            'ex': 'Je sais nager.',
            'ty': 'verbe',
            'tp': 'Genre & Trap|Verbe irrégulier (je sais, nous savons, je saurai)|Tu sais parler français.',
          },
        ],
        'Collocations': ['savoir faire', 'à savoir'],
        'Compounds': [{'do': 'savoir-faire', 'de': 'Compétence pratique (know-how)', 'ex': 'Son savoir-faire est reconnu.', 'ty': 'composé'}],
        'Comparisons': ['connaître|connaître s\'utilise avec une personne ou un lieu (to be familiar with)'],
        'Wisdom': ['Savoir, c\'est pouvoir. — Knowledge is power.'],
        'Facts': ['Du latin sapere (avoir du goût, être sage).'],
      };

      final data = WordData.fromJson(12, enriched);
      expect(data.englishMeaning, 'to know');
      expect(data.compounds.length, 1);
      expect(data.compounds.first.doText, 'savoir-faire');
      expect(data.usage, contains('to know a fact'));
      expect(data.collocations, ['savoir faire', 'à savoir']);
      expect(data.comparisons.length, 1);
      expect(data.comparisons.first.word, 'connaître');
      expect(data.wisdom.first, contains('Knowledge is power'));
      expect(data.facts.first, contains('sapere'));
      expect(data.senses.first.tips.length, 1);
      expect(data.senses.first.tips.first.title, 'Genre & Trap');
      expect(data.senses.first.tips.first.example, 'Tu sais parler français.');
    });
  });
}
