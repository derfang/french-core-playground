import 'package:flutter_test/flutter_test.dart';
import 'package:french_core_playground/main.dart';

void main() {
  testWidgets('FrenchCoreApp renders splash screen', (WidgetTester tester) async {
    await tester.pumpWidget(const FrenchCoreApp());
    expect(find.text('French Core Playground'), findsOneWidget);
  });
}
