import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:openpgp/openpgp.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/mail_account.dart';

/// Fout met een tekst die direct aan de gebruiker getoond kan worden.
class PgpException implements Exception {
  final String message;
  const PgpException(this.message);
  @override
  String toString() => message;
}

/// Een publieke sleutel van iemand anders.
class PgpKeyInfo {
  final String publicKey;

  /// Hexadecimaal, hoofdletters, zonder spaties.
  final String fingerprint;
  final List<String> emails;
  const PgpKeyInfo({required this.publicKey, required this.fingerprint, required this.emails});

  /// In groepjes van vier, om te vergelijken.
  String get prettyFingerprint =>
      RegExp('.{1,4}').allMatches(fingerprint).map((m) => m.group(0)).join(' ');

  Map<String, dynamic> toJson() => {'pub': publicKey, 'fp': fingerprint, 'emails': emails};

  factory PgpKeyInfo.fromJson(Map<String, dynamic> j) => PgpKeyInfo(
        publicKey: j['pub'] as String,
        fingerprint: j['fp'] as String,
        emails: (j['emails'] as List).cast<String>(),
      );
}

/// De eigen sleutel van een account, inclusief geheime sleutel.
class PgpOwnKey {
  final PgpKeyInfo info;
  final String privateKey;
  final String passphrase;
  const PgpOwnKey({required this.info, required this.privateKey, required this.passphrase});
}

enum PgpSignature {
  /// Niet ondertekend.
  none,

  /// Ondertekend met de bewaarde sleutel van de afzender.
  valid,

  /// Handtekening klopt niet, of is van een andere sleutel.
  invalid,

  /// Geen sleutel van de afzender om mee te controleren.
  unknownKey,
}

/// Een geopend PGP-bericht.
class PgpOpened {
  /// Het leesbare bericht (ontsleuteld), of het origineel bij alleen ondertekend.
  final MimeMessage message;
  final bool encrypted;
  final PgpSignature signature;

  /// Alleen de tekst was versleuteld ("inline PGP"); bijlagen zitten dan nog in
  /// het oorspronkelijke bericht.
  final bool inline;
  const PgpOpened(this.message, {required this.encrypted, required this.signature, this.inline = false});
}

const _messageHeader = '-----BEGIN PGP MESSAGE-----';
const _publicHeader = '-----BEGIN PGP PUBLIC KEY BLOCK-----';
const _privateHeader = '-----BEGIN PGP PRIVATE KEY BLOCK-----';

// ---------------------------------------------------------------- MIME

/// Splitst een gerenderd bericht in headerregels (met vouwregels) en de rest.
(List<String>, String) _splitHeaders(String text) {
  final end = text.indexOf('\r\n\r\n');
  final head = end < 0 ? text : text.substring(0, end);
  final body = end < 0 ? '' : text.substring(end + 4);
  return (head.split(RegExp(r'\r\n(?![ \t])')).where((l) => l.trim().isNotEmpty).toList(), body);
}

bool _isContentHeader(String line) => line.toLowerCase().startsWith('content-');

/// Het deel dat versleuteld wordt: inhoud en bijlagen, met hun `Content-`-headers.
Uint8List innerEntity(MimeMessage plain) {
  final (headers, body) = _splitHeaders(plain.renderMessage());
  return utf8.encode('${headers.where(_isContentHeader).join('\r\n')}\r\n\r\n$body');
}

