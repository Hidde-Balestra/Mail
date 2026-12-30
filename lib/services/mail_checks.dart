import 'dart:io';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;

import '../models/mail_account.dart';
import 'domains.dart';

// ------------------------------------------------------------- phishing

/// Waarschuwingen over de afzender: een antwoordadres bij een ander domein, of
/// een weergavenaam die een ander e-mailadres voorwendt.
List<String> senderWarnings(MimeMessage m) {
  final from = m.from?.firstOrNull;
  final fromDomain = emailDomain(from?.email);
  if (from == null || fromDomain == null) return const [];
  final result = <String>[];

  final claimed = RegExp(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+').firstMatch(from.personalName ?? '');
  final claimedDomain = emailDomain(claimed?.group(0));
  if (claimedDomain != null && !sameDomain(claimedDomain, fromDomain)) {
    result.add('De naam van de afzender noemt ${claimed!.group(0)}, '
        'maar de mail komt van ${from.email}.');
  }

  for (final r in m.replyTo ?? const <MailAddress>[]) {
    final d = emailDomain(r.email);
    if (d != null && !sameDomain(d, fromDomain)) {
      result.add('Antwoorden gaan naar ${r.email}, een ander domein dan de afzender.');
      break;
    }
  }
  return result;
}

// ------------------------------------------------------------- echtheid

enum AuthVerdict {
  /// Het domein van de afzender is bevestigd.
  verified,

  /// De controle door de mailserver is mislukt.
  failed,

  /// Wel gecontroleerd, maar niets dat het afzenderdomein bevestigt.
  unconfirmed,

  /// De mailserver geeft geen (betrouwbare) uitslag door.
  unknown,
}

class AuthResult {
  final AuthVerdict verdict;

  /// Uitslag per methode, bijv. `{'spf': 'pass', 'dkim': 'pass', 'dmarc': 'pass'}`.
  final Map<String, String> methods;
  const AuthResult(this.verdict, [this.methods = const {}]);
}

/// Verwijdert (geneste) commentaren `(...)` uit een headerwaarde.
String _stripComments(String s) {
  final out = StringBuffer();
  var depth = 0;
  for (final c in s.split('')) {
    if (c == '(') {
      depth++;
    } else if (c == ')') {
      if (depth > 0) depth--;
    } else if (depth == 0) {
      out.write(c);
    }
  }
  return out.toString();
}

/// Leest de uitslag van SPF, DKIM en DMARC zoals de eigen mailserver die in
/// `Authentication-Results` heeft gezet.
///
/// Iedereen kan zo'n header meesturen. Daarom telt alleen een header waarvan de
/// server-id bij de eigen mailserver hoort: de IMAP-server, of de server die het
/// bericht als laatste ontving (de bovenste `Received`, die een afzender niet
/// kan vervalsen). Servers horen meegestuurde headers met hun eigen id te
/// verwijderen (RFC 8601).
AuthResult checkAuthentication(MimeMessage m, {required String imapHost}) {
  final trusted = {registrableDomain(imapHost)};
  if (trusted.contains('gmail.com')) trusted.add('google.com');
  final received = m.getHeader('received')?.firstOrNull?.value ?? '';
  final by = RegExp(r'(?:^|\s)by\s+([^\s;()]+)').firstMatch(_stripComments(received))?.group(1);
  if (by != null) trusted.add(registrableDomain(by));

  final methods = <String, String>{};
  final fromDomain = emailDomain(m.from?.firstOrNull?.email);
  var aligned = false;

  bool matchesFrom(String? value) {
    if (value == null || fromDomain == null) return false;
    return sameDomain(emailDomain(value) ?? value.replaceAll('@', ''), fromDomain);
  }

  for (final h in m.getHeader('authentication-results') ?? const <Header>[]) {
    final parts = _stripComments(h.value ?? '').split(';').map((p) => p.trim()).toList();
    final id = parts.first.split(RegExp(r'\s+')).first;
    if (id.isEmpty || id.contains('=') || !trusted.contains(registrableDomain(id))) continue;
    // De bovenste header is de nieuwste en gaat voor.
    final inThisHeader = <String, String>{};
    for (final p in parts.skip(1)) {
      final r = RegExp(r'^(spf|dkim|dmarc)\s*=\s*(\w+)', caseSensitive: false).firstMatch(p);
      if (r == null) continue;
      final method = r.group(1)!.toLowerCase(), value = r.group(2)!.toLowerCase();
      if (methods.containsKey(method)) continue;
      String? prop(String name) =>
          RegExp('(?:^|\\s)${RegExp.escape(name)}\\s*=\\s*"?([^\\s";]+)', caseSensitive: false)
              .firstMatch(p)
              ?.group(1);
      // Meerdere DKIM-handtekeningen: één geldige is genoeg.
      if (inThisHeader[method] != 'pass') inThisHeader[method] = value;
      if (value == 'pass' &&
          (method == 'dkim' && matchesFrom(prop('header.d') ?? prop('header.i')) ||
              method == 'spf' && matchesFrom(prop('smtp.mailfrom')))) {
        aligned = true;
      }
    }
    methods.addAll(inThisHeader);
  }

  if (methods.isEmpty) return const AuthResult(AuthVerdict.unknown);
  final dmarc = methods['dmarc'];
  final verdict = dmarc == 'pass'
      ? AuthVerdict.verified
      : dmarc == 'fail'
          ? AuthVerdict.failed
          : aligned
              ? AuthVerdict.verified
              : AuthVerdict.unconfirmed;
  return AuthResult(verdict, methods);
}

// ------------------------------------------------------------- afmelden

enum UnsubscribeMethod { oneClick, mail, website }

class UnsubscribeOption {
  final UnsubscribeMethod method;
  final Uri uri;
  const UnsubscribeOption(this.method, this.uri);

  /// Waar de afmelding heen gaat, om te tonen.
  String get target => method == UnsubscribeMethod.mail ? uri.path : uri.host;
}

/// Hoe je je voor deze mail kunt afmelden (`List-Unsubscribe`), of `null`.
/// Voorkeur: één tik (RFC 8058), dan een mail, dan de website.
UnsubscribeOption? unsubscribeOption(MimeMessage m) {
  final raw = m.getHeaderValue('list-unsubscribe');
  if (raw == null) return null;
  final uris = RegExp(r'<([^>]+)>')
      .allMatches(raw)
      .map((x) => Uri.tryParse(x.group(1)!.replaceAll(RegExp(r'\s'), '')))
      .nonNulls
      .toList();
  final https = uris.where((u) => u.isScheme('https') && u.host.isNotEmpty).firstOrNull;
  final post = (m.getHeaderValue('list-unsubscribe-post') ?? '').replaceAll(' ', '').toLowerCase();
  if (https != null &&
      post == 'list-unsubscribe=one-click' &&
      https.host.contains('.') &&
      !isIpHost(https.host)) {
    return UnsubscribeOption(UnsubscribeMethod.oneClick, https);
  }
  final mail = uris.where((u) => u.isScheme('mailto') && u.path.contains('@')).firstOrNull;
  if (mail != null) return UnsubscribeOption(UnsubscribeMethod.mail, mail);
  final web = https ?? uris.where((u) => u.isScheme('http') && u.host.isNotEmpty).firstOrNull;
  return web == null ? null : UnsubscribeOption(UnsubscribeMethod.website, web);
}

/// Meldt af met één verzoek (RFC 8058): geen cookies, geen User-Agent, en
/// doorverwijzingen worden niet gevolgd. Gooit een exception als het mislukt.
Future<void> postOneClickUnsubscribe(Uri uri) async {
  final client = HttpClient()
    ..userAgent = null
    ..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await client.postUrl(uri);
    req
      ..followRedirects = false
      ..headers.contentType = ContentType('application', 'x-www-form-urlencoded')
      ..write('List-Unsubscribe=One-Click');
    final res = await req.close().timeout(const Duration(seconds: 20));
    await res.drain<void>().timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('antwoord ${res.statusCode}');
    }
  } finally {
    client.close(force: true);
  }
}

/// Onderwerp en tekst voor een afmelding per mail.
({String to, String subject, String body}) unsubscribeMail(Uri mailto) {
  final q = mailto.queryParameters;
  return (
    to: Uri.decodeComponent(mailto.path).split(',').first.trim(),
    subject: q['subject'] ?? 'unsubscribe',
    body: q['body'] ?? 'unsubscribe',
  );
}

/// De mailserver van [account], voor [checkAuthentication].
String serverHostOf(MailAccount account) => account.imap?.host ?? account.smtp.host;
