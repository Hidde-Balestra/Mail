import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/models/app_settings.dart';
import 'package:mail_client/screens/home_screen.dart';
import 'package:mail_client/services/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

void main() {
  late FakeMailService service;
  late FakeStore store;
  final a = account('a');
  const undo = Duration(seconds: 2);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    service = FakeMailService();
    store = FakeStore([a]);
    service.put(a, 'INBOX', [
      message(uid: 1, subject: 'Oude mail', fromName: 'Bob', seen: true),
      message(uid: 2, subject: 'Etentje vrijdag', fromName: 'Anna'),
      message(uid: 3, subject: 'Factuur december', fromName: 'Winkel', fromEmail: 'info@winkel.nl'),
    ]);
  });

  Future<SettingsController> pumpHome(WidgetTester tester, {AppSettings? settings}) async {
    final ctrl = SettingsController(settings ?? const AppSettings());
    await tester.binding.setSurfaceSize(const Size(500, 900));
    await tester.pumpWidget(testApp(
      HomeScreen(store: store, service: service, undoDelay: undo),
      settings: ctrl,
    ));
    await tester.pumpAndSettle();
    return ctrl;
  }

  testWidgets('toont de inbox, met het ingestelde aantal berichten', (tester) async {
    await pumpHome(tester, settings: const AppSettings(fetchCount: 25));
    expect(find.text('Inbox'), findsOneWidget);
    expect(find.text('Etentje vrijdag'), findsOneWidget);
    expect(find.text('Factuur december'), findsOneWidget);
    expect(service.log, contains('fetch imap.a INBOX 25'));
  });

  testWidgets('ster aan- en uitzetten', (tester) async {
    await pumpHome(tester);
    final star = find.byKey(const Key('star_a|INBOX|2'));
    expect(tester.widget<Icon>(star).icon, Icons.star_border);
    await tester.tap(star);
    await tester.pump();
    expect(tester.widget<Icon>(star).icon, Icons.star);
    expect(service.log, contains('flag INBOX 2 true'));
    await tester.tap(star);
    await tester.pump();
    expect(service.log, contains('flag INBOX 2 false'));
  });

  testWidgets('ster wordt teruggedraaid als de server faalt', (tester) async {
    await pumpHome(tester);
    service.failWith = Exception('weg');
    final star = find.byKey(const Key('star_a|INBOX|2'));
    await tester.tap(star);
    await tester.pumpAndSettle();
    expect(tester.widget<Icon>(star).icon, Icons.star_border);
  });

  testWidgets('naar links vegen + ongedaan maken: niets verwijderd', (tester) async {
    await pumpHome(tester);
    await tester.drag(find.text('Etentje vrijdag'), const Offset(-450, 0));
    await tester.pumpAndSettle();
    expect(find.text('Etentje vrijdag'), findsNothing);
    expect(find.text('Verplaatst naar Prullenbak'), findsOneWidget);

    await tester.tap(find.text('Ongedaan maken'));
    await tester.pumpAndSettle();
    expect(find.text('Etentje vrijdag'), findsOneWidget);

    await tester.pump(undo * 2);
    await tester.pumpAndSettle();
    expect(service.log.where((l) => l.startsWith('delete')), isEmpty);
    expect(find.text('Etentje vrijdag'), findsOneWidget);
  });

  testWidgets('naar links vegen zonder ongedaan maken: na de vertraging verwijderd',
      (tester) async {
    await pumpHome(tester);
    await tester.drag(find.text('Etentje vrijdag'), const Offset(-450, 0));
    await tester.pumpAndSettle();
    expect(service.log.where((l) => l.startsWith('delete')), isEmpty);

    await tester.pump(undo + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(service.log, contains('delete imap.a INBOX 2'));
    expect(find.text('Etentje vrijdag'), findsNothing);
    expect(find.text('Ongedaan maken'), findsNothing, reason: 'snackbar moet verdwijnen');
  });

  testWidgets('naar links vegen archiveert als dat is ingesteld', (tester) async {
    await pumpHome(tester, settings: const AppSettings(swipeLeft: SwipeAction.archive));
    await tester.drag(find.text('Factuur december'), const Offset(-450, 0));
    await tester.pumpAndSettle();
    expect(find.text('Gearchiveerd'), findsOneWidget);
    await tester.pump(undo + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(service.log, contains('archive INBOX 3'));
  });

  testWidgets('bevestigen voor verwijderen: annuleren laat het bericht staan', (tester) async {
    await pumpHome(tester, settings: const AppSettings(confirmDelete: true));
    await tester.drag(find.text('Etentje vrijdag'), const Offset(-450, 0));
    await tester.pumpAndSettle();
    expect(find.text('Bericht verwijderen?'), findsOneWidget);
    await tester.tap(find.text('Annuleren'));
    await tester.pumpAndSettle();
    expect(find.text('Etentje vrijdag'), findsOneWidget);
  });

  testWidgets('naar rechts vegen wisselt gelezen/ongelezen, bericht blijft staan',
      (tester) async {
    await pumpHome(tester);
    await tester.drag(find.text('Etentje vrijdag'), const Offset(450, 0));
    await tester.pumpAndSettle();
    expect(service.log, contains('seen INBOX 2 true'));
    expect(find.text('Etentje vrijdag'), findsOneWidget);

    await tester.drag(find.text('Oude mail'), const Offset(450, 0));
    await tester.pumpAndSettle();
    expect(service.log, contains('seen INBOX 1 false'));
  });

  testWidgets('lang indrukken: menu met ongelezen markeren', (tester) async {
    await pumpHome(tester);
    await tester.longPress(find.text('Oude mail'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Markeren als ongelezen'));
    await tester.pumpAndSettle();
    expect(service.log, contains('seen INBOX 1 false'));
  });

  testWidgets('zoeken toont alleen resultaten en kan weer sluiten', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.byTooltip('Zoeken'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('search')), 'factuur');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(service.log, contains('search imap.a INBOX factuur'));
    expect(find.text('Factuur december'), findsOneWidget);
    expect(find.text('Etentje vrijdag'), findsNothing);

    await tester.enterText(find.byKey(const Key('search')), 'bestaatniet');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Geen resultaten voor "bestaatniet"'), findsOneWidget);

    await tester.tap(find.byTooltip('Zoeken sluiten'));
    await tester.pumpAndSettle();
    expect(find.text('Etentje vrijdag'), findsOneWidget);
  });

  testWidgets('alle inboxen: berichten van beide accounts op datum', (tester) async {
    final b = account('b');
    store.accounts.add(b);
    service.put(b, 'INBOX', [
      message(uid: 1, subject: 'Van account B', date: DateTime(2026, 12, 2)),
    ]);
    await pumpHome(tester);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alle inboxen'));
    await tester.pumpAndSettle();

    expect(find.text('Alle inboxen'), findsOneWidget);
    expect(find.textContaining('Van account B'), findsOneWidget);
    expect(find.textContaining('Etentje vrijdag'), findsOneWidget);
    expect(find.textContaining('b@test.nl'), findsOneWidget);
    // Nieuwste (2 dec) bovenaan.
    final yB = tester.getTopLeft(find.textContaining('Van account B')).dy;
    final yA = tester.getTopLeft(find.textContaining('Factuur december')).dy;
    expect(yB, lessThan(yA));
  });

  testWidgets('gesprekken groeperen: één regel met teller, tik toont het gesprek',
      (tester) async {
    service.put(a, 'INBOX', [
      message(uid: 1, subject: 'Etentje', fromName: 'Anna', seen: true),
      message(uid: 2, subject: 'Re: Etentje', fromName: 'Bob'),
      message(uid: 3, subject: 'Iets anders'),
    ]);
    final ctrl = await pumpHome(tester);
    expect(find.text('Etentje'), findsOneWidget);

    await ctrl.update((s) => s.copyWith(groupThreads: true));
    await tester.pumpAndSettle();
    expect(find.text('Etentje'), findsNothing);
    expect(find.text('Re: Etentje'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    await tester.tap(find.text('Re: Etentje'));
    await tester.pumpAndSettle();
    expect(find.text('Anna'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
  });

  testWidgets('verwijderen vanuit het bericht gaat via ongedaan maken', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.text('Etentje vrijdag'));
    await tester.pumpAndSettle();
    expect(service.log, contains('fetchFull INBOX 2'));
    await tester.tap(find.byTooltip('Verwijderen'));
    await tester.pumpAndSettle();
    expect(find.text('Inbox'), findsOneWidget);
    expect(find.text('Etentje vrijdag'), findsNothing);
    await tester.tap(find.text('Ongedaan maken'));
    await tester.pumpAndSettle();
    expect(find.text('Etentje vrijdag'), findsOneWidget);
  });

  testWidgets('instellingen bereikbaar via het menu', (tester) async {
    await pumpHome(tester);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Instellingen'));
    await tester.pumpAndSettle();
    expect(find.text('Gesprekken groeperen'), findsOneWidget);
  });
}
