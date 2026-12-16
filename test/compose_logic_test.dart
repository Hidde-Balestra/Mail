import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/models/mail_account.dart';
import 'package:mail_client/services/compose_logic.dart';

import 'helpers/fakes.dart';

void main() {
  final me = account('ik', email: 'ik@test.nl', signature: 'Groet,\nIk');

  group('prepareCompose', () {
    test('nieuw bericht krijgt alleen de handtekening', () {
      final d = prepareCompose(mode: ComposeMode.compose, account: me);
      expect(d.to, isEmpty);
      expect(d.body, '\n\n-- \nGroet,\nIk');
    });

    test('zonder handtekening blijft de tekst leeg', () {
      final d = prepareCompose(mode: ComposeMode.compose, account: account('x'));
      expect(d.body, '');
    });

    test('mailto vult de ontvanger in', () {
      final d = prepareCompose(
          mode: ComposeMode.compose, account: me, initialTo: 'info@winkel.nl');
      expect(d.to, ['info@winkel.nl']);
    });

    test('beantwoorden: afzender, Re:, handtekening boven het citaat', () {
      final m = message(uid: 1, subject: 'Vraag', text: 'Regel 1\nRegel 2');
      final d = prepareCompose(mode: ComposeMode.reply, account: me, original: m);
      expect(d.to, ['afzender@voorbeeld.nl']);
      expect(d.cc, isEmpty);
      expect(d.subject, 'Re: Vraag');
      expect(d.body, startsWith('\n\n-- \nGroet,\nIk\n\n'));
      expect(d.body, contains('schreef:\n> Regel 1\n> Regel 2'));
    });

    test('beantwoorden voegt geen tweede Re: toe', () {
      final m = message(uid: 1, subject: 'Re: Vraag');
      final d = prepareCompose(mode: ComposeMode.reply, account: me, original: m);
      expect(d.subject, 'Re: Vraag');
    });

    test('allen beantwoorden: zonder mezelf en zonder dubbelen', () {
      final m = message(
        uid: 1,
        to: ['ik@test.nl', 'collega@werk.nl', 'AFZENDER@voorbeeld.nl'],
        cc: ['IK@test.nl', 'baas@werk.nl', 'collega@werk.nl'],
      );
      final d = prepareCompose(mode: ComposeMode.replyAll, account: me, original: m);
      expect(d.to, ['afzender@voorbeeld.nl', 'collega@werk.nl']);
      expect(d.cc, ['baas@werk.nl']);
    });

    test('doorsturen: Fwd:, kop met originele gegevens en bijlagen mee', () {
      final m = message(
        uid: 1,
        subject: 'Factuur',
        text: 'Zie bijlage',
        attachments: [('factuur.pdf', '%PDF-1.4 test'), ('foto.jpg', 'JPEGDATA')],
      );
      final d = prepareCompose(mode: ComposeMode.forward, account: me, original: m);
      expect(d.to, isEmpty);
      expect(d.subject, 'Fwd: Factuur');
      expect(d.body, contains('---------- Doorgestuurd bericht ----------'));
      expect(d.body, contains('Onderwerp: Factuur'));
      expect(d.body, contains('Zie bijlage'));
      expect(d.attachments.map((a) => a.name), ['factuur.pdf', 'foto.jpg']);
      expect(String.fromCharCodes(d.attachments.first.data), '%PDF-1.4 test');
      expect(d.attachments.first.mediaType.sub, MediaSubtype.applicationPdf);
    });

    test('concept: alle velden en bijlagen terug, zonder extra handtekening', () {
      final draft = buildOutgoing(
        account: me,
        to: ['a@b.nl'],
        cc: ['c@d.nl'],
        bcc: ['geheim@e.nl'],
        subject: 'Half af',
        body: 'Nog afmaken',
        attachments: [OutgoingAttachment.fromFile('notitie.txt', Uint8List.fromList([65, 66]))],
        isDraft: true,
      );
      final parsed = MimeMessage.parseFromText(draft.renderMessage());
      final d = prepareCompose(mode: ComposeMode.draft, account: me, original: parsed);
      expect(d.to, ['a@b.nl']);
      expect(d.cc, ['c@d.nl']);
      expect(d.bcc, ['geheim@e.nl']);
      expect(d.subject, 'Half af');
      expect(d.body, 'Nog afmaken');
      expect(d.attachments.single.name, 'notitie.txt');
    });

    test('HTML-only mail wordt als tekst geciteerd', () {
      final b = MessageBuilder()
        ..from = [MailAddress('A', 'a@a.nl')]
        ..subject = 'Nieuws';
      b.addTextHtml('<p>Hallo <b>wereld</b></p>');
      final m = MimeMessage.parseFromText(b.buildMimeMessage().renderMessage());
      final d = prepareCompose(mode: ComposeMode.reply, account: account('x'), original: m);
      expect(d.body, contains('> Hallo wereld'));
    });
  });

  group('buildOutgoing', () {
    test('zonder bijlagen: platte tekst, geen Bcc-header', () {
      final m = buildOutgoing(
        account: me,
        to: ['a@b.nl'],
        bcc: ['geheim@e.nl'],
        subject: 'Hoi',
        body: 'Tekst',
      );
      final raw = m.renderMessage();
      expect(raw, isNot(contains('geheim@e.nl')));
      expect(m.mediaType.sub, MediaSubtype.textPlain);
      expect(m.decodeTextPlainPart()?.trim(), 'Tekst');
      expect(m.from!.single.personalName, 'Gebruiker ik');
    });

    test('met bijlagen: multipart/mixed met tekst en bestanden', () {
      final m = buildOutgoing(
        account: me,
        to: ['a@b.nl'],
        subject: 'Met bijlage',
        body: 'Zie bijlage',
        attachments: [
          OutgoingAttachment.fromFile('rapport.pdf', Uint8List.fromList([1, 2, 3])),
        ],
      );
      final parsed = MimeMessage.parseFromText(m.renderMessage());
      expect(parsed.mediaType.sub, MediaSubtype.multipartMixed);
      expect(parsed.decodeTextPlainPart()?.trim(), 'Zie bijlage');
      final info = parsed.findContentInfo().single;
      expect(info.fileName, 'rapport.pdf');
      expect(parsed.getPart(info.fetchId)!.decodeContentBinary(), [1, 2, 3]);
    });

    test('concept bewaart Bcc wel', () {
      final m = buildOutgoing(
        account: me,
        to: ['a@b.nl'],
        bcc: ['geheim@e.nl'],
        subject: 'Concept',
        body: '',
        isDraft: true,
      );
      expect(m.renderMessage(), contains('geheim@e.nl'));
    });

    test('antwoord krijgt In-Reply-To van het origineel', () {
      final original = message(uid: 1);
      final id = original.getHeaderValue('message-id');
      final m = buildOutgoing(
          account: me, to: ['a@b.nl'], subject: 'Re: x', body: 'ok', inReplyTo: original);
      expect(id, isNotNull);
      expect(m.getHeaderValue('in-reply-to'), id);
    });
  });

  test('formatSize', () {
    expect(formatSize(500), '500 B');
    expect(formatSize(2048), '2 kB');
    expect(formatSize(1536 * 1024), '1,5 MB');
  });

  test('signatureBlock', () {
    expect(signatureBlock('  '), '');
    expect(signatureBlock('Jan\n'), '-- \nJan');
  });

  test('MailAccount bewaart de handtekening in JSON', () {
    final a = account('x', signature: 'Groet');
    final back = MailAccount.fromJson(a.toJson());
    expect(back.signature, 'Groet');
    // Oude opgeslagen accounts (zonder veld) blijven werken.
    final old = a.toJson()..remove('signature');
    expect(MailAccount.fromJson(old).signature, '');
  });
}
