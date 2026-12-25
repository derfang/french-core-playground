import 'dart:convert';
import 'dart:math';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'encryption_service.dart';

String _decodeGzipUtf8(Uint8List bytes) {
  return utf8.decode(GZipDecoder().decodeBytes(bytes));
}

class DictWord {
  final int id;
  final String text;
  final String folded;
  final String meaning;
  final String badge;
  final String ipa;

  DictWord({
    required this.id,
    required this.text,
    required this.folded,
    required this.meaning,
    this.badge = '',
    this.ipa = '',
  });

  factory DictWord.fromJson(Map<String, dynamic> json) {
    final w = json['w']?.toString() ?? '';
    return DictWord(
      id: (json['i'] as num?)?.toInt() ?? 0,
      text: w,
      folded: json['f']?.toString() ?? DatabaseService.foldFrench(w),
      meaning: json['m']?.toString() ?? '',
      badge: json['g']?.toString() ?? '',
      ipa: json['ipa']?.toString() ?? '',
    );
  }
}

class DatabaseService {
  static List<DictWord> _allWords = [];
  static Map<int, DictWord> _wordMap = {};
  static Map<int, int> _frequencyRanks = {};
  static Map<String, int> _lemmaMap = {};

  static const List<String> _allCurriculumKeys = [
    'Top_250_Essentiels',
    'Top_500_Quotidien',
    'Top_1000_Avance',
    'Top_2500_Courant',
    'Top_5000_Intermediaire',
    'Top_10000_Avance',
    'Top_21000_Complet',
    'Verbes_Essentiels',
    'Noms_Genre_M_F',
    'Homophones_et_Pieges',
  ];

  static List<String> availableCurriculums = [
    'Top_250_Essentiels',
    'Top_500_Quotidien',
    'Top_1000_Avance',
    'Verbes_Essentiels',
    'Noms_Genre_M_F',
    'Homophones_et_Pieges',
  ];

  static const Map<String, String> curriculumLabels = {
    'Top_250_Essentiels': 'Top 250 Essentiels',
    'Top_500_Quotidien': '251–500 Quotidien',
    'Top_1000_Avance': '501–1000 Avancé',
    'Top_2500_Courant': '1001–2500 Courant',
    'Top_5000_Intermediaire': '2501–5000 Intermédiaire',
    'Top_10000_Avance': '5001–10000 Avancé',
    'Top_21000_Complet': '10001–21000+ Complet',
    'Verbes_Essentiels': 'Verbes Essentiels',
    'Noms_Genre_M_F': 'Noms (Masculin / Féminin)',
    'Homophones_et_Pieges': 'Homophones & Pièges',
  };

