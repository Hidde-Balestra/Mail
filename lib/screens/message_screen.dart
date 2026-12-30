import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/mail_account.dart';
import '../services/attachment_cache.dart';
import '../services/compose_logic.dart';
import '../services/inline_images.dart';
import '../services/mail_checks.dart';
import '../services/mail_service.dart';
import '../services/notifications.dart';
import '../services/pgp_service.dart';
import '../services/settings_controller.dart';
import '../widgets/mail_body.dart';
import 'compose_screen.dart';
import 'pgp_screen.dart';

/// Wat het berichtscherm bij sluiten aan de lijst teruggeeft.
enum MessageOutcome {
  /// Niets veranderd dat herladen vereist.
  none,

  /// Vlaggen of map veranderd: lijst herladen.
  changed,

  /// Verwijderen (de lijst doet dat, met "Ongedaan maken").
  delete,

  /// Archiveren (idem).
  archive,
}

/// Toont één bericht uit een IMAP-map.
class MessageScreen extends StatefulWidget {
  final MailAccount account;
  final MailFolder folder;
  final List<MailFolder> folders;
  final MimeMessage header;
  final MailService? service;

  /// Of meldingen op dit platform kunnen (alleen Android); vervangbaar in tests.
  final bool? notificationsSupported;
  final PgpService? pgp;

  /// Verstuurt het afmeldverzoek; vervangbaar in tests.
  final Future<void> Function(Uri uri) oneClickUnsubscribe;

  const MessageScreen({
    super.key,
    required this.account,
    required this.folder,
    required this.folders,
    required this.header,
    this.service,
    this.notificationsSupported,
    this.pgp,
    this.oneClickUnsubscribe = postOneClickUnsubscribe,
  });

  @override
  State<MessageScreen> createState() => _MessageScreenState();
}

class _MessageScreenState extends State<MessageScreen> {
  MimeMessage? _message;
  String? _error;
  late final MailService _service = widget.service ?? MailService();

  late final PgpService _pgp = widget.pgp ?? PgpService();

  /// Zoals het van de server kwam; [_message] is de ontsleutelde versie.
  MimeMessage? _received;
  PgpOpened? _opened;
  String? _pgpError;
  AuthResult _auth = const AuthResult(AuthVerdict.unknown);
  List<String> _warnings = const [];
  UnsubscribeOption? _unsubscribe;
  bool _unsubscribed = false;
  List<ContentInfo> _attachments = const [];

  /// Publieke sleutel die met de mail is meegestuurd.
  String? _attachedKey;

  bool get _encrypted => _opened?.encrypted ?? false;

  /// Bij inline PGP zitten de bijlagen nog in het oorspronkelijke bericht.
  MimeMessage get _attachmentSource => (_opened?.inline ?? false) ? _received! : _message!;

  /// Eigen verzonden mail en concepten hoeven niet gecontroleerd te worden.
  bool get _isIncoming =>
      widget.folder.role != FolderRole.sent && widget.folder.role != FolderRole.drafts;

