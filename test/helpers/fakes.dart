import 'dart:typed_data';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter/widgets.dart';
import 'package:mail_client/main.dart';
import 'package:mail_client/models/app_settings.dart';
import 'package:mail_client/models/mail_account.dart';
import 'package:mail_client/services/account_store.dart';
import 'package:mail_client/services/compose_logic.dart';
import 'package:mail_client/services/mail_service.dart';
import 'package:mail_client/services/new_mail.dart';
import 'package:mail_client/services/settings_controller.dart';

MailAccount account(String id, {bool imap = true, String signature = '', String? email}) =>
    MailAccount(
      id: id,
      displayName: 'Gebruiker $id',
      email: email ?? '$id@test.nl',
      signature: signature,
      smtp: ServerConfig(
          host: 'smtp.$id', port: 587, security: ConnectionSecurity.starttls, username: id),
      imap: imap
          ? ServerConfig(
              host: 'imap.$id', port: 993, security: ConnectionSecurity.ssl, username: id)
          : null,
    );

MailFolder folder(String path, FolderRole role) =>
    MailFolder(encodedPath: path, path: path, name: path, separator: '/', role: role);

final standardFolders = [
  MailFolder.inbox,
  folder('Archive', FolderRole.archive),
  folder('Trash', FolderRole.trash),
  folder('Drafts', FolderRole.drafts),
];

/// Een bericht zoals de lijst het krijgt (alleen headers + vlaggen).
MimeMessage message({
  required int uid,
  String subject = 'Onderwerp',
  String fromName = 'Afzender',
  String fromEmail = 'afzender@voorbeeld.nl',
  List<String> to = const ['ik@test.nl'],
  List<String> cc = const [],
  DateTime? date,
  bool seen = false,
  bool flagged = false,
  String text = 'Hallo daar',
  List<(String, String)> attachments = const [],
}) {
  final b = MessageBuilder()
    ..from = [MailAddress(fromName, fromEmail)]
    ..to = to.map((e) => MailAddress(null, e)).toList()
    ..cc = cc.isEmpty ? null : cc.map((e) => MailAddress(null, e)).toList()
    ..subject = subject
    ..date = date ?? DateTime(2026, 12, 1, 10, uid);
  if (attachments.isEmpty) {
    b.text = text;
  } else {
    b.addTextPlain(text);
    for (final (name, content) in attachments) {
      b.addBinary(Uint8List.fromList(content.codeUnits), MediaType.guessFromFileName(name),
          filename: name);
    }
  }
  // Render en parse opnieuw, zoals een bericht dat van de server komt.
  final m = MimeMessage.parseFromText(b.buildMimeMessage().renderMessage())
    ..uid = uid
    ..flags = <String>[];
  m.isSeen = seen;
  m.isFlagged = flagged;
  return m;
}

class FakeStore extends AccountStore {
  List<MailAccount> accounts;
  final List<SentMail> sent = [];
  FakeStore(this.accounts);

  @override
  Future<List<MailAccount>> loadAccounts() async => [...accounts];

  @override
  Future<void> saveAccount(MailAccount account) async {
    final i = accounts.indexWhere((a) => a.id == account.id);
    i >= 0 ? accounts[i] = account : accounts.add(account);
  }

  @override
  Future<void> deleteAccount(String id) async => accounts.removeWhere((a) => a.id == id);

  @override
  Future<List<SentMail>> loadSent(String accountId) async =>
      sent.where((m) => m.accountId == accountId).toList();

  @override
  Future<void> addSent(SentMail mail) async => sent.add(mail);
}

/// Neppe mailserver in het geheugen; registreert elke aanroep in [log].
class FakeMailService extends MailService {
  /// Berichten per "host|map".
  final Map<String, List<MimeMessage>> boxes = {};
  final List<String> log = [];
  final List<MimeMessage> savedDrafts = [];
  final List<Map<String, Object?>> sentMails = [];

  /// Berichten zoals ze na versleutelen de deur uit gaan.
  final List<MimeMessage> wireMessages = [];
  Object? failWith;

  void put(MailAccount a, String path, List<MimeMessage> msgs) =>
      boxes['${a.imap!.host}|$path'] = msgs;

  List<MimeMessage> _box(ServerConfig cfg, String path) =>
      boxes.putIfAbsent('${cfg.host}|$path', () => []);

