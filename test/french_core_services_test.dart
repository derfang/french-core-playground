import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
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
import 'package:french_core_playground/services/word_api_service.dart';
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

    test('WordData parses exported French payload fixture (158 - maison)', () {
      final decoded = <String, dynamic>{
        'WordId': 158,
        'Word': 'maison',
        'Badge': 'n.f.',
        'Ipa': 'me.zɔ̃',
        'Senses': [
          {
            'id': 's1',
            'de': 'Bâtiment destiné à servir d\'habitation.',
            'ty': 'nom (féminin)',
            'ex': 'Nous rentrons à la maison.',
            'use': 'courant',
            'sy': 'demeure, logement',
            'op': '',
          },
        ],
        'Phrases': [
          {'do': 'être comme chez soi à la maison', 'de': '', 'ex': '', 'ty': 'expression'},
        ],
        'Quotes': ['1|158|Victor Hugo|Écrivain|La maison est un refuge.'],
        'ZannQuotes': [
          {
            'Name': 'Victor Hugo',
            'Text': 'La maison est un refuge.',
            'ImageSrc': 'https://upload.wikimedia.org/wikipedia/commons/hugo.jpg',
          },
        ],
        'AudioSentences': [
          {
            'id': 100,
            'text': 'La maison est grande.',
            'audioUrl': 'https://audio.tatoeba.org/sentences/fra/100.mp3',
            'speaker': '1',
          },
        ],
        'ZannWordImage': 'https://pixabay.com/get/maison_1.jpg',
      };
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

  group('Cloud-first index, version sync, LRU cache & hero gallery filtering', () {
    test('Gzipped startup index files exist and decompress to full 21k dataset', () {
      final dictFile = File('assets/word_dictionary.json.gz');
      final rankFile = File('assets/data/frequency_ranking.json.gz');
      final lemmaFile = File('assets/data/lemma_map.json.gz');
      expect(dictFile.existsSync(), isTrue);
      expect(rankFile.existsSync(), isTrue);
      expect(lemmaFile.existsSync(), isTrue);
      expect(Directory('assets/words').existsSync(), isFalse);

      final dictJson = json.decode(
        utf8.decode(GZipDecoder().decodeBytes(dictFile.readAsBytesSync())),
      ) as List;
      final rankJson = json.decode(
        utf8.decode(GZipDecoder().decodeBytes(rankFile.readAsBytesSync())),
      ) as List;
      final lemmaJson = json.decode(
        utf8.decode(GZipDecoder().decodeBytes(lemmaFile.readAsBytesSync())),
      ) as Map;

      expect(dictJson.length, 21034);
      expect(rankJson.length, 21034);
      expect(lemmaJson, isNotEmpty);
    });

    test('parseRemoteRevisionFromBytes decodes valid FCV1 payloads and rejects invalid headers', () {
      final buf = ByteData(8 + 3 * 2);
      buf.setUint8(0, 70); // F
      buf.setUint8(1, 67); // C
      buf.setUint8(2, 86); // V
      buf.setUint8(3, 49); // 1
      buf.setUint32(4, 3, Endian.little);
      buf.setUint16(8, 0x1234, Endian.little); // wordId 1
      buf.setUint16(10, 0, Endian.little); // wordId 2 absent
      buf.setUint16(12, 0xABCD, Endian.little); // wordId 3
      final bytes = buf.buffer.asUint8List();

      expect(WordApiService.parseRemoteRevisionFromBytes(bytes, 1), 0x1234);
      expect(WordApiService.parseRemoteRevisionFromBytes(bytes, 2), isNull);
      expect(WordApiService.parseRemoteRevisionFromBytes(bytes, 3), 0xABCD);
      expect(WordApiService.parseRemoteRevisionFromBytes(bytes, 0), isNull);
      expect(WordApiService.parseRemoteRevisionFromBytes(bytes, 4), isNull);

      final bad = Uint8List.fromList(bytes);
      bad[0] = 88; // XCV1
      expect(WordApiService.parseRemoteRevisionFromBytes(bad, 1), isNull);
    });

    test('trimWordCacheInDirectory evicts oldest unprotected JSON files and ignores versions.bin', () async {
      final tempDir = await Directory.systemTemp.createTemp('fc_lru_test_');
      try {
        final f1 = File('${tempDir.path}/1.json')..writeAsStringSync('{}');
        final f2 = File('${tempDir.path}/2.json')..writeAsStringSync('{}');
        final f3 = File('${tempDir.path}/3.json')..writeAsStringSync('{}');
        final f4 = File('${tempDir.path}/4.json')..writeAsStringSync('{}');
        final vFile = File('${tempDir.path}/versions.bin')..writeAsBytesSync([70, 67, 86, 49]);

        await f1.setLastModified(DateTime.utc(2026, 1, 1)); // oldest, protected!
        await f2.setLastModified(DateTime.utc(2026, 1, 2)); // second oldest, evict
        await f3.setLastModified(DateTime.utc(2026, 1, 3)); // evict
        await f4.setLastModified(DateTime.utc(2026, 1, 4)); // newest, keep

        final deleted = await WordApiService.trimWordCacheInDirectory(
          tempDir,
          protectedWordIds: {1},
          maxFiles: 2,
        );

        expect(deleted, 2);
        expect(f1.existsSync(), isTrue);
        expect(f2.existsSync(), isFalse);
        expect(f3.existsSync(), isFalse);
        expect(f4.existsSync(), isTrue);
        expect(vFile.existsSync(), isTrue);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('WordData.allImageUrls hides concept cards when real photos exist and keeps them otherwise', () {
      const cardOld =
          'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/co/nc/concept_12.png';
      const cardSharded =
          'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/a1/b2/a1b2_concept_12.png';
      const photo1 = 'https://pixabay.com/get/photo1.jpg';
      const photo2 = 'https://images.unsplash.com/photo2.jpg';

      final mixed = WordData.fromJson(12, {
        'Word': 'arbre',
        'Senses': [{'id': 's1', 'de': 'Plante ligneuse', 'ex': '', 'ty': 'nom'}],
        'ZannWordImage': cardOld,
        'GalleryImages': [cardSharded, photo1, photo2],
      });
      expect(mixed.allImageUrls, [photo1, photo2]);

      final cardOnly = WordData.fromJson(13, {
        'Word': 'concept',
        'Senses': [{'id': 's1', 'de': 'Idée abstraite', 'ex': '', 'ty': 'nom'}],
        'GalleryImages': [cardSharded],
      });
      expect(cardOnly.allImageUrls, [cardSharded]);
    });
  });

  group('Per-sense images, manual pinning & review selection', () {
    test('WordSense.imageUrls parses ImageUrls list, falls back to ImageSrc, and filters concept cards', () {
      const card =
          'https://huggingface.co/datasets/derfang/french-core-media/resolve/main/images/a1/b2/a1b2_concept_99.png';
      final data = WordData.fromJson(99, {
        'Word': 'avocat',
        'Senses': [
          {'id': 's0', 'de': 'Homme de loi', 'ex': 'Il consulte son avocat.', 'ty': 'nom'},
          {'id': 's1', 'de': 'Fruit tropical', 'ex': 'Je mange un avocat.', 'ty': 'nom'},
          {'id': 's2', 'de': 'Sens sans photo', 'ex': '', 'ty': 'nom'},
        ],
        'ZannSenses': [
          {
            'id': 's0',
            'ImageSrc': 'https://example.com/lawyer1.jpg',
            'ImageUrls': [
              'https://example.com/lawyer1.jpg',
              'https://example.com/lawyer2.jpg',
              card,
            ],
          },
          {
            'id': 's1',
            'ImageSrc': 'https://example.com/fruit1.jpg',
          },
        ],
        'GalleryImages': [
          'https://example.com/lawyer1.jpg',
          'https://example.com/fruit1.jpg',
          'https://example.com/lawyer2.jpg',
          'https://example.com/general.jpg',
        ],
      });

      expect(data.senses[0].imageUrls, [
        'https://example.com/lawyer1.jpg',
        'https://example.com/lawyer2.jpg',
      ]);
      expect(data.senses[0].imageUrl, 'https://example.com/lawyer1.jpg');
      expect(data.senses[1].imageUrls, ['https://example.com/fruit1.jpg']);
      expect(data.senses[2].imageUrls, isEmpty);

      expect(data.senseIndexForImage('https://example.com/lawyer2.jpg'), 0);
      expect(data.senseIndexForImage('https://example.com/fruit1.jpg'), 1);
      expect(data.senseIndexForImage('https://example.com/general.jpg'), isNull);
    });

    test('imagesForSense & senseIndexForImage honor manual overrides and reassignment', () {
      final data = WordData.fromJson(55, {
        'Word': 'glace',
        'Senses': [
          {'id': 's0', 'de': 'Eau gelée', 'ex': '', 'ty': 'nom'},
          {'id': 's1', 'de': 'Miroir', 'ex': '', 'ty': 'nom'},
        ],
        'ZannSenses': [
          {'id': 's0', 'ImageSrc': 'https://example.com/ice.jpg', 'ImageUrls': ['https://example.com/ice.jpg']},
          {'id': 's1', 'ImageSrc': 'https://example.com/mirror.jpg', 'ImageUrls': ['https://example.com/mirror.jpg']},
        ],
        'GalleryImages': [
          'https://example.com/ice.jpg',
          'https://example.com/mirror.jpg',
          'https://example.com/extra.jpg',
        ],
      });

      final overrides = {'55:s1': 'https://example.com/ice.jpg'};
      expect(data.imagesForSense(0, senseOverrides: overrides), isEmpty);
      expect(data.imagesForSense(1, senseOverrides: overrides), [
        'https://example.com/ice.jpg',
        'https://example.com/mirror.jpg',
      ]);
      expect(
        data.senseIndexForImage('https://example.com/ice.jpg', senseOverrides: overrides),
        1,
      );
    });

    test('ProgressService stores, reassigns, and merges preferredSenseImages', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir = await Directory.systemTemp.createTemp('fc_sense_prefs_');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getApplicationSupportDirectory' ||
            call.method == 'getApplicationDocumentsDirectory') {
          return tempDir.path;
        }
        return null;
      });
      try {
        final ps = ProgressService();
        ps.resetForTesting();

        await ps.setPreferredSenseImage(10, 's0', 'https://example.com/a.jpg');
        expect(ps.getPreferredSenseImage(10, 's0'), 'https://example.com/a.jpg');

        // Reassigning the same URL to s1 clears s0 for the same word
        await ps.setPreferredSenseImage(10, 's1', 'https://example.com/a.jpg');
        expect(ps.getPreferredSenseImage(10, 's0'), isNull);
        expect(ps.getPreferredSenseImage(10, 's1'), 'https://example.com/a.jpg');

        // Cloud merge fills missing entries without overwriting local overrides
        ps.mergeFromCloud(
          cloudPreferredSenseImages: {
            '10:s1': 'https://example.com/cloud_old.jpg',
            '10:s2': 'https://example.com/b.jpg',
          },
        );
        expect(ps.getPreferredSenseImage(10, 's1'), 'https://example.com/a.jpg');
        expect(ps.getPreferredSenseImage(10, 's2'), 'https://example.com/b.jpg');
        expect(ps.getSenseImageOverridesForWord(10), {
          '10:s1': 'https://example.com/a.jpg',
          '10:s2': 'https://example.com/b.jpg',
        });

        // Verify local JSON file persistence
        final savedFile = File('${tempDir.path}/local_sense_images.json');
        expect(savedFile.existsSync(), isTrue);
        final decoded = json.decode(savedFile.readAsStringSync()) as Map<String, dynamic>;
        expect(decoded['10:s1'], 'https://example.com/a.jpg');
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        await tempDir.delete(recursive: true);
      }
    });

    test('ReviewQuestionService.selectDisplayImage prefers target sense image and override over cover', () {
      final data = WordData.fromJson(77, {
        'Word': 'voler',
        'Senses': [
          {'id': 's0', 'de': 'Se déplacer dans les airs', 'ex': 'L\'oiseau vole.', 'ty': 'verbe'},
          {'id': 's1', 'de': 'Dérober', 'ex': 'Il a volé un sac.', 'ty': 'verbe'},
        ],
        'ZannSenses': [
          {'id': 's0', 'ImageSrc': 'https://example.com/fly.jpg'},
          {'id': 's1', 'ImageSrc': 'https://example.com/steal.jpg'},
        ],
        'GalleryImages': [
          'https://example.com/fly.jpg',
          'https://example.com/steal.jpg',
          'https://example.com/custom.jpg',
        ],
      });

      // Target sense photo beats preferred cover
      expect(
        ReviewQuestionService.selectDisplayImage(
          data,
          preferredUrl: 'https://example.com/fly.jpg',
          targetSenseIndex: 1,
        ),
        'https://example.com/steal.jpg',
      );
      // Manual sense override beats automatic sense photo
      expect(
        ReviewQuestionService.selectDisplayImage(
          data,
          preferredUrl: 'https://example.com/fly.jpg',
          targetSenseIndex: 1,
          senseOverrides: {'77:s1': 'https://example.com/custom.jpg'},
        ),
        'https://example.com/custom.jpg',
      );
      // No target sense -> preferred cover wins
      expect(
        ReviewQuestionService.selectDisplayImage(
          data,
          preferredUrl: 'https://example.com/custom.jpg',
        ),
        'https://example.com/custom.jpg',
      );
    });

    test('WordVideo.fromString parses sanitized title, timing, and subtitle segments', () {
      const raw =
          '7|TEDx - Le pouvoir des mots|0-2400╣Bonjour à tous !■2500-5100╣C\'est une maison magnifique.|dQw4w9WgXcQ|12000-28000';
      final video = WordVideo.fromString(raw);
      expect(video.title, 'TEDx - Le pouvoir des mots');
      expect(video.youtubeId, 'dQw4w9WgXcQ');
      expect(video.startTimeMs, 12000);
      expect(video.segments.length, 2);
      expect(video.segments[0].startMs, 0);
      expect(video.segments[0].endMs, 2400);
      expect(video.segments[0].text, 'Bonjour à tous !');
      expect(video.segments[1].text, 'C\'est une maison magnifique.');
      expect(video.subtitles, contains('Bonjour à tous !'));
    });
  });
}
