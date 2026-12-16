import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// Resultaat van het opschonen van een HTML-mail.
class SanitizedHtml {
  final String html;

  /// Aantal externe afbeeldingen dat is geblokkeerd (kan alsnog geladen worden).
  final int blockedImages;

  /// Aantal verwijderde trackers (pixels, beacons, scripts, ping-attributen...).
  final int removedTrackers;

  /// Aantal links waaruit tracking-parameters zijn verwijderd.
  final int cleanedLinks;

  /// Of er na het opschonen nog zichtbare tekst of afbeeldingen over zijn.
  final bool hasContent;

  const SanitizedHtml(this.html, this.blockedImages, this.removedTrackers, this.cleanedLinks,
      {this.hasContent = true});
}

/// Elementen die nooit in een mail thuishoren: actieve inhoud of externe bronnen.
const _forbiddenTags = {
  'script', 'noscript', 'iframe', 'frame', 'frameset', 'object', 'embed',
  'applet', 'input', 'select', 'textarea', 'link', 'meta',
  'base', 'audio', 'video', 'source', 'track', 'svg', 'math', 'portal',
  'title', 'head',
};

/// Elementen die zelf weg moeten, maar waarvan de inhoud blijft staan.
/// Sommige (inlog)mails zetten de hele inhoud in een <form> of <button>;
/// die met inhoud en al verwijderen gaf een lege mail.
const _unwrapTags = {'form', 'button', 'fieldset', 'label'};

