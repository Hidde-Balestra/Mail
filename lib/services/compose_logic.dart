import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:intl/intl.dart';

import '../models/mail_account.dart';

/// Waarvoor het opstelscherm geopend wordt.
enum ComposeMode { compose, reply, replyAll, forward, draft }

/// Een bijlage die met een uitgaand bericht meegaat.
class OutgoingAttachment {
  final String name;
  final MediaType mediaType;
  final Uint8List data;

  const OutgoingAttachment({required this.name, required this.mediaType, required this.data});

  /// Bijlage op basis van de bestandsnaam (bijv. na kiezen met de bestandskiezer).
  factory OutgoingAttachment.fromFile(String name, Uint8List data) => OutgoingAttachment(
        name: name,
        mediaType: MediaType.guessFromFileName(name),
        data: data,
      );

  int get size => data.length;
}

/// Begininhoud van het opstelscherm.
class ComposeDraft {
  final List<String> to;
  final List<String> cc;
  final List<String> bcc;
  final String subject;
  final String body;
  final List<OutgoingAttachment> attachments;

  const ComposeDraft({
    this.to = const [],
    this.cc = const [],
    this.bcc = const [],
    this.subject = '',
    this.body = '',
    this.attachments = const [],
  });
}

/// Standaard handtekening-scheiding ("-- " met spatie), zodat mailprogramma's
/// de handtekening herkennen.
String signatureBlock(String signature) {
  final s = signature.trim();
  return s.isEmpty ? '' : '-- \n$s';
}

/// Platte tekst van een bericht (HTML-only mails worden omgezet).
/// Regeleinden worden `\n` (mails gebruiken `\r\n`, anders blijven er losse
/// `\r`-tekens achter in citaten).
String originalText(MimeMessage m) {
  final plain = m.decodeTextPlainPart()?.replaceAll('\r\n', '\n');
  if (plain != null && plain.trim().isNotEmpty) return plain.trim();
  final html = m.decodeTextHtmlPart();
  return html != null ? htmlToText(html.replaceAll('\r\n', '\n')) : '';
}

