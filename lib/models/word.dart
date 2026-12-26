class WordTip {
  final String title;
  final String description;
  final String example;
  String? imageUrl;

  WordTip({
    required this.title,
    required this.description,
    required this.example,
    this.imageUrl,
  });

  factory WordTip.fromString(String data) {
    final parts = data.split('|');
    return WordTip(
      title: parts.isNotEmpty ? parts[0] : '',
      description: parts.length > 1 ? parts[1] : '',
      example: parts.length > 2 ? parts[2] : '',
    );
  }
}

class WordSense {
  final String id;
  final String de;
  final String ex;
  final String ty;
  final String sy;
  final String op;
  final List<WordTip> tips;
  String? imageUrl;
  List<String> imageUrls;

  WordSense({
    required this.id,
    required this.de,
    required this.ex,
    required this.ty,
    this.sy = '',
    this.op = '',
    this.tips = const [],
    this.imageUrl,
    List<String>? imageUrls,
  }) : imageUrls = imageUrls != null
            ? List<String>.from(imageUrls)
            : (imageUrl != null && imageUrl.trim().isNotEmpty
                ? [imageUrl.trim()]
                : []);

  factory WordSense.fromJson(Map<String, dynamic> json) {
    List<WordTip> parsedTips = [];
    if (json['tp'] != null && json['tp'].toString().trim().isNotEmpty) {
      final tpStr = json['tp'].toString();
      parsedTips = tpStr
          .split('\r\n')
          .where((s) => s.trim().isNotEmpty)
          .map((s) => WordTip.fromString(s))
          .toList();
    }

    return WordSense(
      id: json['id']?.toString() ?? '',
      de: json['de']?.toString() ?? '',
      ex: json['ex']?.toString() ?? '',
      ty: json['ty']?.toString() ?? '',
      sy: _cleanWords(json['sy']),
      op: _cleanWords(json['op']),
      tips: parsedTips,
    );
  }

  static String _cleanWords(dynamic value) {
    if (value == null) return '';
    final str = value.toString().trim();
    if (str.isEmpty) return '';
    const invalid = {'none', 'null', 'n/a', 'na', 'nil', 'no', '-'};
    final parts = str
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && !invalid.contains(e.toLowerCase()))
        .toList();
    return parts.join(', ');
  }
}

class WordPhrase {
  final String doText;
  final String de;
  final String ex;
  final String ty;

  WordPhrase({
    required this.doText,
    required this.de,
    required this.ex,
    required this.ty,
  });

  factory WordPhrase.fromJson(Map<String, dynamic> json) {
    return WordPhrase(
      doText: json['do']?.toString() ?? json['txt']?.toString() ?? '',
      de: json['de']?.toString() ?? '',
      ex: json['ex']?.toString() ?? '',
      ty: json['ty']?.toString() ?? '',
    );
  }
}

class SubtitleSegment {
  final int startMs;
  final int endMs;
  final String text;

  SubtitleSegment({
    required this.startMs,
    required this.endMs,
    required this.text,
  });
}

class WordVideo {
  final String title;
  final String subtitles;
  final String youtubeId;
  final int startTimeMs;
  final List<SubtitleSegment> segments;

  WordVideo({
    required this.title,
    required this.subtitles,
    required this.youtubeId,
    required this.startTimeMs,
    this.segments = const [],
  });

  factory WordVideo.fromString(String data) {
    final parts = data.split('|');
    if (parts.length >= 5) {
      final times = parts[4].split('-');
      final start = times.isNotEmpty ? int.tryParse(times[0]) ?? 0 : 0;

      final rawSubtitles = parts[2];
      final List<SubtitleSegment> segmentList = [];

      final chunks = rawSubtitles.split('■');
      for (final chunk in chunks) {
        final t = chunk.trim();
        if (t.isEmpty) continue;

        final segParts = t.split('╣');
        if (segParts.length >= 2) {
          final range = segParts[0].split('-');
          final segStart = range.isNotEmpty ? int.tryParse(range[0]) ?? 0 : 0;
          final segEnd = range.length > 1 ? int.tryParse(range[1]) ?? 0 : 0;
          final segText = segParts
              .sublist(1)
              .join('╣')
              .replaceAll(RegExp(r'\d+-\d+[╣\|-]*\s*'), '')
              .trim();
          if (segText.isNotEmpty) {
            segmentList.add(
              SubtitleSegment(startMs: segStart, endMs: segEnd, text: segText),
            );
          }
        } else {
          final cleaned =
              t.replaceAll(RegExp(r'\d+-\d+[╣\|-]*\s*'), '').trim();
          if (cleaned.isNotEmpty) {
            segmentList.add(
              SubtitleSegment(startMs: 0, endMs: 0, text: cleaned),
            );
          }
        }
      }

      final cleanedSubtitles = rawSubtitles
          .replaceAll('■', ' ')
          .replaceAll(RegExp(r'\d+-\d+[╣\|-]*\s*'), '')
          .trim();

      return WordVideo(
        title: parts[1],
        subtitles: cleanedSubtitles,
        youtubeId: parts[3],
        startTimeMs: start,
        segments: segmentList,
      );
    }
    return WordVideo(
      title: 'Vidéo',
      subtitles: '',
      youtubeId: '',
      startTimeMs: 0,
      segments: const [],
    );
  }
}

