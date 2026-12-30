import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' show MimeMessage;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/models/app_settings.dart';
import 'package:mail_client/models/mail_account.dart';
import 'package:mail_client/screens/compose_screen.dart';
import 'package:mail_client/screens/message_screen.dart';
import 'package:mail_client/screens/settings_screen.dart';
import 'package:mail_client/services/compose_logic.dart';
import 'package:mail_client/services/mail_service.dart';
import 'package:mail_client/services/pgp_service.dart';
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

/// Een headerblok + HTML zoals het van de server komt.
MimeMessage raw(List<String> headers, String html) => MimeMessage.parseFromText(
    [...headers, 'MIME-Version: 1.0', 'Content-Type: text/html; charset=utf-8', '', html, '']
        .join('\r\n'))
  ..uid = 5
  ..flags = [];

const _key = PgpKeyInfo(publicKey: 'PUB', fingerprint: 'ABCD', emails: ['x@x.nl']);

class FakePgp extends PgpService {
  bool own;
  final Map<String, PgpKeyInfo> known;
  PgpOpened? Function(MimeMessage m)? onOpen;
  final List<List<String>> encryptedFor = [];
  FakePgp({this.own = true, this.known = const {}, this.onOpen});

  @override
  Future<PgpOwnKey?> ownKey(String accountId) async =>
      own ? const PgpOwnKey(info: _key, privateKey: 'P', passphrase: 'x') : null;
  @override
  Future<Map<String, PgpKeyInfo>> contacts() async => known;
  @override
  Future<PgpOpened?> open(MimeMessage m, MailAccount account) async => onOpen?.call(m);
  @override
  Future<MimeMessage> encrypt(MimeMessage plain, MailAccount account, List<String> to) async {
    encryptedFor.add(to);
    return wrapEncrypted(plain, '-----BEGIN PGP MESSAGE-----\n\nabc\n-----END PGP MESSAGE-----');
  }
}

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
      expect(store.sent, isEmpty, reason: 'met IMAP geen extra lokale kopie');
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

  group('versleuteld opstellen', () {
    final me = account('ik', email: 'ik@test.nl');
    Future<(FakeMailService, FakePgp)> compose(WidgetTester tester,
        {bool encrypted = false, Map<String, PgpKeyInfo> known = const {}}) async {
      final service = FakeMailService();
      final pgp = FakePgp(known: known);
      await pushFromStart(
          tester,
          ComposeScreen(
              account: me, service: service, store: FakeStore([me]), pgp: pgp, encrypted: encrypted));
      await tester.enterText(find.byKey(const Key('field_Aan')), 'anna@x.nl');
      await tester.enterText(find.byKey(const Key('field_Onderwerp')), 'Hoi');
      await tester.enterText(find.byKey(const Key('body')), 'GEHEIM');
      await tester.pumpAndSettle();
      return (service, pgp);
    }

    testWidgets('met sleutel: gaat alleen versleuteld de deur uit', (tester) async {
      final (service, pgp) = await compose(tester, known: {'anna@x.nl': _key});
      await tester.tap(find.byKey(const Key('encrypt')));
      await tester.pumpAndSettle();
      expect(find.textContaining('onderwerp blijft leesbaar'), findsOneWidget);
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(pgp.encryptedFor, [
        ['anna@x.nl']
      ]);
      expect(service.wireMessages.single.renderMessage(), isNot(contains('GEHEIM')));
    });

    testWidgets('zonder sleutel van de ontvanger wordt niets verstuurd', (tester) async {
      final (service, _) = await compose(tester, encrypted: true);
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(find.text('Sleutel ontbreekt'), findsOneWidget);
      expect(service.log, isNot(contains('send')));
    });

    testWidgets('BCC en versleuteling gaan niet samen', (tester) async {
      final (service, _) =
          await compose(tester, encrypted: true, known: {'anna@x.nl': _key});
      await tester.tap(find.byTooltip('CC/BCC'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('field_BCC')), 'stiekem@x.nl');
      await tester.tap(find.byTooltip('Versturen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('BCC kan niet samen'), findsOneWidget);
      expect(service.log, isNot(contains('send')));
    });

    testWidgets('antwoord op versleutelde mail: uitzetten vraagt bevestiging', (tester) async {
      await compose(tester, encrypted: true, known: {'anna@x.nl': _key});
      await tester.tap(find.byKey(const Key('encrypt')));
      await tester.pumpAndSettle();
      expect(find.text('Onversleuteld versturen?'), findsOneWidget);
      await tester.tap(find.text('Annuleren'));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byKey(const Key('encrypt'))).value, isTrue);
    });

    testWidgets('concept van versleuteld bericht wordt versleuteld opgeslagen', (tester) async {
      final (service, pgp) =
          await compose(tester, encrypted: true, known: {'anna@x.nl': _key});
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opslaan'));
      await tester.pumpAndSettle();
      expect(pgp.encryptedFor, [<String>[]]);
      expect(service.savedDrafts.single.renderMessage(), isNot(contains('GEHEIM')));
    });
  });

  group('controles bij het lezen', () {
    final me = account('ik', email: 'ik@test.nl');
    Future<FakeMailService> show(WidgetTester tester, MimeMessage m,
        {PgpService? pgp, Future<void> Function(Uri)? post, AppSettings? settings}) async {
      final service = FakeMailService()..put(me, 'INBOX', [m]);
      await tester.binding.setSurfaceSize(const Size(500, 1200));
      await tester.pumpWidget(testApp(
          MessageScreen(
              account: me,
              folder: MailFolder.inbox,
              folders: standardFolders,
              header: m,
              service: service,
              pgp: pgp ?? FakePgp(),
              oneClickUnsubscribe: post ?? (_) async {}),
          settings: SettingsController(settings ?? const AppSettings())));
      await tester.pumpAndSettle();
      return service;
    }

    testWidgets('vervalste afzender en misleidende link vallen op', (tester) async {
      await show(
          tester,
          raw([
            'Received: from x by imap.ik; Tue, 1 Dec 2026 10:00:00 +0100',
            'Authentication-Results: imap.ik; dmarc=fail header.from=bank.nl',
            'From: Bank <info@bank.nl>',
            'Reply-To: dief@boef.ru',
            'Subject: Let op',
          ], '<a href="https://boef.ru/login">www.bank.nl</a>'));
      expect(find.text('Mogelijk vervalst'), findsOneWidget);
      expect(find.textContaining('Antwoorden gaan naar dief@boef.ru'), findsOneWidget);
      expect(find.textContaining('zegt www.bank.nl, maar hij gaat naar boef.ru'), findsOneWidget);
    });

    testWidgets('afmelden met één tik na bevestiging', (tester) async {
      final posted = <Uri>[];
      await show(
          tester,
          raw([
            'From: Winkel <info@winkel.nl>',
            'Subject: Actie',
            'List-Unsubscribe: <mailto:af@winkel.nl>, <https://winkel.nl/u?id=1&utm_source=x>',
            'List-Unsubscribe-Post: List-Unsubscribe=One-Click',
          ], '<p>Hoi</p>'),
          post: (u) async => posted.add(u));
      await tester.tap(find.text('Afmelden'));
      await tester.pumpAndSettle();
      expect(posted, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, 'Afmelden'));
      await tester.pumpAndSettle();
      expect(posted.single.toString(), 'https://winkel.nl/u?id=1&utm_source=x');
      expect(find.text('Afmelding verstuurd'), findsOneWidget);
    });

    testWidgets('ontsleuteld bericht: tekst zichtbaar, afbeeldingen niet vanzelf geladen',
        (tester) async {
      final inner = raw(['From: Anna <anna@x.nl>', 'Subject: S'],
          '<p>Geheime tekst</p><img src="https://x.nl/a.jpg" alt="A">');
      await show(tester, raw(['From: Anna <anna@x.nl>', 'Subject: S'], 'cijfertekst'),
          settings: const AppSettings(remoteImages: RemoteImagePolicy.always),
          pgp: FakePgp(
              onOpen: (_) =>
                  PgpOpened(inner, encrypted: true, signature: PgpSignature.valid)));
      expect(find.textContaining('Geheime tekst', findRichText: true), findsOneWidget);
      expect(find.text('Versleuteld · handtekening klopt'), findsOneWidget);
      expect(find.text('Afbeeldingen laden'), findsOneWidget);
    });

    testWidgets('niet te openen: uitleg in plaats van onzin', (tester) async {
      await show(tester, raw(['From: Anna <anna@x.nl>', 'Subject: S'], 'cijfertekst'),
          pgp: FakePgp(onOpen: (_) => throw const PgpException('Geen sleutel')));
      expect(find.text('Geen sleutel'), findsOneWidget);
      expect(find.textContaining('cijfertekst', findRichText: true), findsNothing);
    });
  });

  testWidgets('afzender dempen vanuit een bericht', (tester) async {
    final ctrl = SettingsController();
    final me = account('ik', email: 'ik@test.nl');
    final m = message(uid: 5);
    final service = FakeMailService()..put(me, 'INBOX', [m]);
    await tester.pumpWidget(testApp(
      MessageScreen(
          account: me,
          folder: MailFolder.inbox,
          folders: standardFolders,
          header: m,
          service: service,
          notificationsSupported: true),
      settings: ctrl,
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Meer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Geen meldingen van afzender'));
    await tester.pumpAndSettle();
    expect(ctrl.value.mutedSenders, {'afzender@voorbeeld.nl'});
    await tester.tap(find.byTooltip('Meer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Meldingen van afzender aanzetten'));
    await tester.pumpAndSettle();
    expect(ctrl.value.mutedSenders, isEmpty);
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

    testWidgets('accounts en afzenders uitsluiten van meldingen', (tester) async {
      final ctrl = await pumpSettings(tester,
          notifications: true, initial: const AppSettings(notifications: true));
      await tester.tap(find.text('Meldingen per account'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('notify_a')));
      await tester.pumpAndSettle();
      expect(ctrl.value.mutedAccounts, {'a'});
      await tester.tap(find.text('Sluiten'));
      await tester.pumpAndSettle();
      expect(find.text('Uit voor a@test.nl'), findsOneWidget);

      await tester.tap(find.text('Afzenders zonder melding'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('mutedSender')), 'onzin');
      await tester.tap(find.byTooltip('Toevoegen'));
      await tester.pumpAndSettle();
      expect(find.text('Vul een e-mailadres of domein in'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('mutedSender')), 'winkel.nl');
      await tester.tap(find.byTooltip('Toevoegen'));
      await tester.pumpAndSettle();
      expect(find.text('@winkel.nl'), findsOneWidget);
      expect((await SettingsController.read()).mutedSenders, {'@winkel.nl'});
      await tester.tap(find.byTooltip('Verwijderen'));
      await tester.pumpAndSettle();
      expect(ctrl.value.mutedSenders, isEmpty);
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
