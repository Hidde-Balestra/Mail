import 'dart:convert';

import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../models/mail_account.dart';
import '../services/account_store.dart';
import '../services/compose_logic.dart';
import '../services/mail_service.dart';
import '../services/pgp_service.dart';
import '../services/photo_metadata.dart';
import '../services/settings_controller.dart';
import 'account_screen.dart';
import 'pgp_screen.dart';

/// Kiest bestanden om bij te voegen (vervangbaar in tests).
typedef AttachmentPicker = Future<List<OutgoingAttachment>> Function();

Future<List<OutgoingAttachment>> _pickWithFilePicker() async {
  final files = await FilePicker.pickFiles(dialogTitle: 'Bijlage toevoegen');
  final result = [
    for (final f in files) OutgoingAttachment.fromFile(f.name, await f.readAsBytes()),
  ];
  // Op Android maakt de bestandskiezer kopieën in de cache; die zijn nu overbodig.
  if (files.isNotEmpty) await FilePicker.clearTemporaryFiles().catchError((_) {});
  return result;
}

class ComposeScreen extends StatefulWidget {
  final MailAccount account;
  final ComposeMode mode;

  /// Het bericht waarop gereageerd wordt, dat doorgestuurd wordt, of het concept.
  final MimeMessage? original;

  /// Vooraf ingevulde ontvanger (bijv. na tik op een mailto:-link).
  final String? initialTo;

  /// Bij [ComposeMode.draft]: waar het concept op de server staat, zodat het
  /// na versturen of opnieuw opslaan wordt opgeruimd.
  final String? draftPath;
  final int? draftUid;

  final MailService? service;
  final AccountStore? store;
  final AttachmentPicker pickAttachments;
  final PgpService? pgp;

  /// Of [original] versleuteld was: dan versleutelen we ook dit bericht, anders
  /// zou het citaat alsnog leesbaar verstuurd worden.
  final bool encrypted;

  const ComposeScreen({
    super.key,
    required this.account,
    this.mode = ComposeMode.compose,
    this.original,
    this.initialTo,
    this.draftPath,
    this.draftUid,
    this.service,
    this.store,
    this.pickAttachments = _pickWithFilePicker,
    this.pgp,
    this.encrypted = false,
  });

  @override
  State<ComposeScreen> createState() => _ComposeScreenState();
}

class _ComposeScreenState extends State<ComposeScreen> {
  static const _maxTotalSize = 25 * 1024 * 1024;

  final _formKey = GlobalKey<FormState>();
  final _to = TextEditingController();
  final _cc = TextEditingController();
  final _bcc = TextEditingController();
  final _subject = TextEditingController();
  final _body = TextEditingController();
  final List<OutgoingAttachment> _attachments = [];
  bool _showCc = false;
  bool _busy = false;

  /// Na versturen/opslaan/weggooien mag het scherm zonder vragen sluiten.
  bool _done = false;
  late final ComposeDraft _initial;

  /// Kan wijzigen als de gebruiker vanuit een foutmelding de instellingen aanpast.
  late MailAccount _account = widget.account;
  late final MailService _service = widget.service ?? MailService();
  late final AccountStore _store = widget.store ?? AccountStore();
  late final PgpService _pgp = widget.pgp ?? PgpService();
  late bool _encrypt = widget.encrypted;
  PgpOwnKey? _ownKey;
  Map<String, PgpKeyInfo> _contactKeys = {};

  bool get _isReply => widget.mode == ComposeMode.reply || widget.mode == ComposeMode.replyAll;

  Future<void> _openSettings() async {
    final updated = await Navigator.push<MailAccount>(
      context,
      MaterialPageRoute(builder: (_) => AccountScreen(existing: _account)),
    );
    if (updated != null && mounted) setState(() => _account = updated);
  }

  static final _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void initState() {
    super.initState();
    _initial = prepareCompose(
      mode: widget.mode,
      account: widget.account,
      original: widget.original,
      initialTo: widget.initialTo,
    );
    _to.text = _initial.to.join(', ');
    _cc.text = _initial.cc.join(', ');
    _bcc.text = _initial.bcc.join(', ');
    _subject.text = _initial.subject;
    _body.text = _initial.body;
    _body.selection = const TextSelection.collapsed(offset: 0);
    _attachments.addAll(_cleanPhotos(_initial.attachments));
    _showCc = _initial.cc.isNotEmpty || _initial.bcc.isNotEmpty;
    _loadKeys();
  }