  /// Folds French diacritics and ligatures for accent-insensitive search.
  static String foldFrench(String input) {
    final s = input.toLowerCase();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      switch (s[i]) {
        case 'à':
        case 'â':
        case 'ä':
        case 'á':
          buf.write('a');
          break;
        case 'é':
        case 'è':
        case 'ê':
        case 'ë':
          buf.write('e');
          break;
        case 'î':
        case 'ï':
        case 'ì':
        case 'í':
          buf.write('i');
          break;
        case 'ô':
        case 'ö':
        case 'ò':
        case 'ó':
          buf.write('o');
          break;
        case 'ù':
        case 'û':
        case 'ü':
        case 'ú':
          buf.write('u');
          break;
        case 'ÿ':
          buf.write('y');
          break;
        case 'ç':
          buf.write('c');
          break;
        case 'œ':
          buf.write('oe');
          break;
        case 'æ':
          buf.write('ae');
          break;
        case '’':
          buf.write("'");
          break;
        default:
          buf.write(s[i]);
      }
    }
    return buf.toString();
  }

  static Future<String> _loadAssetTextOrEncrypted(
    String gzAssetPath,
    String plainAssetPath,
    String encAssetPath,
  ) async {
    try {
      final byteData = await rootBundle.load(gzAssetPath);
      final bytes = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      return await compute(_decodeGzipUtf8, bytes);
    } catch (_) {}
    try {
      return await rootBundle.loadString(plainAssetPath);
    } catch (_) {
      final byteData = await rootBundle.load(encAssetPath);
      return EncryptionService.decryptFile(
        byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
      );
    }
  }

  static Future<void> init() async {
    final jsonString = await _loadAssetTextOrEncrypted(
      'assets/word_dictionary.json.gz',
      'assets/word_dictionary.json',
      'assets/word_dictionary.json.enc',
    );
    _allWords = await compute(_parseDictWords, jsonString);
    _wordMap = {for (final w in _allWords) w.id: w};

    try {
      final rankString = await _loadAssetTextOrEncrypted(
        'assets/data/frequency_ranking.json.gz',
        'assets/data/frequency_ranking.json',
        'assets/data/frequency_ranking.json.enc',
      );
      _frequencyRanks = await compute(_parseFrequencyRanks, rankString);
    } catch (e) {
      debugPrint('Error loading frequency ranks: $e');
    }

    try {
      final lemmaString = await _loadAssetTextOrEncrypted(
        'assets/data/lemma_map.json.gz',
        'assets/data/lemma_map.json',
        'assets/data/lemma_map.json.enc',
      );
      _lemmaMap = await compute(_parseLemmaMap, lemmaString);
    } catch (e) {
      debugPrint('Error loading lemma map: $e');
    }

    // Discover which curriculum lists exist in bundled assets
    final List<String> foundCurriculums = [];
    for (final key in _allCurriculumKeys) {
      try {
        await rootBundle.loadString('assets/lists/$key.json');
        foundCurriculums.add(key);
      } catch (_) {}
    }
    if (foundCurriculums.isNotEmpty) {
      availableCurriculums = foundCurriculums;
    }
  }

  static List<DictWord> _parseDictWords(String jsonString) {
    final List<dynamic> jsonList = json.decode(jsonString);
    return jsonList
        .map((e) => DictWord.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  static Map<int, int> _parseFrequencyRanks(String jsonString) {
    final List<dynamic> rankList = json.decode(jsonString);
    final Map<int, int> ranks = {};
    for (int i = 0; i < rankList.length; i++) {
      ranks[(rankList[i] as num).toInt()] = i + 1;
    }
    return ranks;
  }

  static Map<String, int> _parseLemmaMap(String jsonString) {
    final Map<String, dynamic> decoded = json.decode(jsonString);
    return decoded.map((k, v) => MapEntry(k.toLowerCase(), (v as num).toInt()));
  }

  static int? getWordRank(int id) => _frequencyRanks[id];

  static DictWord? getWordById(int id) => _wordMap[id];

  static List<DictWord> get allWords => _allWords;

  static Map<String, int> get lemmaMap => _lemmaMap;

  /// Resolves an inflected or elided French token (e.g. `l'eau`, `suis`) to a lemma wordId.
  static int? resolveLemmaId(String token) {
    var clean = token.trim().toLowerCase().replaceAll('’', "'");
    if (clean.isEmpty) return null;

    if (_lemmaMap.containsKey(clean)) {
      return _lemmaMap[clean];
    }

    // Strip common French elision prefixes: l', d', qu', j', n', s', c', m', t'
    final elisionMatch = RegExp(r"^(?:qu|l|d|j|n|s|c|m|t)'(.+)$").firstMatch(clean);
    if (elisionMatch != null) {
      final stem = elisionMatch.group(1)!;
      if (_lemmaMap.containsKey(stem)) {
        return _lemmaMap[stem];
      }
    }

    return null;
  }

  static List<DictWord> getRandomWords(int count, {int? excludeId}) {
    if (_allWords.isEmpty) return [];
    final rand = Random();
    final List<DictWord> results = [];
    int guard = 0;
    while (results.length < count && guard < _allWords.length * 3) {
      guard++;
      final word = _allWords[rand.nextInt(_allWords.length)];
      if (word.id != excludeId && !results.contains(word)) {
        results.add(word);
      }
    }
    return results;
  }

  /// Diacritic-insensitive French search sorted by exact/prefix match and frequency rank.
  static List<DictWord> searchWords(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    final lowerQuery = trimmed.toLowerCase();
    final foldedQuery = foldFrench(trimmed);

    final matches = _allWords.where((w) {
      return w.text.toLowerCase().startsWith(lowerQuery) ||
          w.folded.startsWith(foldedQuery);
    }).toList();

    matches.sort((a, b) {
      final aExact = a.folded == foldedQuery ? 0 : 1;
      final bExact = b.folded == foldedQuery ? 0 : 1;
      if (aExact != bExact) return aExact.compareTo(bExact);
      final rankA = _frequencyRanks[a.id] ?? 999999;
      final rankB = _frequencyRanks[b.id] ?? 999999;
      return rankA.compareTo(rankB);
    });

    // If user typed an inflected verb/noun (e.g. "suis" -> "être"), surface it at top
    final resolvedId = resolveLemmaId(trimmed);
    if (resolvedId != null) {
      final resolvedWord = _wordMap[resolvedId];
      if (resolvedWord != null && !matches.any((m) => m.id == resolvedId)) {
        matches.insert(0, resolvedWord);
      }
    }

    return matches.take(50).toList();
  }

  static Future<List<DictWord>> getCurriculum(String name) async {
    try {
      final jsonString = await rootBundle.loadString('assets/lists/$name.json');
      final Map<String, dynamic> data = json.decode(jsonString);
      final String uwString = data['uw'] ?? '';
      if (uwString.isEmpty) return [];

      final ids = uwString
          .split(',')
          .map((e) => int.tryParse(e) ?? -1)
          .where((e) => e != -1)
          .toList();

      return ids
          .map((id) => _wordMap[id])
          .where((w) => w != null)
          .cast<DictWord>()
          .toList();
    } catch (_) {
      return [];
    }
  }
}