String htmlToText(String html) {
  var s = html
      .replaceAll(RegExp(r'<(script|style)[^>]*>[\s\S]*?</\1>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(p|div|tr|h\d|li)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
  s = s.replaceAll(RegExp(r'\n\s*\n\s*\n+'), '\n\n');
  return s.trim();
}

/// Alle bijlagen van [m] als [OutgoingAttachment] (voor doorsturen en concepten).
List<OutgoingAttachment> extractAttachments(MimeMessage m) {
  final result = <OutgoingAttachment>[];
  for (final info in m.findContentInfo()) {
    final data = m.getPart(info.fetchId)?.decodeContentBinary();
    if (data == null) continue;
    result.add(OutgoingAttachment(
      name: info.fileName ?? 'bijlage',
      mediaType: info.contentType?.mediaType ?? MediaType.guessFromFileName(info.fileName ?? ''),
      data: data,
    ));
  }
  return result;
}

List<String> _emails(List<MailAddress>? list) =>
    (list ?? const <MailAddress>[]).map((a) => a.email).where((e) => e.isNotEmpty).toList();

/// Ontdubbelt adressen (hoofdletterongevoelig) en laat [exclude] weg.
List<String> _unique(Iterable<String> emails, Set<String> exclude) {
  final seen = {...exclude.map((e) => e.toLowerCase())};
  return [
    for (final e in emails)
      if (seen.add(e.toLowerCase())) e,
  ];
}

String _quote(MimeMessage m) {
  final from = m.from?.firstOrNull?.toString() ?? '';
  final quoted = originalText(m).split('\n').map((l) => '> $l').join('\n');
  return '$from schreef:\n$quoted';
}

String _forwardHeader(MimeMessage m) {
  final date = m.decodeDate();
  return [
    '---------- Doorgestuurd bericht ----------',
    'Van: ${m.from?.firstOrNull?.toString() ?? ''}',
    if (date != null) 'Datum: ${DateFormat('d MMM yyyy HH:mm').format(date.toLocal())}',
    'Onderwerp: ${m.decodeSubject() ?? ''}',
    if (m.to?.isNotEmpty ?? false) 'Aan: ${m.to!.map((a) => a.toString()).join(', ')}',
    if (m.cc?.isNotEmpty ?? false) 'CC: ${m.cc!.map((a) => a.toString()).join(', ')}',
  ].join('\n');
}

/// Vult ontvangers, onderwerp, tekst en bijlagen in voor [mode].
ComposeDraft prepareCompose({
  required ComposeMode mode,
  required MailAccount account,
  MimeMessage? original,
  String? initialTo,
}) {
  final sig = signatureBlock(account.signature);
  final sigPart = sig.isEmpty ? '' : '$sig\n\n';
  final me = {account.email.toLowerCase()};

  if (mode == ComposeMode.compose || original == null) {
    return ComposeDraft(
      to: initialTo == null || initialTo.isEmpty ? const [] : [initialTo],
      body: sig.isEmpty ? '' : '\n\n$sig',
    );
  }

  final subject = original.decodeSubject() ?? '';
  switch (mode) {
    case ComposeMode.reply:
    case ComposeMode.replyAll:
      final sender = (original.replyTo?.isNotEmpty ?? false) ? original.replyTo : original.from;
      var to = _emails(sender);
      var cc = <String>[];
      if (mode == ComposeMode.replyAll) {
        to = _unique([...to, ..._emails(original.to)], me);
        // Als het originele bericht van mezelf kwam, blijven de oorspronkelijke ontvangers over.
        cc = _unique(_emails(original.cc), {...me, ...to});
      }
      return ComposeDraft(
        to: to,
        cc: cc,
        subject: MessageBuilder.createReplySubject(subject),
        body: '\n\n$sigPart${_quote(original)}',
      );
    case ComposeMode.forward:
      return ComposeDraft(
        subject: MessageBuilder.createForwardSubject(subject),
        body: '\n\n$sigPart${_forwardHeader(original)}\n\n${originalText(original)}',
        attachments: extractAttachments(original),
      );
    case ComposeMode.draft:
      return ComposeDraft(
        to: _emails(original.to),
        cc: _emails(original.cc),
        bcc: _emails(original.bcc),
        subject: subject,
        body: originalText(original),
        attachments: extractAttachments(original),
      );
    case ComposeMode.compose:
      throw StateError('onbereikbaar');
  }
}

/// Bouwt het uitgaande bericht. Bij [isDraft] blijft Bcc in de headers staan
/// (zodat het concept volledig terugkomt); bij versturen nooit.
MimeMessage buildOutgoing({
  required MailAccount account,
  required List<String> to,
  List<String> cc = const [],
  List<String> bcc = const [],
  required String subject,
  required String body,
  List<OutgoingAttachment> attachments = const [],
  MimeMessage? inReplyTo,
  bool isDraft = false,
}) {
  final name = account.displayName.trim();
  final from = MailAddress(name.isEmpty ? null : name, account.email);
  final builder = inReplyTo != null
      ? MessageBuilder.prepareReplyToMessage(inReplyTo, from, replyAll: false)
      : MessageBuilder();
  builder
    ..from = [from]
    ..to = to.map((e) => MailAddress(null, e)).toList()
    ..cc = cc.map((e) => MailAddress(null, e)).toList()
    ..bcc = isDraft && bcc.isNotEmpty ? bcc.map((e) => MailAddress(null, e)).toList() : null
    ..subject = subject;
  if (attachments.isEmpty) {
    builder.text = body;
  } else {
    builder.addTextPlain(body);
    for (final a in attachments) {
      builder.addBinary(a.data, a.mediaType, filename: a.name);
    }
  }
  return builder.buildMimeMessage();
}

/// "12 kB", "1,4 MB".
String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} kB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB';
}