class WordQuote {
  final String authorName;
  final String authorRole;
  final String text;
  String? imageUrl;

  WordQuote({
    required this.authorName,
    required this.authorRole,
    required this.text,
    this.imageUrl,
  });

  factory WordQuote.fromString(String data) {
    final parts = data.split('|');
    if (parts.length >= 5) {
      return WordQuote(
        authorName: parts[2],
        authorRole: parts[3],
        text: parts.sublist(4).join('|'),
      );
    }
    return WordQuote(authorName: 'Inconnu', authorRole: '', text: data);
  }
}

class WordComparison {
  final String word;
  final String text;

  WordComparison({required this.word, required this.text});

  factory WordComparison.fromString(String data) {
    final parts = data.split('|');
    if (parts.length >= 2) {
      return WordComparison(
        word: parts[0],
        text: parts.sublist(1).join('|'),
      );
    }
    return WordComparison(word: data, text: '');
  }
}

class AudioSentence {
  final int id;
  final String text;
  final String audioUrl;
  final String speaker;

  AudioSentence({
    required this.id,
    required this.text,
    required this.audioUrl,
    this.speaker = '',
  });

  factory AudioSentence.fromJson(Map<String, dynamic> json) {
    return AudioSentence(
      id: (json['id'] as num?)?.toInt() ?? 0,
      text: json['text']?.toString() ?? '',
      audioUrl: json['audioUrl']?.toString() ?? '',
      speaker: json['speaker']?.toString() ?? '',
    );
  }
}

class WordData {
  final int wordId;
  final String word;
  final String badge;
  final String ipa;
  final List<WordSense> senses;
  List<WordQuote> quotes;
  final List<WordVideo> videos;
  final List<AudioSentence> audioSentences;
  final List<WordComparison> comparisons;
  String? imageUrl;

  final String usage;
  final List<String> wisdom;
  final List<String> facts;
  final List<String> collocations;
  final String misspellings;
  final List<WordPhrase> phrases;
  final List<WordPhrase> compounds;
  final List<String> galleryImages;
  final String englishMeaning;

  WordData({
    required this.wordId,
    this.word = '',
    this.badge = '',
    this.ipa = '',
    required this.senses,
    required this.quotes,
    required this.videos,
    this.audioSentences = const [],
    required this.comparisons,
    required this.usage,
    required this.wisdom,
    required this.facts,
    required this.collocations,
    required this.misspellings,
    required this.phrases,
    required this.compounds,
    this.imageUrl,
    this.galleryImages = const [],
    this.englishMeaning = '',
  });

  /// Returns true if [url] points to a generated fallback concept card PNG.
  static bool isConceptCardUrl(String url) {
    try {
      final parsed = Uri.parse(url.trim());
      if (parsed.pathSegments.isEmpty) return false;
      final seg = parsed.pathSegments.last.toLowerCase();
      return seg.startsWith('concept_') || seg.contains('_concept_');
    } catch (_) {
      return false;
    }
  }

  static String senseOverrideKey(int wordId, String senseId) =>
      '$wordId:$senseId';

  /// Returns deduplicated image URLs attached to [senseIndex], honoring
  /// manual user [senseOverrides] (keyed by `"$wordId:$senseId"`).
  /// URLs explicitly reassigned to a different sense of this word are excluded
  /// from their old automatic sense.
  List<String> imagesForSense(
    int senseIndex, {
    Map<String, String> senseOverrides = const {},
  }) {
    if (senseIndex < 0 || senseIndex >= senses.length) return const [];
    final sense = senses[senseIndex];
    final selfKey = senseOverrideKey(wordId, sense.id);
    final prefix = '$wordId:';

    final assignedToOther = <String>{};
    senseOverrides.forEach((key, value) {
      if (key.startsWith(prefix) && key != selfKey) {
        final clean = value.trim();
        if (clean.isNotEmpty) assignedToOther.add(clean);
      }
    });

    final hasRealPhoto = allImageUrls.any((u) => !isConceptCardUrl(u));
    final seen = <String>{};
    final out = <String>[];

    void addCandidate(String? raw) {
      final clean = raw?.trim();
      if (clean == null || clean.isEmpty) return;
      if (hasRealPhoto && isConceptCardUrl(clean)) return;
      if (seen.add(clean)) out.add(clean);
    }

    final overrideUrl = senseOverrides[selfKey];
    if (overrideUrl != null && overrideUrl.trim().isNotEmpty) {
      addCandidate(overrideUrl);
    }

    for (final u in sense.imageUrls) {
      final clean = u.trim();
      if (clean.isNotEmpty && !assignedToOther.contains(clean)) {
        addCandidate(clean);
      }
    }
    if (sense.imageUrl != null &&
        !assignedToOther.contains(sense.imageUrl!.trim())) {
      addCandidate(sense.imageUrl);
    }

    return out;
  }

