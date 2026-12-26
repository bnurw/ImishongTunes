import 'package:Bloomee/l10n/app_localizations.dart';
import 'package:Bloomee/screens/screen/login_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('login first interface: logo, Google, guest completes gate',
      (tester) async {
    var completions = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: LoginScreen(onComplete: () => completions++),
      ),
    );
    // Arcs animation repeats forever: pump frames, never pumpAndSettle.
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Imishong Tunes'), findsOneWidget);
    expect(find.text('Built for Music. Made for You.'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Continue as Guest'), findsOneWidget);
    expect(completions, 0);

    await tester.tap(find.text('Continue as Guest'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(completions, 1);

    await tester.pumpWidget(const SizedBox());
  });
}
