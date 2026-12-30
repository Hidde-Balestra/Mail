import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/mail_account.dart';
import '../services/pgp_service.dart';

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// Vraagt bevestiging en bewaart daarna de publieke sleutel in [text].
/// Geeft `true` als de sleutel bewaard is.
Future<bool> confirmContactKey(BuildContext context, PgpService pgp, String text) async {
  final PgpKeyInfo key;
  final Map<String, PgpKeyInfo> known;
  try {
    key = await pgp.inspect(text);
    if (key.emails.isEmpty) {
      throw const PgpException('In deze sleutel staat geen e-mailadres.');
    }
    known = await pgp.contacts();
  } catch (e) {
    if (context.mounted) _snack(context, '$e');
    return false;
  }
  if (!context.mounted) return false;
  final replaced = key.emails
      .where((e) => known[e] != null && known[e]!.fingerprint != key.fingerprint)
      .toList();
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(replaced.isEmpty ? 'Sleutel vertrouwen?' : 'Andere sleutel!'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (replaced.isNotEmpty) ...[
              Text('Je had al een andere sleutel voor ${replaced.join(', ')}. Dat kan kloppen, '
                  'maar ook betekenen dat iemand zich voordoet als deze persoon.'),
              const SizedBox(height: 12),
            ],
            Text(key.emails.join('\n'), style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            const Text('Vingerafdruk:'),
            SelectableText(key.prettyFingerprint, style: const TextStyle(fontFamily: 'monospace')),
            const SizedBox(height: 12),
            const Text('Vergelijk de vingerafdruk met de eigenaar, bijvoorbeeld telefonisch. '
                'Iedereen kan een sleutel maken met andermans adres.'),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
        FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(replaced.isEmpty ? 'Bewaren' : 'Vervangen')),
      ],
    ),
  );
  if (ok != true) return false;
  await pgp.saveContact(key);
  if (context.mounted) _snack(context, 'Sleutel bewaard');
  return true;
}

/// Laat een publieke sleutel plakken of uit een bestand kiezen.
Future<bool> addContactKeyDialog(BuildContext context, PgpService pgp) async {
  final text = await showDialog<String>(
    context: context,
    builder: (_) => const _KeyInputDialog(title: 'Sleutel van contact toevoegen'),
  );
  if (text == null || !context.mounted) return false;
  return confirmContactKey(context, pgp, text);
}

/// PGP-sleutels beheren: per account een eigen sleutel, plus die van contacten.
class PgpScreen extends StatefulWidget {
  final List<MailAccount> accounts;
  final PgpService? pgp;
  const PgpScreen({super.key, required this.accounts, this.pgp});

  @override
  State<PgpScreen> createState() => _PgpScreenState();
}

class _PgpScreenState extends State<PgpScreen> {
  late final PgpService _pgp = widget.pgp ?? PgpService();
  final Map<String, PgpOwnKey> _own = {};
  Map<String, PgpKeyInfo> _contacts = {};
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final own = {
        for (final a in widget.accounts) a.id: ?await _pgp.ownKey(a.id),
      };
      final contacts = await _pgp.contacts();
      if (!mounted) return;
      setState(() {
        _own
          ..clear()
          ..addAll(own);
        _contacts = contacts;
      });
    } catch (e) {
      if (mounted) _snack(context, 'Sleutels laden mislukt: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) _snack(context, done);
    } catch (e) {
      if (mounted) _snack(context, '$e');
    }
    if (mounted) await _load();
  }

  Future<void> _generate(MailAccount a) async {
    final pass = await showDialog<String>(
        context: context, builder: (_) => const _NewPassphraseDialog());
    if (pass != null) {
      await _run(() => _pgp.generate(a, pass), 'Sleutel gemaakt. Maak nu een reservekopie.');
    }
  }

  Future<void> _import(MailAccount a) async {
    final input = await showDialog<(String, String)>(
        context: context,
        builder: (_) => const _KeyInputDialog(
            title: 'Geheime sleutel importeren', withPassphrase: true));
    if (input != null) {
      await _run(() => _pgp.importOwn(a.id, input.$1, input.$2), 'Sleutel geïmporteerd');
    }
  }

  Future<void> _backup(MailAccount a, PgpOwnKey key) async {
    try {
      final uri = await FilePicker.saveFile(
        fileName: 'pgp-geheim-${a.email}.asc',
        bytes: utf8.encode(key.privateKey),
        dialogTitle: 'Reservekopie bewaren',
      );
      if (uri != null && mounted) {
        _snack(
            context,
            key.passphrase.isEmpty
                ? 'Bewaard. Let op: deze sleutel heeft geen wachtwoordzin, dus wie het bestand '
                    'heeft kan je versleutelde mail lezen.'
                : 'Bewaard. Zonder je wachtwoordzin is deze kopie niet te gebruiken.');
      }
    } catch (e) {
      if (mounted) _snack(context, 'Bewaren mislukt: $e');
    }
  }

  Future<void> _delete(MailAccount a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Sleutel verwijderen?'),
        content: const Text('Zonder reservekopie kun je mails die met deze sleutel versleuteld '
            'zijn nooit meer lezen.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Verwijderen')),
        ],
      ),
    );
    if (ok == true) await _run(() => _pgp.deleteOwn(a.id), 'Sleutel verwijderd');
  }

  @override
  Widget build(BuildContext context) {
    final contacts = _contacts.keys.toList()..sort();
    return Scaffold(
      appBar: AppBar(
        title: const Text('PGP-versleuteling'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4), child: LinearProgressIndicator())
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Met PGP kunnen alleen jij en de ontvanger een mail lezen, ook je '
              'mailprovider niet. Jullie hebben elkaars publieke sleutel nodig. Onderwerp, '
              'afzender en ontvangers blijven altijd leesbaar.'),
          const SizedBox(height: 16),
          Text('Mijn sleutels', style: Theme.of(context).textTheme.titleMedium),
          for (final a in widget.accounts) _accountCard(a, _own[a.id]),
          const SizedBox(height: 16),
          Text('Sleutels van contacten', style: Theme.of(context).textTheme.titleMedium),
          for (final e in contacts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(e),
              subtitle: Text(_contacts[e]!.prettyFingerprint,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              trailing: IconButton(
                tooltip: 'Sleutel van $e verwijderen',
                icon: const Icon(Icons.close),
                onPressed:
                    _busy ? null : () => _run(() => _pgp.removeContact(e), 'Sleutel verwijderd'),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      if (await addContactKeyDialog(context, _pgp) && mounted) await _load();
                    },
              icon: const Icon(Icons.add),
              label: const Text('Sleutel toevoegen'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountCard(MailAccount a, PgpOwnKey? key) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(a.email, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              key == null
                  ? const Text('Nog geen sleutel')
                  : SelectableText(key.info.prettyFingerprint,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              Wrap(
                spacing: 4,
                children: key == null
                    ? [
                        TextButton(
                            onPressed: _busy ? null : () => _generate(a),
                            child: const Text('Nieuwe sleutel maken')),
                        TextButton(
                            onPressed: _busy ? null : () => _import(a),
                            child: const Text('Importeren')),
                      ]
                    : [
                        TextButton(
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: key.info.publicKey));
                              _snack(context, 'Publieke sleutel gekopieerd');
                            },
                            child: const Text('Publieke sleutel kopiëren')),
                        TextButton(
                            onPressed: _busy ? null : () => _backup(a, key),
                            child: const Text('Reservekopie')),
                        TextButton(
                            onPressed: _busy ? null : () => _delete(a),
                            child: const Text('Verwijderen')),
                      ],
              ),
            ],
          ),
        ),
      );
}

