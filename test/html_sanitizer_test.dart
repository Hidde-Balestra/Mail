import 'package:flutter_test/flutter_test.dart';
import 'package:mail_client/services/html_sanitizer.dart';

void main() {
  mobileLayoutTests();
  group('cleanUrl', () {
    test('verwijdert tracking-parameters, behoudt de rest', () {
      expect(
        cleanUrl('https://shop.nl/p/123?id=5&utm_source=nb&utm_medium=email&fbclid=abc&gclid=x'),
        'https://shop.nl/p/123?id=5',
      );
      expect(cleanUrl('https://a.nl/?mc_cid=1&mc_eid=2'), 'https://a.nl/');
      expect(cleanUrl('https://a.nl/x?_hsenc=p&_hsmi=9&page=2'), 'https://a.nl/x?page=2');
    });

    test('pakt doorstuur-links uit', () {
      expect(
        cleanUrl('https://www.google.com/url?q=https://example.nl/a?utm_source=g&sa=D'),
        'https://example.nl/a',
      );
      expect(
        cleanUrl('https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.nl%2Fpagina&data=xyz'),
        'https://example.nl/pagina',
      );
    });

    test('laat niet-http links met rust', () {
      expect(cleanUrl('mailto:a@b.nl'), 'mailto:a@b.nl');
    });
  });

  group('sanitizeEmailHtml', () {
    test('verwijdert scripts, iframes, formulieren en event-handlers', () {
      final r = sanitizeEmailHtml(
        '<p onclick="steal()">Hoi</p><script>alert(1)</script>'
        '<iframe src="https://evil"></iframe><form action="x"><input></form>'
        '<a href="javascript:alert(1)">x</a>',
      );
      expect(r.html, isNot(contains('script')));
      expect(r.html, isNot(contains('iframe')));
      expect(r.html, isNot(contains('form')));
      expect(r.html, isNot(contains('onclick')));
      expect(r.html, isNot(contains('javascript:')));
      expect(r.html, contains('Hoi'));
    });

    test('verwijdert tracking-pixels, ook als afbeeldingen geladen mogen worden', () {
      final r = sanitizeEmailHtml(
        '<p>Tekst</p>'
        '<img src="https://x.list-manage.com/track/open.php?u=1" width="1" height="1">'
        '<img src="https://cdn.nl/spacer.gif" style="display:none">'
        '<img src="https://t.sendgrid.net/wf/open?upn=abc">'
        '<img src="https://cdn.nl/logo.png" alt="Logo" width="200">',
        allowRemoteImages: true,
      );
      expect(r.removedTrackers, 3);
      expect(r.html, isNot(contains('list-manage')));
      expect(r.html, isNot(contains('spacer.gif')));
      expect(r.html, isNot(contains('wf/open')));
      expect(r.html, contains('logo.png'));
    });

    test('blokkeert externe afbeeldingen standaard en toont alt-tekst', () {
      final r = sanitizeEmailHtml('<img src="https://cdn.nl/logo.png" alt="Logo" width="200">');
      expect(r.blockedImages, 1);
      expect(r.html, isNot(contains('cdn.nl')));
      expect(r.html, contains('[Logo]'));
    });

    test('haalt externe CSS (url(), @import), ping en background weg', () {
      final r = sanitizeEmailHtml(
        '<style>@import url(https://t.nl/a.css); .x{background:url(https://t.nl/p.gif)}</style>'
        '<div style="background-image:url(https://t.nl/o.gif)" background="https://t.nl/b.gif">'
        '<a href="https://a.nl" ping="https://t.nl/ping">link</a></div>',
      );
      expect(r.html, isNot(contains('t.nl')));
      expect(r.html, contains('href="https://a.nl"'));
    });

    test('schoont links op', () {
      final r = sanitizeEmailHtml('<a href="https://a.nl/?utm_campaign=x&id=1">a</a>');
      expect(r.cleanedLinks, 1);
      expect(r.html, contains('href="https://a.nl/?id=1"'));
    });
  });

  test('plainTextToHtml maakt links klikbaar en escapet HTML', () {
    final h = plainTextToHtml('Zie https://a.nl/x?utm_source=y. Mail info@a.nl <b>');
    expect(h, contains('<a href="https://a.nl/x">https://a.nl/x?utm_source=y</a>.'));
    expect(h, contains('href="mailto:info@a.nl"'));
    expect(h, contains('&lt;b&gt;'));
  });

  test('inhoud binnen <form>/<button> blijft staan', () {
    final r = sanitizeEmailHtml('<form action="https://x.nl"><table><tr><td>Klik om in te loggen'
        '<button onclick="x()">Inloggen</button><input type="submit"></td></tr></table></form>');
    expect(r.html, contains('Klik om in te loggen'));
    expect(r.html, contains('Inloggen'));
    expect(r.html, isNot(contains('<form')));
    expect(r.html, isNot(contains('<button')));
    expect(r.html, isNot(contains('<input')));
    expect(r.html, isNot(contains('onclick')));
    expect(r.hasContent, isTrue);
  });

  test('hasContent is false als er niets zichtbaars overblijft', () {
    final r = sanitizeEmailHtml('<table bgcolor="#f4f4f4"><tr><td><script>x</script></td></tr></table>');
    expect(r.hasContent, isFalse);
  });

  test('display wordt van tabelcellen gehaald, behalve display:none', () {
    final r = sanitizeEmailHtml('<table><tr>'
        '<td style="display: block; width: 580px">A</td>'
        '<td style="display:none">B</td>'
        '</tr></table><div style="display:block">C</div>');
    expect(r.html, contains('style="width: 580px"'));
    expect(r.html, contains('display:none'));
    expect(r.html, contains('<div style="display:block">'));
  });

  test('opmaaktabellen worden blokken, gegevenstabellen blijven staan', () {
    final layout = sanitizeEmailHtml('<table bgcolor="#eeeeee"><tr><td>&nbsp;</td>'
        '<td width="580" style="width:580px; padding:40px">Inhoud</td><td> </td></tr></table>');
    expect(layout.html, isNot(contains('<table')));
    expect(layout.html, contains('background-color: #eeeeee'));
    expect(layout.html, contains('padding: 12px'));
    expect(layout.html, isNot(contains('580')));
    expect(layout.html, contains('Inhoud'));

    final data = sanitizeEmailHtml('<table><tr><td>Product</td><td>Prijs</td></tr>'
        '<tr><td>Schoenen</td><td></td></tr></table>');
    expect(data.html, contains('<table'));
    expect(data.html, contains('<td></td>'));
  });
}

