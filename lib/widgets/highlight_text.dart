import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../services/database_service.dart';

class HighlightToken {
  final String text;
  final bool isSelf;
  final int? learningId;
  final String? learningText;

  HighlightToken(
    this.text, {
    this.isSelf = false,
    this.learningId,
    this.learningText,
  });
}

/// French morphological & lemma-backed text highlighter.
/// Supports French diacritics/ligatures, elision splitting (l', d', qu', j', n', s', c', m', t'),
/// and inflected verb/noun resolution via `DatabaseService.lemmaMap`.
class HighlightText extends StatefulWidget {
  final String text;
  final String selfWord;
  final Map<String, int> learningWords;
  final TextStyle normalStyle;
  final void Function(int id, String text)? onWordTap;
  final TextAlign textAlign;
  final InlineSpan? leadingSpan;

  const HighlightText({
    super.key,
    required this.text,
    required this.selfWord,
    required this.learningWords,
    required this.normalStyle,
    this.onWordTap,
    this.textAlign = TextAlign.start,
    this.leadingSpan,
  });

  static final RegExp _tokenRegex = RegExp(r"[a-zA-ZÀ-ÿœŒæÆ'’-]+");
  static final RegExp _elisionRegex =
      RegExp(r"^((?:qu|l|d|j|n|s|c|m|t)['’])(.+)$", caseSensitive: false);

  static bool isFrenchMatch(String textWord, String targetWord) {
    final a = textWord.toLowerCase().replaceAll('’', "'");
    final b = targetWord.toLowerCase().replaceAll('’', "'");
    if (b.isEmpty || b.contains(' ')) return false;
    if (a == b) return true;

    // Resolve via bundled Lexique lemma_map if available
    final targetId = DatabaseService.resolveLemmaId(b);
    final textId = DatabaseService.resolveLemmaId(a);
    if (targetId != null && textId != null && targetId == textId) {
      return true;
    }

    // Fallback French morphological suffixes
    const suffixes = [
      's', 'x', 'e', 'es', 'er', 'é', 'ée', 'és', 'ées',
      'ant', 'ais', 'ait', 'aient', 'ons', 'ez', 'ent', 'ment',
    ];
    for (final s in suffixes) {
      if (a == b + s || b == a + s) return true;
    }

    // -er verb stem matching (parler -> parle, parlons, parlé)
    if (b.endsWith('er') && b.length > 3) {
      final stem = b.substring(0, b.length - 2);
      const verbEndings = [
        'e', 'es', 'ons', 'ez', 'ent', 'ais', 'ait', 'aient',
        'ant', 'é', 'ée', 'és', 'ées', 'ai', 'as', 'a', 'erons', 'erez', 'eront',
      ];
      for (final end in verbEndings) {
        if (a == stem + end) return true;
      }
    }

    // -al -> -aux (cheval -> chevaux)
    if (b.endsWith('al') && b.length > 2) {
      if (a == '${b.substring(0, b.length - 2)}aux') return true;
    }
    if (a.endsWith('al') && a.length > 2) {
      if (b == '${a.substring(0, a.length - 2)}aux') return true;
    }

    return false;
  }

  static List<String> _frenchCandidates(String lowerWord) {
    final Set<String> candidates = {lowerWord};

    // Check lemma map first
    final mappedId = DatabaseService.resolveLemmaId(lowerWord);
    if (mappedId != null) {
      final lemmaWord = DatabaseService.getWordById(mappedId);
      if (lemmaWord != null) {
        candidates.add(lemmaWord.text.toLowerCase());
      }
    }

    // Strip common plural / feminine / verb endings as fallback
    if (lowerWord.endsWith('s') && lowerWord.length > 2) {
      candidates.add(lowerWord.substring(0, lowerWord.length - 1));
    }
    if (lowerWord.endsWith('x') && lowerWord.length > 2) {
      candidates.add(lowerWord.substring(0, lowerWord.length - 1));
    }
    if (lowerWord.endsWith('aux') && lowerWord.length > 4) {
      candidates.add('${lowerWord.substring(0, lowerWord.length - 3)}al');
    }
    if (lowerWord.endsWith('e') && lowerWord.length > 3) {
      candidates.add(lowerWord.substring(0, lowerWord.length - 1));
    }
    if (lowerWord.endsWith('es') && lowerWord.length > 4) {
      candidates.add(lowerWord.substring(0, lowerWord.length - 2));
    }
    if (lowerWord.endsWith('é') && lowerWord.length > 3) {
      candidates.add('${lowerWord.substring(0, lowerWord.length - 1)}er');
    }

    return candidates.toList();
  }

