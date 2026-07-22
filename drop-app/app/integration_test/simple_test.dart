import 'package:flutter_test/flutter_test.dart';
import 'package:app/main.dart';
import 'package:app/src/rust/frb_generated.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter/material.dart';
import 'package:app/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());
  testWidgets('Can call rust function', (WidgetTester tester) async {
    app.main();
    await tester.pumpWidget(const app.DropApp(initialScreen: Scaffold()));
    await tester.pumpAndSettle();
    expect(find.textContaining('Result: `Hello, Tom!`'), findsOneWidget);
  });
}
