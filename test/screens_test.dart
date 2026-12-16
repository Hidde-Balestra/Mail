import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/models/app_settings.dart';
import 'package:mail_client/screens/compose_screen.dart';
import 'package:mail_client/screens/message_screen.dart';
import 'package:mail_client/screens/settings_screen.dart';
import 'package:mail_client/services/compose_logic.dart';
import 'package:mail_client/services/mail_service.dart';
import 'package:mail_client/services/settings_controller.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

/// Opent [screen] vanaf een startpagina, zodat "terug" getest kan worden.
/// Het resultaat van de route komt in [result].
Future<List<Object?>> pushFromStart(WidgetTester tester, Widget screen,
    {SettingsController? settings}) async {
  final result = <Object?>[];
  await tester.binding.setSurfaceSize(const Size(500, 900));
  await tester.pumpWidget(testApp(
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async =>
                result.add(await Navigator.push(context, MaterialPageRoute(builder: (_) => screen))),
            child: const Text('start'),
          ),
        ),
      ),
    ),
    settings: settings,
  ));
  await tester.tap(find.text('start'));
  await tester.pumpAndSettle();
  return result;
}

String fieldText(WidgetTester tester, String key) =>
    tester.widget<EditableText>(find.descendant(
        of: find.byKey(Key(key)), matching: find.byType(EditableText))).controller.text;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ComposeScreen', () {
    final me = account('ik', email: 'ik@test.nl', signature: 'Groet, Ik');

    testWidgets('nieuw bericht bevat de handtekening', (tester) async {
      await pushFromStart(tester, ComposeScreen(account: me, service: FakeMailService()));
      expect(fieldText(tester, 'body'), contains('-- \nGroet, Ik'));
    });

    testWidgets('doorsturen: bijlagen als chips, verwijderbaar, en mee verstuurd',
        (tester) async {
      final service = FakeMailService();
      final store = FakeStore([me]);
      final original = message(
        uid: 9,
        subject: 'Foto\'s',
        attachments: [('a.jpg', 'AAA'), ('b.jpg', 'BBB')],
      );
      await pushFromStart(
          tester,
          ComposeScreen(
              account: me,
              mode: ComposeMode.forward,
              original: original,
              service: service,
              store: store));
      expect(find.text('Doorsturen'), findsOneWidget);
      expect(fieldText(tester, 'field_Onderwerp'), 'Fwd: Foto\'s');
      expect(find.textContaining('a.jpg'), findsOneWidget);
      expect(find.textContaining('b.jpg'), findsOneWidget);

      // Eén bijlage weghalen.
      await tester.tap(find.byTooltip('Bijlage verwijderen').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('a.jpg'), findsNothing);

      await tester.enterText(find.byKey(const Key('field_Aan')), 'vriend@x.nl');
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(service.sentMails.single['to'], ['vriend@x.nl']);
      expect(service.sentMails.single['attachments'], ['b.jpg']);
      expect(service.sentMails.single['replyTo'], isNull,
          reason: 'doorsturen is geen antwoord');
      expect(store.sent.single.subject, 'Fwd: Foto\'s');
    });

    testWidgets('bijlage toevoegen via de bestandskiezer', (tester) async {
      final service = FakeMailService();
      await pushFromStart(
        tester,
        ComposeScreen(
          account: me,
          service: service,
          store: FakeStore([me]),
          pickAttachments: () async =>
              [OutgoingAttachment.fromFile('offerte.pdf', Uint8List(3000))],
        ),
      );
      await tester.tap(find.byTooltip('Bijlage toevoegen'));
      await tester.pumpAndSettle();
      expect(find.text('offerte.pdf (3 kB)'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('field_Aan')), 'klant@x.nl');
      await tester.enterText(find.byKey(const Key('field_Onderwerp')), 'Offerte');
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(service.sentMails.single['attachments'], ['offerte.pdf']);
    });

    testWidgets('allen beantwoorden vult Aan en CC', (tester) async {
      final original = message(uid: 1, to: ['ik@test.nl', 'collega@x.nl'], cc: ['baas@x.nl']);
      await pushFromStart(
          tester,
          ComposeScreen(
              account: me,
              mode: ComposeMode.replyAll,
              original: original,
              service: FakeMailService()));
      expect(find.text('Allen beantwoorden'), findsOneWidget);
      expect(fieldText(tester, 'field_Aan'), 'afzender@voorbeeld.nl, collega@x.nl');
      expect(fieldText(tester, 'field_CC'), 'baas@x.nl');
    });

    testWidgets('terug zonder wijzigingen sluit direct', (tester) async {
      final result = await pushFromStart(
          tester, ComposeScreen(account: me, service: FakeMailService()));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('start'), findsOneWidget);
      expect(result, [null]);
    });

    testWidgets('terug met tekst: als concept opslaan', (tester) async {
      final service = FakeMailService();
      final result = await pushFromStart(
          tester, ComposeScreen(account: me, service: service));
      await tester.enterText(find.byKey(const Key('field_Aan')), 'a@b.nl');
      await tester.enterText(find.byKey(const Key('field_Onderwerp')), 'Halverwege');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Bericht niet verzonden'), findsOneWidget);

      await tester.tap(find.text('Opslaan'));
      await tester.pumpAndSettle();
      expect(service.log, contains('saveDraft replace=null'));
      final draft = service.savedDrafts.single;
      expect(draft.decodeSubject(), 'Halverwege');
      expect(draft.to!.single.email, 'a@b.nl');
      expect(find.text('start'), findsOneWidget);
      expect(result, [true]);
    });

    testWidgets('terug met tekst: verder schrijven en weggooien', (tester) async {
      final service = FakeMailService();
      await pushFromStart(tester, ComposeScreen(account: me, service: service));
      await tester.enterText(find.byKey(const Key('field_Onderwerp')), 'Iets');
      await tester.pump();

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verder schrijven'));
      await tester.pumpAndSettle();
      expect(find.text('Nieuw bericht'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Weggooien'));
      await tester.pumpAndSettle();
      expect(find.text('start'), findsOneWidget);
      expect(service.savedDrafts, isEmpty);
    });

    testWidgets('zonder IMAP kan een concept niet bewaard worden', (tester) async {
      await pushFromStart(tester,
          ComposeScreen(account: account('x', imap: false), service: FakeMailService()));
      await tester.enterText(find.byKey(const Key('field_Onderwerp')), 'Iets');
      await tester.pump();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Opslaan'), findsNothing);
      expect(find.textContaining('geen IMAP'), findsOneWidget);
    });

    testWidgets('concept versturen ruimt het oude concept op', (tester) async {
      final service = FakeMailService();
      final draft = message(uid: 44, subject: 'Concept', to: ['a@b.nl'], text: 'Bijna klaar');
      await pushFromStart(
        tester,
        ComposeScreen(
          account: me,
          mode: ComposeMode.draft,
          original: draft,
          draftPath: 'Drafts',
          draftUid: 44,
          service: service,
          store: FakeStore([me]),
        ),
      );
      expect(fieldText(tester, 'body'), 'Bijna klaar');
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(service.log, containsAllInOrder(['send', 'deleteDraft Drafts 44']));
    });
  });

  group('MessageScreen', () {
    final me = account('ik', email: 'ik@test.nl');

    Future<(FakeMailService, List<Object?>)> open(WidgetTester tester, {
      MailFolder folder = MailFolder.inbox,
      required int uid,
      SettingsController? settings,
      List<String> to = const ['ik@test.nl'],
      List<String> cc = const [],
    }) async {
      final service = FakeMailService();
      final m = message(uid: uid, subject: 'Onderwerp', to: to, cc: cc);
      service.boxes['imap.ik|${folder.encodedPath}'] = [m];
      final result = await pushFromStart(
        tester,
        MessageScreen(
            account: me, folder: folder, folders: standardFolders, header: m, service: service),
        settings: settings,
      );
      return (service, result);
    }

    testWidgets('acties in de balk; allen beantwoorden alleen bij meer ontvangers',
        (tester) async {
      await open(tester, uid: 1);
      expect(find.byTooltip('Beantwoorden'), findsOneWidget);
      expect(find.byTooltip('Doorsturen'), findsOneWidget);
      expect(find.byTooltip('Allen beantwoorden'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await open(tester, uid: 2, to: ['ik@test.nl', 'ander@x.nl']);
      expect(find.byTooltip('Allen beantwoorden'), findsOneWidget);
    });

    testWidgets('ster en markeren als ongelezen', (tester) async {
      final (service, result) = await open(tester, uid: 5);
      await tester.tap(find.byTooltip('Ster toevoegen'));
      await tester.pumpAndSettle();
      expect(service.log, contains('flag INBOX 5 true'));
      expect(find.byTooltip('Ster verwijderen'), findsOneWidget);

      await tester.tap(find.byTooltip('Meer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Markeren als ongelezen'));
      await tester.pumpAndSettle();
      expect(service.log, contains('seen INBOX 5 false'));
      expect(result, [MessageOutcome.changed]);
    });

    testWidgets('archiveren geeft archive terug aan de lijst', (tester) async {
      final (_, result) = await open(tester, uid: 5);
      await tester.tap(find.byTooltip('Meer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archiveren'));
      await tester.pumpAndSettle();
      expect(result, [MessageOutcome.archive]);
    });

    testWidgets('verwijderen uit de Prullenbak vraagt altijd bevestiging', (tester) async {
      final (_, result) =
          await open(tester, uid: 5, folder: folder('Trash', FolderRole.trash));
      await tester.tap(find.byTooltip('Verwijderen'));
      await tester.pumpAndSettle();
      expect(find.text('Definitief verwijderen?'), findsOneWidget);
      await tester.tap(find.text('Verwijderen').last);
      await tester.pumpAndSettle();
      expect(result, [MessageOutcome.delete]);
    });

    testWidgets('concept toont een bewerkknop in plaats van beantwoorden', (tester) async {
      await open(tester, uid: 5, folder: folder('Drafts', FolderRole.drafts));
      expect(find.byTooltip('Concept bewerken'), findsOneWidget);
      expect(find.byTooltip('Beantwoorden'), findsNothing);
      await tester.tap(find.byTooltip('Concept bewerken'));
      await tester.pumpAndSettle();
      expect(find.text('Concept'), findsOneWidget);
    });
  });

  group('SettingsScreen', () {
    setUp(() => PackageInfo.setMockInitialValues(
          appName: 'Mail',
          packageName: 'nl.test',
          version: '1.3.0',
          buildNumber: '10',
          buildSignature: '',
        ));

    Future<SettingsController> pumpSettings(WidgetTester tester,
        {bool notifications = false, AppSettings initial = const AppSettings()}) async {
      final ctrl = SettingsController(initial);
      await tester.binding.setSurfaceSize(const Size(500, 2400));
      await tester.pumpWidget(testApp(
        SettingsScreen(
          store: FakeStore([account('a', signature: 'Groet')]),
          notificationsSupported: notifications,
        ),
        settings: ctrl,
      ));
      await tester.pumpAndSettle();
      return ctrl;
    }

    testWidgets('thema kiezen past de app direct aan', (tester) async {
      final ctrl = await pumpSettings(tester);
      await tester.tap(find.text('Thema'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Donker'));
      await tester.pumpAndSettle();
      expect(ctrl.value.themeMode, ThemeMode.dark);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      // En bewaard:
      expect((await SettingsController.read()).themeMode, ThemeMode.dark);
    });

    testWidgets('accentkleur verandert het kleurenschema', (tester) async {
      final ctrl = await pumpSettings(tester);
      final before = Theme.of(tester.element(find.text('Instellingen'))).colorScheme.primary;
      await tester.tap(find.byKey(Key('accent_${AppSettings.accentChoices[3]}')));
      await tester.pumpAndSettle();
      expect(ctrl.value.accentColor, AppSettings.accentChoices[3]);
      final after = Theme.of(tester.element(find.text('Instellingen'))).colorScheme.primary;
      expect(after, isNot(before));
    });

    testWidgets('schakelaars en keuzes worden opgeslagen', (tester) async {
      final ctrl = await pumpSettings(tester);
      await tester.tap(find.text('Gesprekken groeperen'));
      await tester.tap(find.text('Bevestigen voor verwijderen'));
      await tester.pumpAndSettle();
      expect(ctrl.value.groupThreads, isTrue);
      expect(ctrl.value.confirmDelete, isTrue);

      await tester.tap(find.text('Berichten per map'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('100 berichten'));
      await tester.pumpAndSettle();
      expect(ctrl.value.fetchCount, 100);

      await tester.tap(find.text('Naar links vegen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archiveren'));
      await tester.pumpAndSettle();
      expect(ctrl.value.swipeLeft, SwipeAction.archive);

      await tester.tap(find.text('Externe afbeeldingen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Altijd laden'));
      await tester.pumpAndSettle();
      expect(ctrl.value.remoteImages, RemoteImagePolicy.always);

      final saved = await SettingsController.read();
      expect(saved.fetchCount, 100);
      expect(saved.groupThreads, isTrue);
    });

    testWidgets('vertrouwde afzenders beheren', (tester) async {
      final ctrl = await pumpSettings(tester,
          initial: const AppSettings(trustedSenders: {'nieuws@winkel.nl'}));
      expect(find.textContaining('1 afzender(s)'), findsOneWidget);
      await tester.tap(find.text('Vertrouwde afzenders'));
      await tester.pumpAndSettle();
      expect(find.text('nieuws@winkel.nl'), findsOneWidget);
      await tester.tap(find.byTooltip('Verwijderen'));
      await tester.pumpAndSettle();
      expect(ctrl.value.trustedSenders, isEmpty);
      expect(find.textContaining('Nog geen afzenders'), findsOneWidget);
    });

    testWidgets('meldingen alleen zichtbaar waar ondersteund; versie en accounts',
        (tester) async {
      await pumpSettings(tester);
      expect(find.text('Melding bij nieuwe mail'), findsNothing);
      expect(find.text('Versie 1.3.0 (10)'), findsOneWidget);
      expect(find.textContaining('handtekening ingesteld'), findsOneWidget);

      await pumpSettings(tester, notifications: true);
      expect(find.text('Melding bij nieuwe mail'), findsOneWidget);
    });
  });
}