  Future<void> _loadKeys() async {
    try {
      final own = await _pgp.ownKey(_account.id);
      final contacts = await _pgp.contacts();
      if (!mounted) return;
      setState(() {
        _ownKey = own;
        _contactKeys = contacts;
      });
    } catch (_) {
      // Zonder sleutels werkt gewoon versturen nog steeds.
    }
  }

  List<String> get _missingKeys => [
        for (final r in {..._split(_to.text), ..._split(_cc.text)})
          if (r.toLowerCase() != _account.email.toLowerCase() &&
              !_contactKeys.containsKey(r.toLowerCase()))
            r,
      ];

  /// Haalt metadata uit foto's (volgens de instelling) en waarschuwt als dat
  /// voor een bestand niet kan.
  List<OutgoingAttachment> _cleanPhotos(List<OutgoingAttachment> list) {
    if (!SettingsScope.read(context).value.stripPhotoMetadata) return list;
    final unsupported = <String>[];
    final result = [
      for (final a in list)
        () {
          final (data, status) = stripPhotoMetadata(a.name, a.data);
          if (status == PhotoResult.unsupported) unsupported.add(a.name);
          return status == PhotoResult.cleaned
              ? OutgoingAttachment(name: a.name, mediaType: a.mediaType, data: data)
              : a;
        }(),
    ];
    if (unsupported.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Let op: uit ${unsupported.join(', ')} kan de app de metadata '
              '(zoals locatie) niet verwijderen.'),
          duration: const Duration(seconds: 8),
        ));
      });
    }
    return result;
  }

  Future<void> _setEncrypt(bool on) async {
    if (!on && widget.encrypted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Onversleuteld versturen?'),
          content: const Text('Het oorspronkelijke bericht was versleuteld. De tekst daarvan '
              'staat ook in dit bericht en wordt dan leesbaar verstuurd.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Uitzetten')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _encrypt = on);
  }

  void _attachOwnKey() {
    const name = 'openpgp-sleutel.asc';
    if (_attachments.any((a) => a.name == name)) return;
    setState(() => _attachments.add(OutgoingAttachment(
          name: name,
          mediaType: MediaType.fromText('application/pgp-keys'),
          data: utf8.encode(_ownKey!.info.publicKey),
        )));
  }

  /// Of versleuteld versturen kan; legt anders uit waarom niet.
  Future<bool> _checkEncryption() async {
    if (_split(_bcc.text).isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('BCC kan niet samen met versleuteling: aan de sleutels kunnen anderen '
              'zien wie er in de BCC staat. Stuur die persoon een apart bericht.')));
      return false;
    }
    final missing = _missingKeys;
    if (missing.isEmpty) return true;
    final add = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Sleutel ontbreekt'),
        content: Text('Je hebt nog geen PGP-sleutel van ${missing.join(', ')}. Vraag om de '
            'publieke sleutel, of zet versleuteling uit.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Sluiten')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('Sleutel toevoegen')),
        ],
      ),
    );
    if (add == true && mounted && await addContactKeyDialog(context, _pgp)) await _loadKeys();
    return false;
  }

  @override
  void dispose() {
    for (final c in [_to, _cc, _bcc, _subject, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _split(String s) => s
      .split(RegExp(r'[,;\s]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  String? _validateList(String? v, {bool required = false}) {
    final list = _split(v ?? '');
    if (required && list.isEmpty) return 'Minimaal één ontvanger';
    final bad = list.where((e) => !_emailRe.hasMatch(e));
    return bad.isEmpty ? null : 'Ongeldig adres: ${bad.first}';
  }

  /// Of er iets veranderd is ten opzichte van de begininhoud.
  bool get _dirty =>
      _to.text != _initial.to.join(', ') ||
      _cc.text != _initial.cc.join(', ') ||
      _bcc.text != _initial.bcc.join(', ') ||
      _subject.text != _initial.subject ||
      _body.text != _initial.body ||
      _attachments.length != _initial.attachments.length;

  int get _totalSize => _attachments.fold(0, (s, a) => s + a.size);

  Future<void> _addAttachments() async {
    try {
      final picked = await widget.pickAttachments();
      if (picked.isEmpty || !mounted) return;
      setState(() => _attachments.addAll(_cleanPhotos(picked)));
      if (_totalSize > _maxTotalSize) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Let op: bijlagen samen ${formatSize(_totalSize)}. '
              'Veel servers weigeren berichten groter dan 25 MB.'),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Bijlage toevoegen mislukt: $e')));
    }
  }

  /// Ruimt het oude concept op (na versturen). Fouten zijn niet erg.
  Future<void> _removeOldDraft() async {
    final imap = _account.imap;
    if (imap == null || widget.draftUid == null || widget.draftPath == null) return;
    try {
      await _service.deleteDraft(imap, widget.draftPath!, widget.draftUid!);
    } catch (_) {}
  }

  Future<void> _send() async {
    if (!_formKey.currentState!.validate()) return;
    if (_encrypt && !await _checkEncryption()) return;
    if (!mounted) return;
    if (_subject.text.trim().isEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Geen onderwerp'),
          content: const Text('Wil je dit bericht zonder onderwerp versturen?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Versturen')),
          ],
        ),
      );
      if (ok != true) return;
    }

    setState(() => _busy = true);
    final to = _split(_to.text);
    final cc = _split(_cc.text);
    final bcc = _split(_bcc.text);
    try {
      await _service.send(
        account: _account,
        to: to,
        cc: cc,
        bcc: bcc,
        subject: _subject.text.trim(),
        body: _body.text,
        replyTo: _isReply ? widget.original : null,
        attachments: _attachments,
        transform: _encrypt ? (m) => _pgp.encrypt(m, _account, [...to, ...cc]) : null,
      );
      await _removeOldDraft();
      // Met IMAP staat het bericht al in Verzonden op de server; een lokale kopie
      // is dan alleen maar een extra plek waar je mail kan uitlekken.
      if (_account.imap == null) {
        await _store.addSent(SentMail(
          accountId: _account.id,
          to: to,
          cc: cc,
          subject: _subject.text.trim(),
          body: _body.text,
          sentAt: DateTime.now(),
        ));
      }
      if (!mounted) return;
      _done = true;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Bericht verzonden')));
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final settingsProblem = e is LoginFailed || e is CertificateProblem;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(describeMailError(e)),
        duration: const Duration(seconds: 8),
        action: settingsProblem
            ? SnackBarAction(label: 'Instellingen', onPressed: _openSettings)
            : null,
      ));
    }
  }

  Future<void> _saveDraft() async {
    final imap = _account.imap!;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      var message = buildOutgoing(
        account: _account,
        to: _split(_to.text),
        cc: _split(_cc.text),
        bcc: _split(_bcc.text),
        subject: _subject.text.trim(),
        body: _body.text,
        attachments: _attachments,
        inReplyTo: _isReply ? widget.original : null,
        isDraft: true,
      );
      // Een concept hoeft alleen voor onszelf leesbaar te zijn.
      if (_encrypt) message = await _pgp.encrypt(message, _account, const []);
      await _service.saveDraft(imap, message,
          replaceUid: widget.mode == ComposeMode.draft ? widget.draftUid : null);
      _done = true;
      messenger.showSnackBar(const SnackBar(content: Text('Concept opgeslagen')));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(SnackBar(
          content: Text(e is StateError ? e.message : describeMailError(e))));
    }
  }

  /// Vraagt bij terug wat er met een gewijzigd bericht moet gebeuren.
  Future<void> _onBack() async {
    final canSave = _account.imap != null;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Bericht niet verzonden'),
        content: Text(canSave
            ? 'Wil je het bericht als concept bewaren?'
            : 'Het bericht wordt niet bewaard (geen IMAP ingesteld).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, 'edit'), child: const Text('Verder schrijven')),
          TextButton(onPressed: () => Navigator.pop(c, 'discard'), child: const Text('Weggooien')),
          if (canSave)
            FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Opslaan')),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'discard') {
      setState(() => _done = true);
      Navigator.pop(context, false);
    } else if (choice == 'save') {
      await _saveDraft();
    }
  }

  String get _title => switch (widget.mode) {
        ComposeMode.compose => 'Nieuw bericht',
        ComposeMode.reply => 'Beantwoorden',
        ComposeMode.replyAll => 'Allen beantwoorden',
        ComposeMode.forward => 'Doorsturen',
        ComposeMode.draft => 'Concept',
      };

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _done || _busy || !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_title),
          actions: [
            IconButton(
              tooltip: 'Bijlage toevoegen',
              icon: const Icon(Icons.attach_file),
              onPressed: _busy ? null : _addAttachments,
            ),
            IconButton(
              tooltip: 'CC/BCC',
              icon: Icon(_showCc ? Icons.expand_less : Icons.expand_more),
              onPressed: () => setState(() => _showCc = !_showCc),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: _busy
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : IconButton(
                      tooltip: 'Versturen',
                      icon: const Icon(Icons.send),
                      onPressed: _send,
                    ),
            ),
          ],
        ),
        body: Form(
          key: _formKey,
          onChanged: () => setState(() {}), // _dirty bijwerken voor PopScope
          child: Column(
            children: [
              _row('Van', Text('${_account.displayName} <${_account.email}>')),
              _field('Aan', _to, (v) => _validateList(v, required: true),
                  autofocus: widget.mode == ComposeMode.forward),
              if (_showCc) ...[
                _field('CC', _cc, _validateList),
                _field('BCC', _bcc, _validateList),
              ],
              _field('Onderwerp', _subject, null, isEmail: false),
              if (_ownKey != null || _encrypt) _encryptionRow(),
              if (_attachments.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor))),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (var i = 0; i < _attachments.length; i++)
                        InputChip(
                          avatar: const Icon(Icons.attach_file, size: 16),
                          label: Text(
                              '${_attachments[i].name} (${formatSize(_attachments[i].size)})'),
                          onDeleted: _busy ? null : () => setState(() => _attachments.removeAt(i)),
                          deleteButtonTooltipMessage: 'Bijlage verwijderen',
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextFormField(
                    key: const Key('body'),
                    controller: _body,
                    maxLines: null,
                    expands: true,
                    autofocus: _isReply,
                    textAlignVertical: TextAlignVertical.top,
                    decoration: const InputDecoration(
                      hintText: 'Schrijf je bericht...',
                      border: InputBorder.none,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _encryptionRow() {
    final missing = _missingKeys;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor))),
      child: Row(
        children: [
          Icon(_encrypt ? Icons.lock : Icons.lock_open, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              !_encrypt
                  ? 'Niet versleuteld'
                  : missing.isNotEmpty
                      ? 'Geen sleutel van ${missing.join(', ')}'
                      : 'Versleuteld (onderwerp blijft leesbaar)',
              style: const TextStyle(fontSize: 13),
            ),
          ),
          if (_ownKey != null)
            IconButton(
              tooltip: 'Mijn publieke sleutel meesturen',
              icon: const Icon(Icons.key_outlined),
              onPressed: _busy ? null : _attachOwnKey,
            ),
          Switch(
            key: const Key('encrypt'),
            value: _encrypt,
            onChanged: _busy ? null : _setEncrypt,
          ),
        ],
      ),
    );
  }

  Widget _row(String label, Widget child) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor))),
        child: Row(children: [
          SizedBox(width: 90, child: Text(label, style: const TextStyle(color: Colors.grey))),
          Expanded(child: child),
        ]),
      );

  Widget _field(String label, TextEditingController c,
          String? Function(String?)? validator,
          {bool isEmail = true, bool autofocus = false}) =>
      _row(
        label,
        TextFormField(
          key: Key('field_$label'),
          controller: c,
          validator: validator,
          autofocus: autofocus,
          keyboardType: isEmail ? TextInputType.emailAddress : TextInputType.text,
          decoration: const InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      );
}
