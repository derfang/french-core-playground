import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:french_core_playground/services/review_question_service.dart';
import 'package:french_core_playground/widgets/french_accent_bar.dart';
import 'package:french_core_playground/widgets/highlight_text.dart';

void main() {
  group('HighlightText French morphology & elisions', () {
    test('splits French elisions and matches stem to selfWord or learningWords', () {
      final tokensSelf = HighlightText.tokenize("De l'eau fraîche", 'eau', {});
      expect(tokensSelf.any((t) => t.text == "l'" && !t.isSelf), isTrue);
      expect(tokensSelf.any((t) => t.text == 'eau' && t.isSelf), isTrue);

      final tokensLearn = HighlightText.tokenize(
        "C'est une grande maison.",
        'grand',
        {'maison': 158},
      );
      final maisonTok = tokensLearn.firstWhere((t) => t.text == 'maison');
      expect(maisonTok.learningId, 158);
    });

    test('matches -er conjugations and -al/-aux plurals', () {
      expect(HighlightText.isFrenchMatch('parlons', 'parler'), isTrue);
      expect(HighlightText.isFrenchMatch('parlé', 'parler'), isTrue);
      expect(HighlightText.isFrenchMatch('chevaux', 'cheval'), isTrue);
    });
  });

  group('ReviewQuestionService French masking', () {
    test('masks inflected target words cleanly inside French sentences', () {
      final masked = ReviewQuestionService.maskTargetInFrenchSentence(
        'Les maisons peuvent brûler rapidement.',
        'maison',
      );
      expect(masked, 'Les _____ peuvent brûler rapidement.');
    });
  });

  group('FrenchAccentBar widget', () {
    testWidgets('inserts French accented character on tap', (tester) async {
      final ctrl = TextEditingController(text: 'ec');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FrenchAccentBar(controller: ctrl),
          ),
        ),
      );

      await tester.tap(find.text('é'));
      await tester.pump();
      expect(ctrl.text, 'ecé');
      ctrl.dispose();
    });
  });
}
