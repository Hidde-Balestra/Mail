import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mail_client/models/mail_account.dart';
import 'package:mail_client/services/account_store.dart';
import 'package:mail_client/services/attachment_cache.dart';
import 'package:mail_client/services/domains.dart';
import 'package:mail_client/services/html_sanitizer.dart';
import 'package:mail_client/services/inline_images.dart';
import 'package:mail_client/services/mail_checks.dart';
import 'package:mail_client/services/photo_metadata.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fakes.dart';

MimeMessage mail(List<String> headers, [String body = 'x']) =>
    MimeMessage.parseFromText([...headers, '', body, ''].join('\r\n'));

bool has(Uint8List d, String s) => latin1.decode(d).contains(s);

void main() {
  group('verzonden mails', () {
    SentMail sent(String id) => SentMail(
        accountId: id, to: ['a@b.nl'], cc: [], subject: id, body: 'tekst', sentAt: DateTime(2026));

    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('oude onversleutelde kopieën verhuizen; van verwijderde accounts verdwijnen ze', () async {
      SharedPreferences.setMockInitialValues({
        'accounts': jsonEncode([account('a').toJson()]),
        'sent_mails': jsonEncode([sent('a').toJson(), sent('weg').toJson()]),
      });
      final store = AccountStore();
      await store.migrateSent();
      expect((await SharedPreferences.getInstance()).getString('sent_mails'), isNull);
      expect((await store.loadSent('a')).single.subject, 'a');
      expect(await store.loadSent('weg'), isEmpty);
    });

    test('account verwijderen ruimt verzonden mails en PGP-sleutel op', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AccountStore();
      await store.saveAccount(account('a'));
      await store.saveAccount(account('b'));
      await store.addSent(sent('a'));
      await store.addSent(sent('b'));
      const secure = FlutterSecureStorage();
      await secure.write(key: 'pgp_a', value: 'geheim');
      await store.deleteAccount('a');
      expect(await store.loadSent('a'), isEmpty);
      expect(await store.loadSent('b'), hasLength(1));
      expect((await secure.readAll()).keys.where((k) => k.contains('_a')), isEmpty);
    });
  });

  test('bijlagen opruimen: alles, of alleen oude', () async {
    final root = await Directory.systemTemp.createTemp('mailtest');
    addTearDown(() => root.delete(recursive: true));
    final old = await File('${root.path}/1/a.pdf').create(recursive: true);
    await old.setLastModified(DateTime.now().subtract(const Duration(hours: 2)));
    final fresh = await File('${root.path}/2/b.pdf').create(recursive: true);
    await AttachmentCache.clear(olderThan: const Duration(hours: 1), root: root);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    await AttachmentCache.clear(root: root);
    expect(root.listSync(), isEmpty);
  });

  test('registreerbaar domein', () {
    expect(registrableDomain('mail.Winkel.nl'), 'winkel.nl');
    expect(registrableDomain('www.shop.co.uk'), 'shop.co.uk');
    expect(registrableDomain('192.168.1.10'), '192.168.1.10');
  });

  group('phishing', () {
    test('linktekst en bestemming', () {
      expect(linkWarning('www.bank.nl', 'https://boef.ru/x'), contains('boef.ru'));
      expect(linkWarning('https://bank.nl/login', 'https://bank.nl.boef.ru/'), isNotNull);
      expect(linkWarning('bank.nl', 'https://mijn.bank.nl/inloggen'), isNull);
      expect(linkWarning('Klik hier', 'https://boef.ru/x'), isNull);
      expect(linkWarning('factuur.pdf', 'https://winkel.nl/f'), isNull);
      expect(linkWarning('info@bank.nl', 'mailto:info@bank.nl'), isNull);
    });

    test('verdachte adressen', () {
      expect(linkHostWarning('http://192.168.0.1/login'), contains('IP-adres'));
      expect(linkHostWarning('https://bank.nl@boef.ru/'), contains('boef.ru'));
      expect(linkHostWarning('https://xn--bnk-ela.nl/'), isNotNull);
      expect(linkHostWarning('https://bаnk.nl/'), isNotNull, reason: 'cyrillische а');
      expect(linkHostWarning('https://bank.nl/'), isNull);
    });

    test('afwijkend antwoordadres en misleidende naam', () {
      expect(senderWarnings(mail(['From: Jan <jan@x.nl>', 'Reply-To: jan@mail.x.nl'])), isEmpty);
      expect(senderWarnings(mail(['From: Jan <jan@x.nl>', 'Reply-To: jan@y.nl'])), hasLength(1));
      expect(senderWarnings(mail(['From: "info@bank.nl" <a@boef.ru>'])).single,
          contains('info@bank.nl'));
    });
  });

  group('echtheid', () {
    AuthVerdict check(List<String> h) => checkAuthentication(
            mail(['Received: from a by mx.host.nl (Postfix)', ...h, 'From: Jan <jan@x.nl>']),
            imapHost: 'imap.host.nl')
        .verdict;

    test('uitslagen', () {
      expect(check(['Authentication-Results: mx.host.nl; dmarc=pass (p=none) header.from=x.nl']),
          AuthVerdict.verified);
      expect(check(['Authentication-Results: mx.host.nl; spf=pass smtp.mailfrom=b@x.nl; dmarc=fail']),
          AuthVerdict.failed);
      expect(check(['Authentication-Results: mx.host.nl; dkim=pass header.d=mail.x.nl']),
          AuthVerdict.verified);
      expect(check(['Authentication-Results: mx.host.nl; dkim=pass header.d=boef.ru']),
          AuthVerdict.unconfirmed);
      expect(check([]), AuthVerdict.unknown);
    });

    test('meegestuurde uitslag van een vreemde server telt niet', () {
      expect(check(['Authentication-Results: boef.ru; dmarc=pass']), AuthVerdict.unknown);
      expect(
          check([
            'Authentication-Results: mx.host.nl; dmarc=fail',
            'Authentication-Results: mx.host.nl; dmarc=pass',
          ]),
          AuthVerdict.failed);
    });

    test('commentaar kan geen uitslag voorwenden', () {
      expect(check(['Authentication-Results: mx.host.nl; dmarc=fail (; dmarc=pass)']),
          AuthVerdict.failed);
    });
  });

  group('afmelden', () {
    UnsubscribeOption? option(String v, {bool post = false}) => unsubscribeOption(mail([
          'From: a@b.nl',
          'List-Unsubscribe: $v',
          if (post) 'List-Unsubscribe-Post: List-Unsubscribe=One-Click',
        ]));

    test('volgorde: één tik, mail, website', () {
      const both = '<https://b.nl/u>, <mailto:u@b.nl?subject=stop>';
      expect(option(both, post: true)!.method, UnsubscribeMethod.oneClick);
      expect(option(both)!.method, UnsubscribeMethod.mail);
      expect(option('<https://b.nl/u>')!.method, UnsubscribeMethod.website);
      expect(option('<http://b.nl/u>', post: true)!.method, UnsubscribeMethod.website);
      expect(option('<https://192.168.1.1/u>', post: true)!.method, UnsubscribeMethod.website);
      expect(option('<javascript:alert(1)>'), isNull);
      final m = unsubscribeMail(option(both)!.uri);
      expect((m.to, m.subject), ('u@b.nl', 'stop'));
    });

    test('verzoek: POST zonder User-Agent, doorverwijzing niet gevolgd', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seen = <String>[];
      server.listen((r) async {
        seen.add('${r.method} ${r.uri.path} ${await utf8.decodeStream(r)} '
            '${r.headers.value('user-agent')}');
        r.response.statusCode = r.uri.path == '/ok' ? 200 : 302;
        if (r.uri.path != '/ok') r.response.headers.set('location', '/ok');
        await r.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      await postOneClickUnsubscribe(Uri.parse('$base/ok'));
      expect(seen, ['POST /ok List-Unsubscribe=One-Click null']);
      await expectLater(postOneClickUnsubscribe(Uri.parse('$base/weg')), throwsA(anything));
      expect(seen, hasLength(2));
    });
  });

  group("metadata uit foto's", () {
    img.Image picture() {
      final p = img.Image(width: 24, height: 16);
      for (final x in p) {
        x.setRgb(x.x * 10, x.y * 15, 90);
      }
      return p;
    }

    test('JPEG: GPS, camera en aanhangsel weg; beeld en draairichting blijven', () {
      final p = picture();
      p.exif.imageIfd['Make'] = 'GEHEIMECAMERA';
      p.exif.imageIfd.orientation = 6;
      p.exif.gpsIfd['GPSLatitudeRef'] = 'N';
      final jpg = Uint8List.fromList([...img.encodeJpg(p), ...ascii.encode('ftypVIDEO')]);
      expect(has(jpg, 'GEHEIMECAMERA'), isTrue);
      final (out, status) = stripPhotoMetadata('a.jpg', jpg);
      expect(status, PhotoResult.cleaned);
      expect(has(out, 'GEHEIMECAMERA'), isFalse);
      expect(has(out, 'ftypVIDEO'), isFalse);
      final exif = img.decodeJpgExif(out)!;
      expect(exif.imageIfd.orientation, 6);
      expect(exif.gpsIfd.isEmpty, isTrue);
      expect(img.decodeJpg(out)!.toUint8List(), img.decodeJpg(jpg)!.toUint8List());
    });

    test('PNG: tekstblokken weg, beeld gelijk', () {
      final p = picture()..textData = {'Location': 'THUISADRES'};
      final png = img.encodePng(p);
      expect(has(png, 'THUISADRES'), isTrue);
      final (out, status) = stripPhotoMetadata('a.png', png);
      expect(status, PhotoResult.cleaned);
      expect(has(out, 'THUISADRES'), isFalse);
      expect(img.decodePng(out)!.toUint8List(), img.decodePng(png)!.toUint8List());
    });

    test('WebP: EXIF-blok weg en lengte klopt', () {
      List<int> chunk(String t, List<int> d) =>
          [...ascii.encode(t), d.length, 0, 0, 0, ...d, if (d.length.isOdd) 0];
      final body = [
        ...chunk('VP8X', [0x0C, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ...chunk('VP8L', [1, 2, 3]),
        ...chunk('EXIF', ascii.encode('GPSDATA')),
      ];
      final webp = Uint8List.fromList(
          [...ascii.encode('RIFF'), body.length + 4, 0, 0, 0, ...ascii.encode('WEBP'), ...body]);
      final (out, status) = stripPhotoMetadata('a.webp', webp);
      expect(status, PhotoResult.cleaned);
      expect(has(out, 'GPSDATA'), isFalse);
      expect(out[4], out.length - 8);
      expect(out[20], 0);
    });

    test('niet ondersteund wordt gemeld; andere bestanden ongemoeid', () {
      final heic = Uint8List.fromList([0, 0, 0, 24, ...ascii.encode('ftypheic'), 0, 0, 0, 0]);
      expect(stripPhotoMetadata('foto.jpg', heic).$2, PhotoResult.unsupported);
      expect(stripPhotoMetadata('a.jpg', Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, 9])).$2,
          PhotoResult.unsupported);
      expect(stripPhotoMetadata('a.pdf', ascii.encode('%PDF-1.7 bla bla')).$2,
          PhotoResult.unchanged);
    });
  });

  group('ingesloten afbeeldingen', () {
    MimeMessage withInline(String type) => mail([
          'From: a@b.nl',
          'MIME-Version: 1.0',
          'Content-Type: multipart/related; boundary="b"',
        ], [
          '--b',
          'Content-Type: text/html; charset=utf-8',
          '',
          '<p>Hoi</p><img src="cid:Logo%40x"><img src="cid:weg" alt="Weg">',
          '--b',
          'Content-Type: $type; name="logo.png"',
          'Content-ID: <logo@x>',
          'Content-Disposition: inline; filename="logo.png"',
          'Content-Transfer-Encoding: base64',
          '',
          'iVBORw0KGgo=',
          '--b',
          'Content-Type: image/png; name="los.png"',
          'Content-Disposition: inline; filename="los.png"',
          'Content-Transfer-Encoding: base64',
          '',
          'iVBORw0KGgo=',
          '--b--',
        ].join('\r\n'));

    test('cid wordt data-URI, zonder iets te blokkeren; onbekende toont alt', () {
      final m = withInline('image/png');
      final s = sanitizeEmailHtml(m.decodeTextHtmlPart()!,
          inlineImage: (c) => inlineImageDataUri(m, c));
      expect(s.html, contains('data:image/png;base64,iVBORw0KGgo='));
      expect(s.html, contains('[Weg]'));
      expect(s.blockedImages, 0);
    });

    test('SVG wordt niet getoond', () {
      expect(inlineImageDataUri(withInline('image/svg+xml'), 'cid:logo@x'), isNull);
    });

    test('losse ingesloten afbeelding verschijnt bij de bijlagen', () {
      expect(visibleAttachments(withInline('image/png')).map((i) => i.fileName), ['los.png']);
    });
  });
}