  /// Of er iets veranderd is waarvoor de lijst moet herladen.
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final uid = widget.header.uid;
    if (uid == null) {
      setState(() => _error = 'Bericht heeft geen UID');
      return;
    }
    try {
      final m = await _service.fetchFull(widget.account.imap!, widget.folder.encodedPath, uid);
      PgpOpened? opened;
      String? pgpError;
      if (m != null) {
        try {
          opened = await _pgp.open(m, widget.account);
        } on PgpException catch (e) {
          pgpError = e.message;
        } catch (e) {
          pgpError = 'PGP-bericht openen is mislukt: $e';
        }
      }
      if (!mounted) return;
      setState(() {
        _received = m;
        _opened = opened;
        _pgpError = pgpError;
        _message = opened?.message ?? m;
        if (m == null) return;
        _attachments = pgpError == null ? visibleAttachments(_attachmentSource) : const [];
        _attachedKey = _findAttachedKey();
        if (_isIncoming) {
          _auth = checkAuthentication(m, imapHost: serverHostOf(widget.account));
          _warnings = senderWarnings(m);
          _unsubscribe = unsubscribeOption(m);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = describeMailError(e));
    }
  }

  String? _findAttachedKey() {
    for (final i in _attachments) {
      final isKey = i.contentType?.mediaType.text.toLowerCase() == 'application/pgp-keys' ||
          (i.fileName ?? '').toLowerCase().endsWith('.asc');
      if (!isKey) continue;
      final part = _attachmentSource.getPart(i.fetchId);
      final key = part == null ? null : findPublicKey(armoredText(part));
      if (key != null) return key;
    }
    return null;
  }

  @override
  void dispose() {
    AttachmentCache.clear(olderThan: const Duration(hours: 1));
    super.dispose();
  }

  Future<void> _doUnsubscribe() async {
    final option = _unsubscribe!;
    final messenger = ScaffoldMessenger.of(context);
    final how = switch (option.method) {
      UnsubscribeMethod.oneClick => 'De app stuurt een afmeldverzoek naar ${option.target}.',
      UnsubscribeMethod.mail => 'De app stuurt een afmeldmail naar ${option.target}.',
      UnsubscribeMethod.website => 'De afmeldpagina op ${option.target} wordt geopend.',
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Afmelden?'),
        content: Text([
          how,
          'De afzender ziet daardoor dat je adres in gebruik is. Doe dit alleen bij afzenders '
              'die je kent; markeer echte spam liever als spam.',
          if (_auth.verdict != AuthVerdict.verified)
            'Let op: het is niet bevestigd dat deze mail echt van de afzender komt.',
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Afmelden')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      switch (option.method) {
        case UnsubscribeMethod.oneClick:
          await widget.oneClickUnsubscribe(option.uri);
        case UnsubscribeMethod.mail:
          final mail = unsubscribeMail(option.uri);
          await _service.send(
              account: widget.account, to: [mail.to], subject: mail.subject, body: mail.body);
        case UnsubscribeMethod.website:
          await launchUrl(option.uri, mode: LaunchMode.externalApplication);
          return;
      }
      if (mounted) setState(() => _unsubscribed = true);
      messenger.showSnackBar(const SnackBar(content: Text('Afmeldverzoek verstuurd')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Afmelden mislukt: ${describeMailError(e)}'),
        action: option.method == UnsubscribeMethod.oneClick
            ? SnackBarAction(
                label: 'Website',
                onPressed: () => launchUrl(option.uri, mode: LaunchMode.externalApplication))
            : null,
      ));
    }
  }

  void _showAuthDetails() => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(_authLabel),
          content: Text([
            switch (_auth.verdict) {
              AuthVerdict.verified => 'Je mailserver heeft bevestigd dat deze mail echt van het '
                  'domein van de afzender komt. Dat zegt niets over de bedoelingen van de afzender.',
              AuthVerdict.failed => 'De controle van je mailserver is mislukt. De mail is '
                  'mogelijk vervalst. Klik nergens op en geef geen gegevens door.',
              AuthVerdict.unconfirmed => 'Je mailserver kon niet bevestigen dat deze mail echt '
                  'van het domein van de afzender komt. Dat gebeurt ook bij slecht ingestelde of '
                  'doorgestuurde mail.',
              AuthVerdict.unknown => 'Je mailserver geeft geen betrouwbare uitslag door, dus de '
                  'app kan de afzender niet controleren.',
            },
            if (_auth.methods.isNotEmpty)
              _auth.methods.entries.map((e) => '${e.key.toUpperCase()}: ${e.value}').join('\n'),
          ].join('\n\n')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Sluiten')),
          ],
        ),
      );

  String get _authLabel => switch (_auth.verdict) {
        AuthVerdict.verified => 'Afzender bevestigd',
        AuthVerdict.failed => 'Mogelijk vervalst',
        AuthVerdict.unconfirmed => 'Afzender niet bevestigd',
        AuthVerdict.unknown => 'Afzender niet gecontroleerd',
      };

  String get _pgpLabel {
    final signature = switch (_opened!.signature) {
      PgpSignature.valid => 'handtekening klopt',
      PgpSignature.invalid => 'handtekening klopt NIET',
      PgpSignature.none => 'niet ondertekend',
      PgpSignature.unknownKey => 'handtekening niet gecontroleerd: geen sleutel van afzender',
    };
    return _encrypted ? 'Versleuteld · $signature' : 'PGP: $signature';
  }