/// Verpakt [armored] als PGP/MIME (RFC 3156), met de adressering van [plain].
/// Onderwerp, afzender en ontvangers blijven leesbaar: die heeft de post nodig.
MimeMessage wrapEncrypted(MimeMessage plain, String armored) {
  final (headers, _) = _splitHeaders(plain.renderMessage());
  final outer = headers.where(
      (l) => !_isContentHeader(l) && !l.toLowerCase().startsWith('mime-version:'));
  final r = Random.secure();
  final boundary = 'pgp-${List.generate(24, (_) => r.nextInt(16).toRadixString(16)).join()}';
  final cipher = armored.trim().replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
  return MimeMessage.parseFromText([
    ...outer,
    'MIME-Version: 1.0',
    'Content-Type: multipart/encrypted; protocol="application/pgp-encrypted"; boundary="$boundary"',
    '',
    '--$boundary',
    'Content-Type: application/pgp-encrypted',
    'Content-Description: PGP/MIME version identification',
    '',
    'Version: 1',
    '',
    '--$boundary',
    'Content-Type: application/octet-stream; name="encrypted.asc"',
    'Content-Description: OpenPGP encrypted message',
    'Content-Disposition: inline; filename="encrypted.asc"',
    '',
    cipher,
    '',
    '--$boundary--',
    '',
  ].join('\r\n'));
}

/// De versleutelde tekst in [m], en of die een heel MIME-bericht bevat
/// (PGP/MIME) of alleen platte tekst (inline). `null` als het niet versleuteld is.
({String armored, bool mime})? findCiphertext(MimeMessage m) {
  final leaves = [m, ...m.allPartsFlat].where((p) => p.parts?.isEmpty ?? true).toList();
  String type(MimePart p) => p.mediaType.text.toLowerCase();
  // Ook als een mailserver multipart/encrypted heeft omgezet naar multipart/mixed.
  // Een los .pgp-bestand als bijlage telt niet als versleuteld bericht.
  final isPgpMime = leaves.any((p) => type(p) == 'application/pgp-encrypted');
  for (final p in leaves) {
    final isText = type(p) == 'text/plain';
    if (!isText && !(isPgpMime && type(p) == 'application/octet-stream')) continue;
    final text = armoredText(p).trim();
    if (text.startsWith(_messageHeader)) return (armored: text, mime: !isText);
  }
  return null;
}

/// De inhoud van een deel met PGP-tekst. Bewust als tekst: bij het binair lezen
/// slaat enough_mail quoted-printable over, wat de PGP-tekst zou beschadigen.
String armoredText(MimePart p) => p.decodeContentText() ?? '';

/// Zet de ontsleutelde inhoud terug onder de headers van [outer].
MimeMessage mergeDecrypted(MimeMessage outer, Uint8List inner, {required bool mime}) {
  final headers = StringBuffer();
  for (final h in outer.headers ?? const <Header>[]) {
    if (h.lowerCaseName.startsWith('content-') || h.lowerCaseName == 'mime-version') continue;
    headers.write('${h.name}: ${h.value ?? ''}\r\n');
  }
  headers.write('MIME-Version: 1.0\r\n');
  if (!mime) headers.write('Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n');
  final out = BytesBuilder()..add(utf8.encode(headers.toString()));
  if (mime) {
    // Alleen content-headers uit het versleutelde deel overnemen; de rest
    // (bijv. een herhaald onderwerp) zou dubbele headers geven.
    final norm = _crlf(inner);
    final end = _indexOfBlankLine(norm);
    final (lines, _) = _splitHeaders('${latin1.decode(norm.sublist(0, end))}\r\n\r\n');
    for (final l in lines.where(_isContentHeader)) {
      out.add(latin1.encode('$l\r\n'));
    }
    out
      ..add(const [13, 10])
      ..add(norm.sublist(min(end + 4, norm.length)));
  } else {
    out.add(_crlf(inner));
  }
  return MimeMessage.parseFromData(out.takeBytes())
    ..uid = outer.uid
    ..sequenceId = outer.sequenceId
    ..flags = outer.flags;
}

int _indexOfBlankLine(Uint8List d) {
  for (var i = 0; i + 3 < d.length; i++) {
    if (d[i] == 13 && d[i + 1] == 10 && d[i + 2] == 13 && d[i + 3] == 10) return i;
  }
  return d.length;
}