  void _check() {
    if (failWith != null) throw failWith!;
  }

  @override
  Future<List<MailFolder>> listFolders(ServerConfig cfg) async {
    log.add('listFolders ${cfg.host}');
    return standardFolders;
  }

  @override
  Future<List<MimeMessage>> fetchFolder(ServerConfig cfg, String encodedPath,
      {int count = 50}) async {
    log.add('fetch ${cfg.host} $encodedPath $count');
    _check();
    final list = [..._box(cfg, encodedPath)]
      ..sort((a, b) => (b.uid ?? 0).compareTo(a.uid ?? 0));
    return list.take(count).toList();
  }

  @override
  Future<MimeMessage?> fetchFull(ServerConfig cfg, String encodedPath, int uid) async {
    log.add('fetchFull $encodedPath $uid');
    final m = _box(cfg, encodedPath).where((m) => m.uid == uid).firstOrNull;
    m?.isSeen = true;
    return m;
  }

  @override
  Future<void> setSeen(ServerConfig cfg, String encodedPath, int uid, bool seen) async {
    log.add('seen $encodedPath $uid $seen');
    _check();
  }

  @override
  Future<void> setFlagged(ServerConfig cfg, String encodedPath, int uid, bool flagged) async {
    log.add('flag $encodedPath $uid $flagged');
    _check();
  }

  @override
  Future<bool> deleteMessage(ServerConfig cfg, String encodedPath, int uid) async {
    log.add('delete ${cfg.host} $encodedPath $uid');
    _check();
    _box(cfg, encodedPath).removeWhere((m) => m.uid == uid);
    return true;
  }

  @override
  Future<void> archiveMessage(ServerConfig cfg, String encodedPath, int uid) async {
    log.add('archive $encodedPath $uid');
    _check();
    _box(cfg, encodedPath).removeWhere((m) => m.uid == uid);
  }

  @override
  Future<void> moveMessage(ServerConfig cfg, String fromPath, int uid, String toPath) async {
    log.add('move $fromPath $uid $toPath');
  }

  @override
  Future<List<MimeMessage>> search(ServerConfig cfg, String encodedPath, String query,
      {int count = 50}) async {
    log.add('search ${cfg.host} $encodedPath $query');
    final q = query.toLowerCase();
    return _box(cfg, encodedPath)
        .where((m) =>
            (m.decodeSubject() ?? '').toLowerCase().contains(q) ||
            (m.from?.first.email ?? '').toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<void> saveDraft(ServerConfig cfg, MimeMessage message, {int? replaceUid}) async {
    log.add('saveDraft replace=$replaceUid');
    _check();
    savedDrafts.add(message);
  }

  @override
  Future<void> deleteDraft(ServerConfig cfg, String encodedPath, int uid) async {
    log.add('deleteDraft $encodedPath $uid');
  }

  @override
  Future<void> send({
    required MailAccount account,
    required List<String> to,
    List<String> cc = const [],
    List<String> bcc = const [],
    required String subject,
    required String body,
    MimeMessage? replyTo,
    List<OutgoingAttachment> attachments = const [],
    MessageTransform? transform,
  }) async {
    log.add('send');
    _check();
    if (transform != null) {
      wireMessages.add(await transform(buildOutgoing(
          account: account,
          to: to,
          cc: cc,
          subject: subject,
          body: body,
          attachments: attachments)));
    }
    sentMails.add({
      'to': to,
      'cc': cc,
      'bcc': bcc,
      'subject': subject,
      'body': body,
      'replyTo': replyTo,
      'attachments': attachments.map((a) => a.name).toList(),
    });
  }

  @override
  Future<NewMailResult> checkInbox(ServerConfig cfg, InboxState? previous) async {
    log.add('checkInbox ${cfg.host}');
    final unseen = _box(cfg, 'INBOX').where((m) => !m.isSeen).toList();
    final highest = _box(cfg, 'INBOX').fold<int>(0, (h, m) => (m.uid ?? 0) > h ? m.uid! : h);
    return computeNewMail(
        previous: previous, uidValidity: 1, highestUid: highest, unseen: unseen);
  }
}

/// De app zoals in productie (thema + instellingen), met een vervangend startscherm.
Widget testApp(Widget home, {SettingsController? settings}) => MailClientApp(
      settings: settings ?? SettingsController(const AppSettings()),
      home: home,
    );