  /// Labels onder de afzender: echtheid, PGP, afmelden.
  Widget _statusChips() {
    final scheme = Theme.of(context).colorScheme;
    final failed = _auth.verdict == AuthVerdict.failed;
    return Wrap(
      spacing: 8,
      children: [
        if (_isIncoming)
          ActionChip(
            avatar: Icon(
                switch (_auth.verdict) {
                  AuthVerdict.verified => Icons.verified_outlined,
                  AuthVerdict.failed => Icons.gpp_bad_outlined,
                  _ => Icons.help_outline,
                },
                size: 16,
                color: failed ? scheme.onErrorContainer : null),
            backgroundColor: failed ? scheme.errorContainer : null,
            label: Text(_authLabel),
            onPressed: _showAuthDetails,
          ),
        if (_opened != null)
          Chip(
            avatar: Icon(_encrypted ? Icons.lock : Icons.draw_outlined, size: 16),
            backgroundColor:
                _opened!.signature == PgpSignature.invalid ? scheme.errorContainer : null,
            label: Text(_pgpLabel, softWrap: true, maxLines: 2),
          ),
        if (_attachedKey != null && _isIncoming)
          ActionChip(
            avatar: const Icon(Icons.key_outlined, size: 16),
            label: const Text('PGP-sleutel toevoegen'),
            onPressed: () => confirmContactKey(context, _pgp, _attachedKey!),
          ),
        if (_unsubscribe != null)
          ActionChip(
            avatar: const Icon(Icons.unsubscribe_outlined, size: 16),
            label: Text(_unsubscribed ? 'Afmelding verstuurd' : 'Afmelden'),
            onPressed: _unsubscribed ? null : _doUnsubscribe,
          ),
      ],
    );
  }

  /// fetchId van de bijlage die nu geopend wordt.
  String? _opening;