/// Losse `\n` wordt `\r\n` (sommige programma's versleutelen met Unix-regeleinden,
/// maar de MIME-parser verwacht `\r\n`).
Uint8List _crlf(Uint8List d) {
  final lf = d.indexOf(10);
  if (lf < 0 || (lf > 0 && d[lf - 1] == 13)) return d;
  final out = BytesBuilder();
  for (var i = 0; i < d.length; i++) {
    if (d[i] == 10 && (i == 0 || d[i - 1] != 13)) out.addByte(13);
    out.addByte(d[i]);
  }
  return out.takeBytes();
}

/// Precies de bytes waarover bij `multipart/signed` getekend is, plus de handtekening.
({Uint8List data, String signature})? findDetachedSignature(MimeMessage m) {
  if (m.mediaType.text.toLowerCase() != 'multipart/signed') return null;
  final parts = m.parts;
  if (parts == null || parts.length < 2) return null;
  if (parts[1].mediaType.text.toLowerCase() != 'application/pgp-signature') return null;
  final sig = armoredText(parts[1]);
  final raw = parts[0].mimeData;
  if (raw == null) return null;
  var data = raw is BinaryMimeData ? raw.data : utf8.encode(raw.toString());
  // De regeleinde vóór de scheidingsregel hoort bij die scheidingsregel.
  if (data.length >= 2 && data[data.length - 2] == 13 && data[data.length - 1] == 10) {
    data = data.sublist(0, data.length - 2);
  }
  return (data: data, signature: sig.trim());
}

/// Publieke sleutel in een tekst of bijlage, of `null`.
String? findPublicKey(String text) => RegExp(
        '$_publicHeader[\\s\\S]*?-----END PGP PUBLIC KEY BLOCK-----')
    .firstMatch(text)
    ?.group(0);

// ---------------------------------------------------------------- dienst

/// Sleutelbeheer, versleutelen en ontsleutelen. Geheime sleutels staan in secure
/// storage; publieke sleutels van contacten in de gewone voorkeuren.
class PgpService {
  static const _contactsKey = 'pgp_contacts';
  static const _secure = FlutterSecureStorage();

  /// Sleutel in secure storage (ook gebruikt bij het verwijderen van een account).
  static String storageKey(String accountId) => 'pgp_$accountId';

  Future<PgpOwnKey?> ownKey(String accountId) async {
    final raw = await _secure.read(key: storageKey(accountId));
    if (raw == null) return null;
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return PgpOwnKey(
      info: PgpKeyInfo.fromJson(j['info'] as Map<String, dynamic>),
      privateKey: j['priv'] as String,
      passphrase: j['pass'] as String,
    );
  }

  Future<PgpOwnKey> _saveOwn(String accountId, String privateKey, String passphrase) async {
    final key = PgpOwnKey(
      info: await inspect(await OpenPGP.convertPrivateKeyToPublicKey(privateKey)),
      privateKey: privateKey,
      passphrase: passphrase,
    );
    // Proef: kan deze sleutel echt ondertekenen en zijn eigen berichten lezen?
    final probe = utf8.encode('test');
    final enc = await OpenPGP.encryptBytes(probe, key.info.publicKey, signed: _signer(key));
    await OpenPGP.decryptBytes(enc, privateKey, passphrase, signed: _verifier(key.info));
    await _secure.write(
        key: storageKey(accountId),
        value: jsonEncode(
            {'info': key.info.toJson(), 'priv': privateKey, 'pass': passphrase}));
    return key;
  }

  /// Maakt een nieuwe sleutel (Curve25519) voor [account].
  Future<PgpOwnKey> generate(MailAccount account, String passphrase) async {
    final name = account.displayName.replaceAll(RegExp(r'[<>()\r\n]'), '').trim();
    final pair = await OpenPGP.generate(
      options: Options()
        ..name = name.isEmpty ? account.email : name
        ..email = account.email
        ..passphrase = passphrase
        ..keyOptions = (KeyOptions()
          ..algorithm = Algorithm.EDDSA
          ..curve = Curve.CURVE25519
          ..hash = Hash.SHA256
          ..cipher = Cipher.AES256),
    );
    return _saveOwn(account.id, pair.privateKey, passphrase);
  }