const _tableElements = {'table', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th'};

/// Haalt `display:` weg van tabel-elementen (behalve `display:none`).
/// Veel mailtemplates zetten `display:block` op een <td>; de HTML-renderer
/// laat zo'n cel dan helemaal weg, waardoor de hele mail leeg bleef.
String _stripTableDisplay(String css) => css
    .replaceAllMapped(
      RegExp(r'(^|;)\s*display\s*:\s*([^;]*)', caseSensitive: false),
      (m) => m.group(2)!.trim().toLowerCase().startsWith('none') ? m.group(0)! : m.group(1)!,
    )
    .replaceFirst(RegExp(r'^[;\s]+'), '');

/// Pixelwaarden boven [max] worden [max] (bijv. "0 60px" → "0 12px").
String _capPx(String value, double max) => value.replaceAllMapped(
    RegExp(r'(\d+(?:\.\d+)?)px'),
    (m) => double.parse(m.group(1)!) > max ? '${max.round()}px' : m.group(0)!);

double? _pxValue(String v) {
  final m = RegExp(r'^\s*(\d+(?:\.\d+)?)px\s*$').firstMatch(v);
  return m == null ? null : double.parse(m.group(1)!);
}

/// Maakt inline-CSS geschikt voor een smal scherm. Templates doen dat zelf met
/// media-queries, die de renderer niet uitvoert:
/// - brede vaste breedtes worden een maximum,
/// - grote marges/opvulling worden kleiner,
/// - vaste hoogtes vervallen (die kapten tekst af zodra die moest teruglopen).
/// Kleine hoogtes blijven, zodat verborgen tekst (`max-height:0`) verborgen blijft.
String _relaxForMobile(String css, String? tag) {
  if (tag == 'img') return css;
  final out = <String>[];
  var changed = false;
  for (final decl in css.split(';')) {
    final i = decl.indexOf(':');
    if (i < 0) continue;
    final prop = decl.substring(0, i).trim().toLowerCase();
    var value = decl.substring(i + 1).trim();
    final px = _pxValue(value);
    if ((prop == 'height' || prop == 'max-height') && px != null && px > 40 ||
        prop == 'min-width' && px != null && px > 320) {
      changed = true;
      continue;
    }
    if (prop == 'width' && px != null && px > 320 && !_tableElements.contains(tag)) {
      out.add('max-width: $value');
      changed = true;
      continue;
    }
    if (prop.startsWith('padding') || prop.startsWith('margin')) {
      final capped = _capPx(value, 16);
      changed |= capped != value;
      value = capped;
    }
    out.add('$prop: $value');
  }
  return changed ? out.join('; ') : css;
}

/// Attributen die externe verzoeken kunnen doen of code uitvoeren.
const _forbiddenAttrs = {
  'ping', 'background', 'srcset', 'lowsrc', 'dynsrc', 'longdesc', 'poster',
  'formaction', 'action', 'data', 'codebase', 'manifest', 'xmlns',
};

/// Bekende tracking-domeinen/paden voor open-pixels en beacons.
final _trackerPatterns = RegExp(
  r'(list-manage\.com/track|/track/open|/open\.php|/wf/open|'
  r'/e/o/|mandrillapp\.com/track|hubspot.*/e2t/|track\.hubspot|t\.hubspotemail|'
  r'hs-analytics|sparkpostmail\.com/q/|^https?://email\.mg\.[^/]+/o/|'
  r'/beacon|/pixel|//pixel\.|//tracking\.|/trk|/tr\?|/imp\?|'
  r'google-analytics\.com|doubleclick\.net|facebook\.com/tr|exacttarget\.com|'
  r'/oo/|cmail\d+\.com/t/|createsend|mailtrack\.io|getnotify|yesware|bananatag|'
  r'streak\.com|mixmax|superhuman\.com|mailsuite|readnotify|emltrk|klclick|'
  r'klaviyo.*/open|ct\.sendgrid|links\.\w+\.\w+/(open|o)/)',
  caseSensitive: false,
);

/// Query-parameters die alleen dienen om klikken te volgen.
final _trackingParams = RegExp(
  r'^(utm_\w+|fbclid|gclid|gclsrc|dclid|gbraid|wbraid|msclkid|yclid|twclid|'
  r'ttclid|li_fat_id|igshid|igsh|mc_cid|mc_eid|_hsenc|_hsmi|__hssc|__hstc|'
  r'__hsfp|hsctatracking|mkt_tok|vero_id|vero_conv|oly_anon_id|oly_enc_id|'
  r'rb_clickid|s_cid|ncid|cmpid|_ga|_gl|wickedid|ml_subscriber|ml_subscriber_hash|'
  r'trk|trkcampaign|sc_cid|ss_source|ss_campaign_id|elqtrackid|elqtrack|'
  r'elq|elqaid|elqat|elqcampaignid|spm|scm|ref_src|ref_url|si|epik)$',
  caseSensitive: false,
);

/// Parameters waarin doorstuurdiensten de echte bestemming zetten.
const _redirectParams = ['url', 'u', 'q', 'target', 'dest', 'destination', 'redirect',
    'redirect_url', 'redirect_uri', 'link', 'to', 'goto', 'r'];

/// Verwijdert tracking-parameters en pakt doorstuur-links uit.
String cleanUrl(String url) {
  var uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) return url.trim();

  // Doorstuur-link (bijv. google.com/url?q=..., safelinks, tracking-redirects):
  // als een parameter zelf een volledige http(s)-URL is, gebruik die.
  for (var i = 0; i < 3; i++) {
    final params = uri!.queryParameters;
    String? inner;
    for (final p in _redirectParams) {
      final v = params[p];
      if (v != null && RegExp(r'^https?://', caseSensitive: false).hasMatch(v)) {
        inner = v;
        break;
      }
    }
    final next = inner == null ? null : Uri.tryParse(inner);
    if (next == null || next.host.isEmpty) break;
    uri = next;
  }

  final kept = <String, List<String>>{};
  uri!.queryParametersAll.forEach((k, v) {
    if (!_trackingParams.hasMatch(k)) kept[k] = v;
  });
  // Let op: queryParameters: null betekent "ongewijzigd", dus leeg = query: ''.
  final cleaned = kept.isEmpty ? uri.replace(query: '') : uri.replace(queryParameters: kept);
  var s = cleaned.toString();
  if (kept.isEmpty) s = s.replaceFirst(RegExp(r'\?(?=#|$)'), '');
  // Fragment-tracking zoals #utm_source=... ook weghalen
  if (cleaned.fragment.toLowerCase().startsWith('utm_')) {
    s = s.substring(0, s.indexOf('#'));
  }
  return s;
}

bool _isRemote(String? src) {
  if (src == null) return false;
  final s = src.trim().toLowerCase();
  return s.startsWith('http:') || s.startsWith('https:') || s.startsWith('//');
}

int? _px(String? v) => v == null ? null : int.tryParse(RegExp(r'\d+').firstMatch(v)?.group(0) ?? '');

/// Herkent onzichtbare/minuscule afbeeldingen (klassieke open-pixels).
bool _isPixel(Element img) {
  final w = _px(img.attributes['width']);
  final h = _px(img.attributes['height']);
  if ((w != null && w <= 3) || (h != null && h <= 3)) return true;
  final style = (img.attributes['style'] ?? '').toLowerCase().replaceAll(' ', '');
  if (style.contains('display:none') || style.contains('visibility:hidden') ||
      style.contains('opacity:0') || RegExp(r'(^|;)(width|height):[0-3]px').hasMatch(style) ||
      RegExp(r'max-(width|height):[0-3]px').hasMatch(style)) {
    return true;
  }
  return false;
}