void mobileLayoutTests() {
  group('mobiele layout', () {
    test('foto | kop naast elkaar wordt onder elkaar gezet', () {
      final s = sanitizeEmailHtml('<table><tr>'
          '<td width="200"><img src="data:image/png;base64,AA" alt="x"></td>'
          '<td width="360"><h3>Europese vissers verliezen terrein</h3></td>'
          '</tr></table>');
      expect(s.html, isNot(contains('<table')));
      expect(s.html, contains('<h3>Europese vissers verliezen terrein</h3>'));
    });

    test('gegevenstabel met korte waarden blijft een tabel', () {
      final s = sanitizeEmailHtml('<table><tr><td>Schoenen</td><td>€ 59,95</td></tr>'
          '<tr><td>Verzending</td><td>€ 4,95</td></tr></table>');
      expect(s.html, contains('<table'));
    });

    test('vaste hoogtes, brede breedtes en grote opvulling worden versoepeld', () {
      final s = sanitizeEmailHtml('<div style="width:640px;min-width:640px;padding:40px 120px">'
          'Tekst</div><p style="height:120px;overflow:hidden;margin:0 0 30px">Kop</p>');
      expect(s.html, contains('max-width: 640px'));
      expect(s.html, isNot(contains('min-width')));
      expect(s.html, contains('padding: 16px 16px'));
      expect(s.html, isNot(contains('height: 120px')));
      expect(s.html, contains('margin: 0 0 16px'));
    });

    test('verborgen preheader blijft verborgen', () {
      final s = sanitizeEmailHtml(
          '<div style="display:none;max-height:0;overflow:hidden">Preheader</div><p>Inhoud</p>');
      expect(s.html, contains('style="display:none;max-height:0;overflow:hidden"'));
    });

    test('afbeeldingen houden hun eigen afmetingen', () {
      final s = sanitizeEmailHtml(
          '<img src="https://cdn.nl/a.jpg" style="width:600px;height:300px">',
          allowRemoteImages: true);
      expect(s.html, contains('width:600px;height:300px'));
    });
  });
}