  /// Returns the 0-based sense index linked to [url] (manual override first,
  /// then automatic per-sense attachment), or `null` if it is a general photo.
  int? senseIndexForImage(
    String url, {
    Map<String, String> senseOverrides = const {},
  }) {
    final clean = url.trim();
    if (clean.isEmpty) return null;

    for (int i = 0; i < senses.length; i++) {
      final key = senseOverrideKey(wordId, senses[i].id);
      if (senseOverrides[key]?.trim() == clean) {
        return i;
      }
    }

    for (int i = 0; i < senses.length; i++) {
      if (imagesForSense(i, senseOverrides: senseOverrides).contains(clean)) {
        return i;
      }
    }

    return null;
  }

  /// Deduplicated ordered list of all image URLs available for this word.
  /// Hides generated fallback concept cards whenever at least 1 real photo exists.
  List<String> get allImageUrls {
    final seen = <String>{};
    final out = <String>[];
    void addIfValid(String? url) {
      final clean = url?.trim();
      if (clean != null && clean.isNotEmpty && seen.add(clean)) {
        out.add(clean);
      }
    }

    addIfValid(imageUrl);
    for (final g in galleryImages) {
      addIfValid(g);
    }
    for (final sense in senses) {
      for (final u in sense.imageUrls) {
        addIfValid(u);
      }
      addIfValid(sense.imageUrl);
      for (final tip in sense.tips) {
        addIfValid(tip.imageUrl);
      }
    }
    final realPhotos = out.where((u) => !isConceptCardUrl(u)).toList();
    return realPhotos.isNotEmpty ? realPhotos : out;
  }