/// Haalt `url(...)` (externe achtergronden, fonts) en `@import` uit CSS.
String _stripCssUrls(String css) => css
    .replaceAll(RegExp(r'@import[^;]*;?', caseSensitive: false), '')
    .replaceAll(RegExp(r'url\s*\([^)]*\)', caseSensitive: false), 'none')
    .replaceAll(RegExp(r'expression\s*\(', caseSensitive: false), '(')
    .replaceAll(RegExp(r'behavior\s*:', caseSensitive: false), 'x-removed:');

/// Schoont een HTML-mail op. Met [allowRemoteImages] worden gewone externe
/// afbeeldingen toegestaan; trackers worden altijd verwijderd.
SanitizedHtml sanitizeEmailHtml(String input, {bool allowRemoteImages = false}) {
  final doc = html_parser.parse(input);
  var blocked = 0, trackers = 0, cleanedLinks = 0;

  for (final tag in _forbiddenTags) {
    for (final el in doc.querySelectorAll(tag).toList()) {
      if (tag == 'script' || tag == 'iframe' || tag == 'link' || tag == 'meta') trackers++;
      el.remove();
    }
  }

  for (final tag in _unwrapTags) {
    for (final el in doc.querySelectorAll(tag).toList()) {
      final parent = el.parentNode;
      if (parent == null) continue;
      for (final child in el.nodes.toList()) {
        parent.insertBefore(child, el);
      }
      el.remove();
    }
  }

  for (final el in doc.querySelectorAll('*')) {
    final attrs = el.attributes;
    for (final key in attrs.keys.toList()) {
      final name = key.toString().toLowerCase();
      final value = attrs[key] ?? '';
      if (name.startsWith('on') || _forbiddenAttrs.contains(name)) {
        if (name == 'ping' || name == 'background') trackers++;
        attrs.remove(key);
      } else if (name == 'style') {
        final stripped = _stripCssUrls(value);
        if (stripped != value) trackers++;
        final relaxed = _relaxForMobile(stripped, el.localName);
        attrs[key] = _tableElements.contains(el.localName)
            ? _stripTableDisplay(relaxed)
            : relaxed;
      } else if ((name == 'href' || name == 'src') &&
          RegExp(r'^\s*(javascript|vbscript|data:text/html)', caseSensitive: false)
              .hasMatch(value)) {
        attrs.remove(key);
      }
    }
  }

  _linearizeLayoutTables(doc);

  for (final style in doc.querySelectorAll('style')) {
    style.text = _stripCssUrls(style.text);
  }

  for (final img in doc.querySelectorAll('img').toList()) {
    final src = img.attributes['src'];
    if (_isPixel(img) || (src != null && _isRemote(src) && _trackerPatterns.hasMatch(src))) {
      trackers++;
      img.remove();
      continue;
    }
    if (src == null || src.trim().isEmpty) {
      img.remove();
    } else if (src.trim().toLowerCase().startsWith('cid:')) {
      // Ingesloten bijlage-afbeelding; wordt (nog) niet ondersteund.
      _replaceWithAlt(img);
    } else if (_isRemote(src) && !allowRemoteImages) {
      blocked++;
      _replaceWithAlt(img);
    }
  }

  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']!;
    final cleaned = cleanUrl(href);
    if (cleaned != href.trim()) cleanedLinks++;
    a.attributes['href'] = cleaned;
  }

  final body = doc.body?.innerHtml ?? doc.outerHtml;
  final hasContent = (doc.body?.text ?? '').trim().isNotEmpty ||
      doc.querySelectorAll('img').isNotEmpty;
  return SanitizedHtml(body, blocked, trackers, cleanedLinks, hasContent: hasContent);
}

/// Directe rijen van een tabel (ook via thead/tbody/tfoot), zonder die van
/// geneste tabellen.
List<Element> _rowsOf(Element table) => [
      for (final child in table.children)
        if (child.localName == 'tr')
          child
        else if (const {'thead', 'tbody', 'tfoot'}.contains(child.localName))
          ...child.children.where((r) => r.localName == 'tr'),
    ];

/// Cel zonder tekst of afbeelding: een opvulcel uit een mailtemplate.
bool _isEmptyCell(Element cell) =>
    cell.text.replaceAll(' ', '').trim().isEmpty &&
    cell.querySelector('img') == null;

const _blockTags = 'img, table, p, div, h1, h2, h3, h4, h5, h6, ul, ol, blockquote';

/// Cel met opmaakinhoud (afbeelding, kop, alinea, ...) of lange tekst. In een
/// gegevenstabel staan korte waarden; in een nieuwsbrief zulke blokken.
bool _isBlockCell(Element cell) =>
    cell.querySelector(_blockTags) != null || cell.text.trim().length > 60;