  /// Slaat de bijlage op in een tijdelijke map en opent hem met een app
  /// op het toestel (PDF-lezer, galerij, ...).
  Future<void> _openAttachment(ContentInfo info) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _opening = info.fetchId);
    try {
      final part = _attachmentSource.getPart(info.fetchId);
      final data = part?.decodeContentBinary();
      if (data == null) {
        messenger.showSnackBar(
            const SnackBar(content: Text('Bijlage kon niet worden gelezen')));
        return;
      }
      // Per bericht een eigen map, zodat bijlagen met dezelfde naam niet botsen.
      final file = await AttachmentCache.write(
          '${widget.header.uid ?? 0}_${info.fetchId.replaceAll('.', '_')}',
          _safeFileName(info),
          data);

      final result = await OpenFilex.open(file.path,
          type: info.contentType?.mediaType.text);
      if (result.type != ResultType.done) {
        messenger.showSnackBar(SnackBar(
          content: Text(result.type == ResultType.noAppToOpen
              ? 'Geen app gevonden om dit bestand te openen'
              : 'Openen mislukt: ${result.message}'),
        ));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Openen mislukt: $e')));
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  /// Bestandsnaam zonder pad-tekens of andere ongeldige tekens.
  static String _safeFileName(ContentInfo info) {
    var name = (info.fileName ?? '').replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
    name = name.replaceAll(RegExp(r'^\.+'), '');
    if (name.isEmpty) {
      final sub = info.contentType?.mediaType.sub.name ?? 'bin';
      name = 'bijlage.$sub';
    }
    return name;
  }

  bool get _hasArchive =>
      widget.folders.any((f) => f.role == FolderRole.archive) &&
      widget.folder.role != FolderRole.archive;

  void _close(MessageOutcome outcome) => Navigator.pop(context, outcome);

  Future<void> _setSenderMuted(String sender, bool muted) async {
    await SettingsScope.read(context).setSenderMuted(sender, muted);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(muted ? 'Geen meldingen meer van $sender' : 'Meldingen weer aan voor $sender')));
  }

  Future<void> _delete() async {
    if (_isPermanentDelete || SettingsScope.read(context).value.confirmDelete) {
      final ok = await confirmDeleteDialog(context, permanent: _isPermanentDelete);
      if (ok != true || !mounted) return;
    }
    _close(MessageOutcome.delete);
  }

  bool get _isPermanentDelete =>
      widget.folder.role == FolderRole.trash ||
      !widget.folders.any((f) => f.role == FolderRole.trash);

  Future<void> _move() async {
    final targets =
        widget.folders.where((f) => f.encodedPath != widget.folder.encodedPath).toList();
    final target = await showModalBottomSheet<MailFolder>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.7),
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Verplaatsen naar', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              for (final f in targets)
                ListTile(
                  contentPadding: EdgeInsets.only(left: 16.0 + 20 * f.depth, right: 16),
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(f.displayName),
                  onTap: () => Navigator.pop(c, f),
                ),
            ],
          ),
        ),
      ),
    );
    if (target == null || !mounted) return;
    await _run(
      () => _service.moveMessage(widget.account.imap!, widget.folder.encodedPath,
          widget.header.uid!, target.encodedPath),
      'Verplaatst naar ${target.displayName}',
    );
  }

  Future<void> _toggleFlag() async {
    final flagged = !widget.header.isFlagged;
    setState(() {
      widget.header.isFlagged = flagged;
      _message?.isFlagged = flagged;
    });
    try {
      await _service.setFlagged(
          widget.account.imap!, widget.folder.encodedPath, widget.header.uid!, flagged);
      _changed = true;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        widget.header.isFlagged = !flagged;
        _message?.isFlagged = !flagged;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(describeMailError(e))));
    }
  }

  Future<void> _markUnread() async {
    await _run(() async {
      await _service.setSeen(
          widget.account.imap!, widget.folder.encodedPath, widget.header.uid!, false);
      widget.header.isSeen = false;
      return null;
    }, 'Gemarkeerd als ongelezen');
  }

  /// Voert een actie uit, toont feedback en sluit het scherm bij succes.
  Future<void> _run(Future<Object?> Function() action, String done) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      messenger.showSnackBar(SnackBar(content: Text(done)));
      if (mounted) _close(MessageOutcome.changed);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(describeMailError(e))));
    }
  }

  Future<void> _compose(ComposeMode mode) async {
    final sent = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => ComposeScreen(
          account: widget.account,
          mode: mode,
          original: _message,
          draftPath: mode == ComposeMode.draft ? widget.folder.encodedPath : null,
          draftUid: mode == ComposeMode.draft ? widget.header.uid : null,
          service: widget.service,
          pgp: widget.pgp,
          encrypted: _encrypted,
        ),
      ),
    );
    // Een concept dat verstuurd of opnieuw opgeslagen is, staat niet meer op deze plek.
    if (sent == true && mode == ComposeMode.draft && mounted) {
      _close(MessageOutcome.changed);
    }
  }

  /// Meer dan één andere ontvanger: dan is "Allen beantwoorden" zinvol.
  bool get _canReplyAll {
    final m = _message;
    if (m == null) return false;
    final me = widget.account.email.toLowerCase();
    final others = {
      ...?m.to?.map((a) => a.email.toLowerCase()),
      ...?m.cc?.map((a) => a.email.toLowerCase()),
    }..remove(me);
    return others.length > 1 || (others.length == 1 && m.from?.firstOrNull?.email.toLowerCase() != me);
  }

  @override
  Widget build(BuildContext context) {
    final m = _message ?? widget.header;
    final date = m.decodeDate();
    final settings = SettingsScope.of(context).value;
    final sender = m.from?.firstOrNull?.email;
    final isDraft = widget.folder.role == FolderRole.drafts;
    final ready = _message != null && _pgpError == null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close(_changed ? MessageOutcome.changed : MessageOutcome.none);
      },
      child: Scaffold(
        appBar: AppBar(
          actions: [
            if (isDraft)
              IconButton(
                tooltip: 'Concept bewerken',
                icon: const Icon(Icons.edit),
                onPressed: ready ? () => _compose(ComposeMode.draft) : null,
              )
            else ...[
              IconButton(
                tooltip: 'Beantwoorden',
                icon: const Icon(Icons.reply),
                onPressed: ready ? () => _compose(ComposeMode.reply) : null,
              ),
              if (_canReplyAll)
                IconButton(
                  tooltip: 'Allen beantwoorden',
                  icon: const Icon(Icons.reply_all),
                  onPressed: () => _compose(ComposeMode.replyAll),
                ),
              IconButton(
                tooltip: 'Doorsturen',
                icon: const Icon(Icons.forward),
                onPressed: ready ? () => _compose(ComposeMode.forward) : null,
              ),
            ],
            IconButton(
              tooltip: m.isFlagged ? 'Ster verwijderen' : 'Ster toevoegen',
              icon: Icon(m.isFlagged ? Icons.star : Icons.star_border,
                  color: m.isFlagged ? Colors.amber : null),
              onPressed: widget.header.uid == null ? null : _toggleFlag,
            ),
            IconButton(
              tooltip: 'Verwijderen',
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            ),
            PopupMenuButton<String>(
              tooltip: 'Meer',
              onSelected: (v) => switch (v) {
                'unread' => _markUnread(),
                'move' => _move(),
                'archive' => _close(MessageOutcome.archive),
                'mute' => _setSenderMuted(sender!, !settings.isSenderMuted(sender)),
                _ => null,
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'unread', child: Text('Markeren als ongelezen')),
                if (_hasArchive) const PopupMenuItem(value: 'archive', child: Text('Archiveren')),
                if (widget.folders.length > 1)
                  const PopupMenuItem(value: 'move', child: Text('Verplaatsen...')),
                if (sender != null &&
                    !isDraft &&
                    (widget.notificationsSupported ?? MailNotifications.supported))
                  PopupMenuItem(
                    value: 'mute',
                    // Een gedempt domein zet je weer aan via de instellingen.
                    enabled: !settings.isDomainMuted(sender),
                    child: Text(settings.isDomainMuted(sender)
                        ? 'Meldingen uit voor dit domein'
                        : settings.isSenderMuted(sender)
                            ? 'Meldingen van afzender aanzetten'
                            : 'Geen meldingen van afzender'),
                  ),
              ],
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SelectableText(m.decodeSubject() ?? '(geen onderwerp)',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(child: Text(_initial(m))),
              title: Text(m.from?.firstOrNull?.personalName ??
                  m.from?.firstOrNull?.email ??
                  'Onbekend'),
              subtitle: Text([
                m.from?.firstOrNull?.email ?? '',
                if (m.to?.isNotEmpty ?? false) 'aan ${m.to!.map((a) => a.email).join(', ')}',
                if (m.cc?.isNotEmpty ?? false) 'cc ${m.cc!.map((a) => a.email).join(', ')}',
              ].join('\n')),
              trailing: date == null
                  ? null
                  : Text(DateFormat('d MMM yyyy\nHH:mm').format(date.toLocal()),
                      textAlign: TextAlign.right),
            ),
            if (_message != null) _statusChips(),
            const Divider(),
            if (_error != null)
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
            else if (_message == null)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_pgpError != null)
              WarningCard([_pgpError!])
            else ...[
              if (_warnings.isNotEmpty) WarningCard(_warnings),
              MailBody(
                message: _message!,
                // Bij versleutelde mail nooit vanzelf iets van internet halen.
                autoLoadImages: !_encrypted && settings.shouldLoadImagesFrom(sender),
                textScale: settings.mailTextScale,
                onTrustSender: sender == null
                    ? null
                    : () => SettingsScope.read(context).trustSender(sender),
                onMailto: (address) => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ComposeScreen(
                        account: widget.account, initialTo: address, service: widget.service),
                  ),
                ),
              ),
              if (_attachments.isNotEmpty) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final info in _attachments)
                      ActionChip(
                        avatar: _opening == info.fetchId
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.attach_file, size: 16),
                        label: Text(info.fileName ?? 'bijlage'),
                        onPressed: _opening != null ? null : () => _openAttachment(info),
                      ),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  String _initial(MimeMessage m) {
    final s = m.from?.firstOrNull?.personalName ?? m.from?.firstOrNull?.email ?? '?';
    return s.isEmpty ? '?' : s[0].toUpperCase();
  }
}

/// Vraagt bevestiging voor verwijderen.
Future<bool?> confirmDeleteDialog(BuildContext context, {bool permanent = false}) =>
    showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(permanent ? 'Definitief verwijderen?' : 'Bericht verwijderen?'),
        content: Text(permanent
            ? 'Het bericht wordt definitief van de server verwijderd.'
            : 'Het bericht wordt naar de Prullenbak verplaatst.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Verwijderen')),
        ],
      ),
    );

