import 'dart:convert';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;

/// Afbeeldingstypen die we uit de mail zelf tonen (geen SVG: dat kan scripts
/// en externe verwijzingen bevatten).
const _inlineTypes = {'image/png', 'image/jpeg', 'image/jpg', 'image/gif', 'image/webp', 'image/bmp'};

String _normalizeCid(String cid) {
  var s = cid.trim();
  if (s.toLowerCase().startsWith('cid:')) s = s.substring(4);
  try {
    s = Uri.decodeComponent(s);
  } catch (_) {}
  return s.replaceAll(RegExp(r'^<|>$'), '').toLowerCase();
}

/// Zoekt de ingesloten afbeelding bij een `cid:`-verwijzing en geeft die als
/// data-URI, of `null` als die er niet is.
String? inlineImageDataUri(MimeMessage m, String cid) {
  final wanted = _normalizeCid(cid);
  for (final part in m.allPartsFlat) {
    final id = part.getHeaderValue('content-id');
    if (id == null || _normalizeCid(id) != wanted) continue;
    final type = part.mediaType.text.toLowerCase();
    if (!_inlineTypes.contains(type)) return null;
    final data = part.decodeContentBinary();
    return data == null ? null : 'data:$type;base64,${base64Encode(data)}';
  }
  return null;
}

/// Bijlagen om onder het bericht te tonen: echte bijlagen, plus ingesloten
/// afbeeldingen waar de tekst niet naar verwijst (die waren anders onzichtbaar).
List<ContentInfo> visibleAttachments(MimeMessage m) {
  final html = m.decodeTextHtmlPart() ?? '';
  final used = RegExp(r'''cid:([^"'\s>)]+)''', caseSensitive: false)
      .allMatches(html)
      .map((x) => _normalizeCid(x.group(1)!))
      .toSet();
  return [
    ...m.findContentInfo(),
    for (final i in m.findContentInfo(disposition: ContentDisposition.inline))
      if ((i.contentType?.mediaType.isImage ?? false) &&
          !used.contains(_normalizeCid(i.cid ?? '')))
        i,
  ];
}