  /// Importeert een bestaande geheime sleutel.
  Future<PgpOwnKey> importOwn(String accountId, String armored, String passphrase) async {
    final m = RegExp('$_privateHeader[\\s\\S]*?-----END PGP PRIVATE KEY BLOCK-----')
        .firstMatch(armored);
    if (m == null) throw const PgpException('Dit is geen geheime PGP-sleutel.');
    try {
      return await _saveOwn(accountId, m.group(0)!, passphrase);
    } on PgpException {
      rethrow;
    } catch (_) {
      throw const PgpException('Sleutel of wachtwoordzin klopt niet, of de sleutel is verlopen.');
    }
  }

  Future<void> deleteOwn(String accountId) => _secure.delete(key: storageKey(accountId));

  /// Leest een publieke sleutel en controleert of ernaar versleuteld kan worden.
  Future<PgpKeyInfo> inspect(String text) async {
    if (text.contains(_privateHeader)) {
      throw const PgpException('Dit is een geheime sleutel. Vraag om de publieke sleutel.');
    }
    final key = findPublicKey(text);
    if (key == null) throw const PgpException('Geen publieke PGP-sleutel gevonden.');
    final PublicKeyMetadata meta;
    try {
      meta = await OpenPGP.getPublicKeyMetadata(key);
      await OpenPGP.encryptBytes(utf8.encode('test'), key);
    } catch (_) {
      throw const PgpException('Deze sleutel is niet te gebruiken (beschadigd, verlopen of ingetrokken).');
    }
    final emails = {
      for (final i in meta.identities)
        if (i.email.contains('@')) i.email.trim().toLowerCase(),
    }.toList();
    return PgpKeyInfo(publicKey: key, fingerprint: _hex(meta.fingerprint), emails: emails);
  }