List<Element> _contentCells(Element row) => [
      for (final c in row.children)
        if ((c.localName == 'td' || c.localName == 'th') && !_isEmptyCell(c)) c,
    ];

/// Zet opmaaktabellen om in gewone blokken die onder elkaar staan.
///
/// Mailtemplates bouwen hun layout met geneste tabellen en opvulcellen
/// (`<td>&nbsp;</td>` | inhoud | `<td>&nbsp;</td>`) en zetten kolommen naast
/// elkaar (foto | kop). Op een telefoon stapelen ze die zelf via een
/// media-query, die de renderer niet uitvoert: dan bleef de tekst in een
/// smalle kolom van een paar letters staan. Omgezet worden tabellen waarin elke
/// rij hooguit één cel met inhoud heeft, of waarin een cel opmaakinhoud bevat.
/// Echte gegevenstabellen (alleen korte waarden in de cellen) blijven staan.
void _linearizeLayoutTables(Document doc) {
  for (final table in doc.querySelectorAll('table').toList()) {
    if (table.parentNode == null) continue;
    final rows = _rowsOf(table);
    final cells = rows.map(_contentCells).toList();
    final isLayout = cells.every((c) => c.length <= 1) ||
        cells.any((row) => row.length > 1 && row.any(_isBlockCell));
    if (!isLayout) continue;

    final block = _toDiv(table);
    for (final row in rows) {
      for (final cell in row.children.toList()) {
        if (cell.localName != 'td' && cell.localName != 'th') continue;
        if (_isEmptyCell(cell)) continue;
        block.append(_toDiv(cell, keepChildren: true));
      }
    }
    table.replaceWith(block);
  }
}

/// Maakt een <div> met de stijl van [el]; vaste breedtes worden een maximum,
/// zodat de inhoud op een smal scherm de beschikbare breedte gebruikt.
Element _toDiv(Element el, {bool keepChildren = false}) {
  final div = Element.tag('div');
  final css = <String>[];
  final bg = el.attributes['bgcolor'];
  if (bg != null && bg.trim().isNotEmpty) css.add('background-color: ${bg.trim()}');
  final align = el.attributes['align']?.toLowerCase();
  if (align == 'center' || align == 'right' || align == 'left') css.add('text-align: $align');
  final style = el.attributes['style'];
  if (style != null) {
    for (final decl in style.split(';')) {
      final i = decl.indexOf(':');
      if (i < 0) continue;
      final prop = decl.substring(0, i).trim().toLowerCase();
      var value = decl.substring(i + 1).trim();
      // Vaste hoogtes van cellen horen bij de brede layout; gestapeld kapten
      // ze de tekst af.
      if (prop == 'width' || prop == 'height' || prop == 'display' ||
          prop == 'vertical-align' || prop == 'border-collapse' || prop.startsWith('mso-')) {
        continue;
      }
      if (prop.startsWith('padding')) value = _capPx(value, 12);
      css.add('$prop: $value');
    }
  }
  if (css.isNotEmpty) div.attributes['style'] = css.join('; ');
  final cls = el.attributes['class'];
  if (cls != null) div.attributes['class'] = cls;
  if (keepChildren) {
    for (final n in el.nodes.toList()) {
      div.append(n);
    }
  }
  return div;
}

void _replaceWithAlt(Element img) {
  final alt = img.attributes['alt']?.trim();
  if (alt != null && alt.isNotEmpty) {
    img.replaceWith(Text('[$alt]'));
  } else {
    img.remove();
  }
}

/// Zet platte tekst om in eenvoudige HTML met klikbare (opgeschoonde) links.
String plainTextToHtml(String text) {
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
  final linkRe = RegExp(r'''(https?://[^\s<>"']+[^\s<>"'.,;:!?)\]])|([\w.+-]+@[\w-]+\.[\w.-]+\w)''');
  final out = StringBuffer();
  var last = 0;
  for (final m in linkRe.allMatches(text)) {
    out.write(esc(text.substring(last, m.start)));
    final s = m.group(0)!;
    if (m.group(1) != null) {
      out.write('<a href="${esc(cleanUrl(s))}">${esc(s)}</a>');
    } else {
      out.write('<a href="mailto:${esc(s)}">${esc(s)}</a>');
    }
    last = m.end;
  }
  out.write(esc(text.substring(last)));
  // Geciteerde regels (> ...) iets dimmen
  final lines = out.toString().split('\n').map((l) =>
      l.startsWith('&gt;') ? '<span style="color:#888888">$l</span>' : l);
  return '<div style="white-space:pre-wrap">${lines.join('<br>')}</div>';
}