  static List<HighlightToken> tokenize(
    String text,
    String selfWord,
    Map<String, int> learningWords,
  ) {
    final List<HighlightToken> tokens = [];

    void processWordPiece(String piece) {
      final lower = piece.toLowerCase();
      if (isFrenchMatch(lower, selfWord)) {
        tokens.add(HighlightToken(piece, isSelf: true));
        return;
      }

      int? matchedId;
      String? matchedText;
      for (final cand in _frenchCandidates(lower)) {
        if (learningWords.containsKey(cand)) {
          matchedId = learningWords[cand];
          matchedText = cand;
          break;
        }
      }

      if (matchedId != null) {
        tokens.add(
          HighlightToken(
            piece,
            learningId: matchedId,
            learningText: matchedText,
          ),
        );
      } else {
        tokens.add(HighlightToken(piece));
      }
    }

    text.splitMapJoin(
      _tokenRegex,
      onMatch: (Match m) {
        final raw = m.group(0)!;
        final elision = _elisionRegex.firstMatch(raw);
        if (elision != null) {
          final prefix = elision.group(1)!;
          final stem = elision.group(2)!;
          processWordPiece(prefix);
          processWordPiece(stem);
        } else {
          processWordPiece(raw);
        }
        return '';
      },
      onNonMatch: (String nonMatch) {
        if (nonMatch.isNotEmpty) {
          tokens.add(HighlightToken(nonMatch));
        }
        return '';
      },
    );

    return tokens;
  }

  static List<TextSpan> buildSpans({
    required String text,
    required String selfWord,
    required Map<String, int> learningWords,
    required TextStyle normalStyle,
    void Function(int id, String text)? onWordTap,
    Color selfColor = Colors.yellowAccent,
    Color learningColor = Colors.cyanAccent,
  }) {
    final tokens = tokenize(text, selfWord, learningWords);
    final highlightSelfStyle = normalStyle.copyWith(
      color: selfColor,
      fontWeight: FontWeight.bold,
    );
    final highlightLearningStyle = normalStyle.copyWith(
      color: learningColor,
      fontWeight: FontWeight.bold,
    );

    return tokens.map((t) {
      if (t.isSelf) {
        return TextSpan(text: t.text, style: highlightSelfStyle);
      } else if (t.learningId != null) {
        return TextSpan(
          text: t.text,
          style: highlightLearningStyle,
          recognizer: onWordTap != null
              ? (TapGestureRecognizer()
                ..onTap = () => onWordTap(t.learningId!, t.learningText!))
              : null,
        );
      } else {
        return TextSpan(text: t.text, style: normalStyle);
      }
    }).toList();
  }

  @override
  State<HighlightText> createState() => _HighlightTextState();
}

class _HighlightTextState extends State<HighlightText> {
  List<TextSpan>? _spans;

  @override
  void initState() {
    super.initState();
    _computeSpans();
  }

  @override
  void didUpdateWidget(HighlightText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.selfWord != oldWidget.selfWord ||
        widget.learningWords != oldWidget.learningWords ||
        widget.normalStyle != oldWidget.normalStyle) {
      _computeSpans();
    }
  }

  void _computeSpans() {
    _spans = HighlightText.buildSpans(
      text: widget.text,
      selfWord: widget.selfWord,
      learningWords: widget.learningWords,
      normalStyle: widget.normalStyle,
      onWordTap: widget.onWordTap,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_spans == null) {
      return Text(
        widget.text,
        style: widget.normalStyle,
        textAlign: widget.textAlign,
      );
    }
    return RichText(
      textAlign: widget.textAlign,
      text: TextSpan(
        children: [
          if (widget.leadingSpan != null) widget.leadingSpan!,
          ..._spans!,
        ],
      ),
    );
  }
}