/// Wachtwoordzin voor een nieuwe sleutel (twee keer invoeren).
class _NewPassphraseDialog extends StatefulWidget {
  const _NewPassphraseDialog();
  @override
  State<_NewPassphraseDialog> createState() => _NewPassphraseDialogState();
}

class _NewPassphraseDialogState extends State<_NewPassphraseDialog> {
  final _a = TextEditingController(), _b = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  void _ok() {
    final error = _a.text.length < 12
        ? 'Minimaal 12 tekens'
        : _a.text != _b.text
            ? 'De twee zijn niet gelijk'
            : null;
    error == null ? Navigator.pop(context, _a.text) : setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Wachtwoordzin kiezen'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Hiermee is de reservekopie van je sleutel beveiligd. De app onthoudt '
                  'hem op dit toestel; op een ander toestel heb je hem nodig.'),
              const SizedBox(height: 12),
              TextField(
                key: const Key('pass1'),
                controller: _a,
                obscureText: true,
                decoration: InputDecoration(labelText: 'Wachtwoordzin', errorText: _error),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('pass2'),
                controller: _b,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Nog een keer'),
                onSubmitted: (_) => _ok(),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuleren')),
          FilledButton(onPressed: _ok, child: const Text('Maken')),
        ],
      );
}

/// Sleutel plakken of uit een bestand kiezen. Geeft de tekst terug, of
/// (tekst, wachtwoordzin) met [withPassphrase].
class _KeyInputDialog extends StatefulWidget {
  final String title;
  final bool withPassphrase;
  const _KeyInputDialog({required this.title, this.withPassphrase = false});
  @override
  State<_KeyInputDialog> createState() => _KeyInputDialogState();
}

class _KeyInputDialogState extends State<_KeyInputDialog> {
  final _key = TextEditingController(), _pass = TextEditingController();

  @override
  void dispose() {
    _key.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _fromFile() async {
    try {
      final f = await FilePicker.pickFile(dialogTitle: 'Sleutelbestand kiezen');
      if (f == null) return;
      final text = latin1.decode(await f.readAsBytes());
      // De bestandskiezer maakt op Android een kopie; die niet laten slingeren.
      await FilePicker.clearTemporaryFiles().catchError((_) {});
      if (mounted) _key.text = text;
    } catch (e) {
      if (mounted) _snack(context, 'Bestand lezen mislukt: $e');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('pgpKey'),
                controller: _key,
                minLines: 3,
                maxLines: 6,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                    labelText: 'Sleutel', hintText: '-----BEGIN PGP ...', alignLabelWithHint: true),
              ),
              TextButton.icon(
                  onPressed: _fromFile,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Uit bestand')),
              if (widget.withPassphrase)
                TextField(
                  key: const Key('pgpPass'),
                  controller: _pass,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Wachtwoordzin (leeg = geen)'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuleren')),
          FilledButton(
              onPressed: () => widget.withPassphrase
                  ? Navigator.pop(context, (_key.text, _pass.text))
                  : Navigator.pop(context, _key.text),
              child: const Text('Verder')),
        ],
      );
}
