import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/services/compose_logic.dart';
import 'package:mail_client/services/pgp_service.dart';
import 'package:openpgp/openpgp.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

const _pass = 'correct paard batterij';

void main() {
  test('zonder PGP: gewoon bericht wordt niet als versleuteld gezien', () {
    expect(findCiphertext(message(uid: 1)), isNull);
    expect(findDetachedSignature(message(uid: 1)), isNull);
  });

  // De versleuteling zelf zit in een systeembibliotheek; die staat pas klaar na
  // een debug-build voor dit platform (flutter build windows --debug).
  final lib = Platform.isWindows
      ? 'build/windows/x64/runner/Debug/libopenpgp_bridge.dll'
      : 'build/linux/x64/debug/bundle/lib/libopenpgp_bridge.so';

  group('met bibliotheek', () {
    final anna = account('anna', email: 'anna@x.nl');
    final bob = account('bob', email: 'bob@y.nl');
    final pgp = PgpService();

    /// Zoals het bericht bij de ontvanger van de server komt.
    MimeMessage receive(MimeMessage m) =>
        MimeMessage.parseFromData(utf8.encode(m.renderMessage()))..uid = 7;

    MimeMessage plain({List<OutgoingAttachment> attachments = const []}) => buildOutgoing(
        account: anna,
        to: ['bob@y.nl'],
        subject: 'Zichtbaar onderwerp',
        body: 'Géheim €5\nregel twee',
        attachments: attachments);

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final a = await pgp.generate(anna, _pass);
      final b = await pgp.generate(bob, '$_pass 2');
      await pgp.saveContact(a.info);
      await pgp.saveContact(b.info);
    });

    test('versleutelen → ontvangen → lezen, met bijlage en handtekening', () async {
      final data = Uint8List.fromList(List.generate(3000, (i) => i % 256));
      final wire = await pgp.encrypt(
          plain(attachments: [OutgoingAttachment.fromFile('salaris.pdf', data)]),
          anna,
          ['bob@y.nl']);
      final text = wire.renderMessage();
      for (final secret in ['heim', 'regel twee', 'salaris', 'multipart/mixed']) {
        expect(text, isNot(contains(secret)));
      }
      expect(wire.decodeSubject(), 'Zichtbaar onderwerp');
      expect('MIME-Version'.allMatches(text), hasLength(1));

      for (final reader in [bob, anna]) {
        final o = (await pgp.open(receive(wire), reader))!;
        expect(o.encrypted, isTrue);
        expect(o.signature, PgpSignature.valid);
        expect(o.message.uid, 7);
        expect(o.message.decodeSubject(), 'Zichtbaar onderwerp');
        expect(originalText(o.message), 'Géheim €5\nregel twee');
        final att = extractAttachments(o.message).single;
        expect(att.name, 'salaris.pdf');
        expect(att.data.length, data.length);
        expect(base64Encode(att.data) == base64Encode(data), isTrue);
      }
    });

    test('zonder sleutel van een ontvanger: fout, nooit onversleuteld', () async {
      await expectLater(pgp.encrypt(plain(), anna, ['bob@y.nl', 'eve@z.nl']),
          throwsA(isA<PgpException>().having((e) => e.message, 'tekst', contains('eve@z.nl'))));
    });

    test('concept: alleen voor jezelf leesbaar', () async {
      final d = await pgp.encrypt(plain(), anna, const []);
      expect((await pgp.open(receive(d), anna))!.message.decodeTextPlainPart(), contains('twee'));
      await expectLater(pgp.open(receive(d), bob), throwsA(isA<PgpException>()));
    });

    test('verkeerde of ontbrekende afzendersleutel', () async {
      final wire = receive(await pgp.encrypt(plain(), anna, ['bob@y.nl']));
      await pgp.removeContact('anna@x.nl');
      expect((await pgp.open(wire, bob))!.signature, PgpSignature.unknownKey);
      final fake = await pgp.generate(account('nep', email: 'anna@x.nl'), _pass);
      await pgp.saveContact(fake.info);
      expect((await pgp.open(wire, bob))!.signature, PgpSignature.invalid);
    });

    test('alleen ondertekend: geldig, en ongeldig na wijziging', () async {
      const part = 'Content-Type: text/plain; charset=utf-8\r\n\r\nAfspraak om 10 uur\r\n';
      final own = (await pgp.ownKey('anna'))!;
      final sig = await OpenPGP.signBytesToString(
          utf8.encode(part), own.privateKey, own.passphrase);
      MimeMessage build(String p) => MimeMessage.parseFromData(utf8.encode([
            'From: anna@x.nl',
            'MIME-Version: 1.0',
            'Content-Type: multipart/signed; micalg=pgp-sha256; '
                'protocol="application/pgp-signature"; boundary="s"',
            '',
            '--s',
            p,
            '--s',
            'Content-Type: application/pgp-signature; name="signature.asc"',
            '',
            sig.trim().replaceAll('\r\n', '\n').replaceAll('\n', '\r\n'),
            '',
            '--s--',
            '',
          ].join('\r\n')));
      expect((await pgp.open(build(part), bob))!.signature, PgpSignature.valid);
      expect((await pgp.open(build(part.replaceAll('10', '11')), bob))!.signature,
          PgpSignature.invalid);
    });

    test('inline PGP in quoted-printable met Unix-regeleinden', () async {
      final b = (await pgp.ownKey('bob'))!;
      final enc = await OpenPGP.encrypt('Hé Bob\nregel 2', b.info.publicKey);
      final qp = enc.trim().replaceAll('\r\n', '\n').replaceAll('=', '=3D').replaceAll('\n', '\r\n');
      final o = (await pgp.open(
          MimeMessage.parseFromData(utf8.encode('From: anna@x.nl\r\n'
              'Content-Type: text/plain; charset=utf-8\r\n'
              'Content-Transfer-Encoding: quoted-printable\r\n\r\n$qp\r\n')),
          bob))!;
      expect(o.inline, isTrue);
      expect(o.signature, PgpSignature.none);
      expect(originalText(o.message), 'Hé Bob\nregel 2');
    });

    test('sleutels importeren: verkeerde wachtwoordzin en geheime sleutel geweigerd', () async {
      final own = (await pgp.ownKey('anna'))!;
      await expectLater(
          pgp.importOwn('nieuw', own.privateKey, 'fout'), throwsA(isA<PgpException>()));
      expect(await pgp.ownKey('nieuw'), isNull);
      final again = await pgp.importOwn('nieuw', own.privateKey, _pass);
      expect(again.info.fingerprint, own.info.fingerprint);
      expect(own.info.fingerprint, matches(RegExp(r'^[0-9A-F]{40}$')));
      await expectLater(pgp.inspect(own.privateKey), throwsA(isA<PgpException>()));
      await expectLater(pgp.inspect('onzin'), throwsA(isA<PgpException>()));
    });
  }, skip: File(lib).existsSync() ? false : 'PGP-bibliotheek niet gebouwd ($lib)');
}