  factory WordData.fromJson(int wordId, Map<String, dynamic> json) {
    List<WordSense> senseList = [];
    if (json['Senses'] is List) {
      for (final item in (json['Senses'] as List)) {
        if (item is Map) {
          senseList.add(WordSense.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }

    List<WordQuote> quoteList = [];
    if (json['Quotes'] is List) {
      for (final item in (json['Quotes'] as List)) {
        if (item != null && item.toString().trim().isNotEmpty) {
          quoteList.add(WordQuote.fromString(item.toString()));
        }
      }
    }

    if (json['ZannQuotes'] is List) {
      for (final zq in (json['ZannQuotes'] as List)) {
        if (zq is! Map) continue;
        final zqMap = Map<String, dynamic>.from(zq);
        final text = zqMap['Text']?.toString() ?? '';
        final imageSrc = zqMap['ImageSrc']?.toString() ?? '';
        if (imageSrc.isNotEmpty) {
          for (final q in quoteList) {
            if (text.contains(q.text) ||
                q.text.contains(text) ||
                q.authorName == zqMap['Name']?.toString()) {
              q.imageUrl = imageSrc;
              break;
            }
          }
        }
      }
    }

    List<WordVideo> videoList = [];
    if (json['Videos'] is List) {
      for (final item in (json['Videos'] as List)) {
        if (item != null) {
          final v = WordVideo.fromString(item.toString());
          if (v.youtubeId.isNotEmpty) {
            videoList.add(v);
          }
        }
      }
    }

    List<AudioSentence> audioList = [];
    if (json['AudioSentences'] is List) {
      for (final item in (json['AudioSentences'] as List)) {
        if (item is Map) {
          final a = AudioSentence.fromJson(Map<String, dynamic>.from(item));
          if (a.text.isNotEmpty && a.audioUrl.isNotEmpty) {
            audioList.add(a);
          }
        }
      }
    }

    List<WordComparison> comparisonList = [];
    if (json['Comparisons'] is List) {
      for (final item in (json['Comparisons'] as List)) {
        if (item != null && item.toString().trim().isNotEmpty) {
          comparisonList.add(WordComparison.fromString(item.toString()));
        }
      }
    }

    List<String> parseStringList(String key) {
      final raw = json[key];
      if (raw is List) {
        return raw
            .where((e) => e != null && e.toString().trim().isNotEmpty)
            .map((e) => e.toString())
            .toList();
      }
      return [];
    }

    List<WordPhrase> parsePhraseList(String key) {
      final raw = json[key];
      if (raw is List) {
        final out = <WordPhrase>[];
        for (final item in raw) {
          if (item is Map) {
            out.add(WordPhrase.fromJson(Map<String, dynamic>.from(item)));
          }
        }
        return out;
      }
      return [];
    }

    final rawZannSenses = json['ZannSenses'];
    final List<Map<String, dynamic>> zannSenses = [];
    if (rawZannSenses is List) {
      for (final item in rawZannSenses) {
        if (item is Map) {
          zannSenses.add(Map<String, dynamic>.from(item));
        }
      }
    }

    String? mainImageUrl = json['ZannWordImage']?.toString();
    if (mainImageUrl != null && mainImageUrl.trim().isEmpty) {
      mainImageUrl = null;
    }

    if (zannSenses.isNotEmpty) {
      if (mainImageUrl == null || mainImageUrl.isEmpty) {
        final firstSrc = zannSenses.first['ImageSrc']?.toString();
        if (firstSrc != null && firstSrc.trim().isNotEmpty) {
          mainImageUrl = firstSrc;
        }
      }

      for (final sense in senseList) {
        final zSenseList =
            zannSenses.where((s) => s['id']?.toString() == sense.id).toList();
        if (zSenseList.isNotEmpty) {
          final zSense = zSenseList.first;
          final parsedUrls = <String>[];
          final seenUrls = <String>{};
          void addSenseUrl(dynamic raw) {
            final clean = raw?.toString().trim() ?? '';
            if (clean.isNotEmpty && seenUrls.add(clean)) {
              parsedUrls.add(clean);
            }
          }

          if (zSense['ImageUrls'] is List) {
            for (final item in (zSense['ImageUrls'] as List)) {
              addSenseUrl(item);
            }
          }
          addSenseUrl(zSense['ImageSrc']);

          if (parsedUrls.isNotEmpty) {
            sense.imageUrls = parsedUrls;
            sense.imageUrl = parsedUrls.first;
          }

          final zTips = zSense['Tips'];
          if (zTips is List) {
            for (int i = 0; i < sense.tips.length && i < zTips.length; i++) {
              final tipItem = zTips[i];
              if (tipItem is Map) {
                final tipImg = tipItem['imageUrl']?.toString();
                if (tipImg != null && tipImg.trim().isNotEmpty) {
                  sense.tips[i].imageUrl = tipImg;
                }
              }
            }
          }
        }
      }
    }

    final gallery = parseStringList('GalleryImages');
    if (mainImageUrl == null && gallery.isNotEmpty) {
      mainImageUrl = gallery.first;
    }

    // Filter out generated fallback concept cards from individual senses when
    // the word has at least 1 real photo anywhere in its media payload.
    final hasAnyRealPhoto =
        (mainImageUrl != null && !isConceptCardUrl(mainImageUrl)) ||
        gallery.any((u) => !isConceptCardUrl(u)) ||
        senseList.any((s) => s.imageUrls.any((u) => !isConceptCardUrl(u))) ||
        senseList.any((s) => s.tips.any(
            (t) => t.imageUrl != null && !isConceptCardUrl(t.imageUrl!)));

    if (hasAnyRealPhoto) {
      for (final sense in senseList) {
        final realSenseImgs =
            sense.imageUrls.where((u) => !isConceptCardUrl(u)).toList();
        sense.imageUrls = realSenseImgs;
        sense.imageUrl = realSenseImgs.isNotEmpty ? realSenseImgs.first : null;
      }
    }

    return WordData(
      wordId: wordId,
      word: json['Word']?.toString() ?? '',
      badge: json['Badge']?.toString() ?? '',
      ipa: json['Ipa']?.toString() ?? '',
      senses: senseList,
      quotes: quoteList,
      videos: videoList,
      audioSentences: audioList,
      comparisons: comparisonList,
      usage: json['Usage']?.toString() ?? '',
      wisdom: parseStringList('Wisdom'),
      facts: parseStringList('Facts'),
      collocations: parseStringList('Collocations'),
      misspellings: json['Misspellings']?.toString() ?? '',
      phrases: parsePhraseList('Phrases'),
      compounds: parsePhraseList('Compounds'),
      imageUrl: mainImageUrl,
      galleryImages: gallery,
      englishMeaning: json['EnglishMeaning']?.toString().trim() ?? '',
    );
  }
}