  /// De bibliotheek geeft de vingerafdruk als decimale bytes ("75:72:1:…").
  static String _hex(String decimal) => decimal
      .split(':')
      .map((b) => int.parse(b).toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();

  /// Sleutels van contacten, per e-mailadres (lowercase).
  Future<Map<String, PgpKeyInfo>> contacts() async {
    final raw = (await SharedPreferences.getInstance()).getString(_contactsKey);
    if (raw == null) return {};
    return (jsonDecode(raw) as Map<String, dynamic>)
        .map((k, v) => MapEntry(k, PgpKeyInfo.fromJson(v as Map<String, dynamic>)));
  }

  Future<void> _saveContacts(Map<String, PgpKeyInfo> all) async =>
      (await SharedPreferences.getInstance())
          .setString(_contactsKey, jsonEncode(all.map((k, v) => MapEntry(k, v.toJson()))));

  Future<void> saveContact(PgpKeyInfo key) async =>
      _saveContacts({...await contacts(), for (final e in key.emails) e: key});

  Future<void> removeContact(String email) async =>
      _saveContacts(await contacts()..remove(email.toLowerCase()));

  Entity _signer(PgpOwnKey k) => Entity()
    ..publicKey = k.info.publicKey
    ..privateKey = k.privateKey
    ..passphrase = k.passphrase;

  Entity _verifier(PgpKeyInfo k) => Entity()..publicKey = k.publicKey;

  /// Adressen waarvoor nog geen sleutel is.
  Future<List<String>> missingKeys(MailAccount account, List<String> recipients) async {
    final known = await contacts();
    return [
      for (final r in recipients)
        if (r.toLowerCase() != account.email.toLowerCase() && !known.containsKey(r.toLowerCase())) r,
    ];
  }

  /// Versleutelt en ondertekent [plain] voor [recipients] én jezelf (anders kun
  /// je je eigen verzonden bericht niet meer lezen). Valt nooit terug op
  /// onversleuteld: ontbreekt er een sleutel, dan volgt een [PgpException].
  Future<MimeMessage> encrypt(
      MimeMessage plain, MailAccount account, List<String> recipients) async {
    final own = await ownKey(account.id);
    if (own == null) throw const PgpException('Dit account heeft nog geen PGP-sleutel.');
    final missing = await missingKeys(account, recipients);
    if (missing.isNotEmpty) {
      throw PgpException('Geen PGP-sleutel van ${missing.join(', ')}.');
    }
    final known = await contacts();
    final keys = {own.info.fingerprint: own.info.publicKey};
    for (final r in recipients) {
      final k = known[r.toLowerCase()];
      if (k != null) keys[k.fingerprint] = k.publicKey;
    }
    try {
      final enc = await OpenPGP.encryptBytes(
        innerEntity(plain),
        keys.values.join('\n'),
        signed: _signer(own),
        options: KeyOptions()
          ..cipher = Cipher.AES256
          ..hash = Hash.SHA256,
      );
      return wrapEncrypted(plain, await OpenPGP.armorEncode('PGP MESSAGE', enc));
    } catch (e) {
      throw PgpException('Versleutelen mislukt: $e');
    }
  }

  /// Ontsleutelt [m] en controleert de handtekening. Geeft `null` als het geen
  /// PGP-bericht is; gooit [PgpException] als het niet te openen is.
  Future<PgpOpened?> open(MimeMessage m, MailAccount account) async {
    final cipher = findCiphertext(m);
    final detached = cipher == null ? findDetachedSignature(m) : null;
    if (cipher == null && detached == null) return null;

    final own = await ownKey(account.id);
    final from = m.from?.firstOrNull?.email.toLowerCase();
    final senderKey =
        from == account.email.toLowerCase() && own != null ? own.info : (await contacts())[from];

    if (cipher == null) {
      return PgpOpened(m, encrypted: false, signature: await _verify(detached!, senderKey));
    }
    if (own == null) {
      throw const PgpException('Dit bericht is versleuteld, maar dit account heeft geen '
          'PGP-sleutel. Stel die in via Instellingen → PGP-versleuteling.');
    }

    Uint8List inner;
    var signature = PgpSignature.unknownKey;
    try {
      final data = (await OpenPGP.armorDecode(cipher.armored)).body;
      if (senderKey == null) {
        inner = await OpenPGP.decryptBytes(data, own.privateKey, own.passphrase);
      } else {
        try {
          inner = await OpenPGP.decryptBytes(data, own.privateKey, own.passphrase,
              signed: _verifier(senderKey));
          signature = PgpSignature.valid;
        } catch (e) {
          // Zonder controle proberen; mislukt dat ook, dan is het niet te lezen.
          inner = await OpenPGP.decryptBytes(data, own.privateKey, own.passphrase);
          signature =
              '$e'.contains('not signed') ? PgpSignature.none : PgpSignature.invalid;
        }
      }
    } catch (_) {
      throw const PgpException('Ontsleutelen is mislukt. Het bericht is beschadigd of '
          'voor een andere sleutel bedoeld.');
    }
    final message = mergeDecrypted(m, inner, mime: cipher.mime);
    if (signature == PgpSignature.none) {
      // Sommige programma's ondertekenen binnen de versleuteling.
      final innerSig = findDetachedSignature(message);
      if (innerSig != null) signature = await _verify(innerSig, senderKey);
    }
    return PgpOpened(message, encrypted: true, signature: signature, inline: !cipher.mime);
  }

  Future<PgpSignature> _verify(
      ({Uint8List data, String signature}) s, PgpKeyInfo? senderKey) async {
    if (senderKey == null) return PgpSignature.unknownKey;
    try {
      return await OpenPGP.verifyBytes(s.signature, s.data, senderKey.publicKey)
          ? PgpSignature.valid
          : PgpSignature.invalid;
    } catch (_) {
      return PgpSignature.invalid;
    }
  }
}
