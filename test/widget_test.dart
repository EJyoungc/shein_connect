import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shein_pro/main.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('SheinProcApp boots and displays splash screen brand identity', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: SheinProcApp(),
      ),
    );

    // Initial splash frame verification
    expect(find.text('SHEIN'), findsOneWidget);
    expect(find.text('CONNECT'), findsOneWidget);
    expect(find.text('Smart SheIn Shopping & Cart Assistant • Malawi'), findsOneWidget);

    // Pump past the 2-second splash navigation timer and flush async auth init
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
  });
}
