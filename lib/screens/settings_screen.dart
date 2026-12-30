import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/app_settings.dart';
import '../models/mail_account.dart';
import '../services/account_store.dart';
import '../services/notifications.dart';
import '../services/settings_controller.dart';
import 'account_screen.dart';
import 'pgp_screen.dart';

/// App-instellingen: weergave, lezen, acties, meldingen, accounts en info.
class SettingsScreen extends StatefulWidget {
  final AccountStore? store;

  /// Of meldingen op dit platform kunnen (alleen Android); vervangbaar in tests.
  final bool? notificationsSupported;

  const SettingsScreen({super.key, this.store, this.notificationsSupported});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static final releasesUrl = Uri.parse('https://github.com/Hidde-Balestra/Mail/releases');

  late final AccountStore _store = widget.store ?? AccountStore();
  List<MailAccount> _accounts = [];
  String? _version;

  bool get _notificationsSupported =>
      widget.notificationsSupported ?? MailNotifications.supported;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
    PackageInfo.fromPlatform().then((p) {
      if (mounted) setState(() => _version = '${p.version} (${p.buildNumber})');
    }, onError: (_) {});
  }

  Future<void> _loadAccounts() async {
    final a = await _store.loadAccounts();
    if (mounted) setState(() => _accounts = a);
  }

  Future<void> _editAccount(MailAccount a) async {
    await Navigator.push<MailAccount>(
      context,
      MaterialPageRoute(builder: (_) => AccountScreen(existing: a)),
    );
    await _loadAccounts();
  }

  Future<T?> _choose<T>(String title, List<T> values, T current, String Function(T) label) =>
      showDialog<T>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text(title),
          children: [
            RadioGroup<T>(
              groupValue: current,
              onChanged: (v) => Navigator.pop(c, v),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final v in values) RadioListTile<T>(value: v, title: Text(label(v))),
                ],
              ),
            ),
          ],
        ),
      );

  Future<void> _setNotifications(SettingsController ctrl, bool enabled) async {
    if (enabled && !await MailNotifications.requestPermission()) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Meldingen zijn niet toegestaan in de Android-instellingen')));
      return;
    }
    await ctrl.update((s) => s.copyWith(notifications: enabled));
    await MailNotifications.schedule(
        enabled: enabled, intervalMinutes: ctrl.value.notificationInterval);
  }

  Future<void> _manageTrusted(SettingsController ctrl) => showDialog<void>(
        context: context,
        builder: (c) => ListenableBuilder(
          listenable: ctrl,
          builder: (c, _) {
            final list = ctrl.value.trustedSenders.toList()..sort();
            return AlertDialog(
              title: const Text('Vertrouwde afzenders'),
              content: SizedBox(
                width: double.maxFinite,
                child: list.isEmpty
                    ? const Text('Nog geen afzenders. Kies in een mail bij de '
                        'afbeeldingenmelding "Altijd laden van deze afzender".')
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final e in list)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(e),
                              trailing: IconButton(
                                tooltip: 'Verwijderen',
                                icon: const Icon(Icons.close),
                                onPressed: () => ctrl.untrustSender(e),
                              ),
                            ),
                        ],
                      ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Sluiten')),
              ],
            );
          },
        ),
      );

  Future<void> _manageMutedAccounts(SettingsController ctrl) => showDialog<void>(
        context: context,
        builder: (c) => ListenableBuilder(
          listenable: ctrl,
          builder: (c, _) => AlertDialog(
            title: const Text('Meldingen per account'),
            content: SizedBox(
              width: double.maxFinite,
              child: _imapAccounts.isEmpty
                  ? const Text('Geen accounts met een inbox (IMAP).')
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        for (final a in _imapAccounts)
                          SwitchListTile(
                            key: Key('notify_${a.id}'),
                            contentPadding: EdgeInsets.zero,
                            title: Text(a.email),
                            value: !ctrl.value.mutedAccounts.contains(a.id),
                            onChanged: (v) => ctrl.setAccountMuted(a.id, !v),
                          ),
                      ],
                    ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Sluiten')),
            ],
          ),
        ),
      );

  List<MailAccount> get _imapAccounts => _accounts.where((a) => a.imap != null).toList();

  String _mutedAccountsLabel(AppSettings s) {
    final muted = _imapAccounts.where((a) => s.mutedAccounts.contains(a.id));
    return muted.isEmpty ? 'Alle accounts' : 'Uit voor ${muted.map((a) => a.email).join(', ')}';
  }

  static String _themeLabel(ThemeMode m) => switch (m) {
        ThemeMode.system => 'Systeem volgen',
        ThemeMode.light => 'Licht',
        ThemeMode.dark => 'Donker',
      };

  static String _intervalLabel(int min) => min < 60
      ? 'Elke $min minuten'
      : min == 60
          ? 'Elk uur'
          : 'Elke ${min ~/ 60} uur';

  @override
  Widget build(BuildContext context) {
    final ctrl = SettingsScope.of(context);
    final s = ctrl.value;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Instellingen')),
      body: ListView(
        children: [
          _header('Weergave'),
          ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('Thema'),
            subtitle: Text(_themeLabel(s.themeMode)),
            onTap: () async {
              final v = await _choose('Thema', ThemeMode.values, s.themeMode, _themeLabel);
              if (v != null) ctrl.update((s) => s.copyWith(themeMode: v));
            },
          ),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('Accentkleur'),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  for (final c in AppSettings.accentChoices)
                    Semantics(
                      button: true,
                      selected: c == s.accentColor,
                      label: 'Kleur ${c.toRadixString(16)}',
                      child: InkWell(
                        key: Key('accent_$c'),
                        customBorder: const CircleBorder(),
                        onTap: () => ctrl.update((s) => s.copyWith(accentColor: c)),
                        child: CircleAvatar(
                          radius: 16,
                          backgroundColor: Color(c),
                          child: c == s.accentColor
                              ? const Icon(Icons.check, size: 18, color: Colors.white)
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.format_size),
            title: const Text('Lettergrootte van mails'),
            subtitle: Slider(
              key: const Key('textScale'),
              value: s.mailTextScale,
              min: 0.8,
              max: 1.6,
              divisions: 8,
              label: '${(s.mailTextScale * 100).round()}%',
              onChanged: (v) => ctrl.update((s) => s.copyWith(mailTextScale: v)),
            ),
            trailing: Text('${(s.mailTextScale * 100).round()}%'),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.forum_outlined),
            title: const Text('Gesprekken groeperen'),
            subtitle: const Text('Berichten met hetzelfde onderwerp samen tonen'),
            value: s.groupThreads,
            onChanged: (v) => ctrl.update((s) => s.copyWith(groupThreads: v)),
          ),
          _header('Lezen'),
          ListTile(
            leading: const Icon(Icons.image_outlined),
            title: const Text('Externe afbeeldingen'),
            subtitle: Text(s.remoteImages == RemoteImagePolicy.ask
                ? 'Eerst vragen (beschermt tegen meelezen)'
                : 'Altijd laden (trackers worden wel verwijderd)'),
            onTap: () async {
              final v = await _choose('Externe afbeeldingen', RemoteImagePolicy.values,
                  s.remoteImages, (p) => p.label);
              if (v != null) ctrl.update((s) => s.copyWith(remoteImages: v));
            },
          ),
          ListTile(
            leading: const Icon(Icons.verified_user_outlined),
            title: const Text('Vertrouwde afzenders'),
            subtitle: Text(s.trustedSenders.isEmpty
                ? 'Geen'
                : '${s.trustedSenders.length} afzender(s): afbeeldingen altijd laden'),
            onTap: () => _manageTrusted(ctrl),
          ),
          ListTile(
            leading: const Icon(Icons.format_list_numbered),
            title: const Text('Berichten per map'),
            subtitle: Text('Laatste ${s.fetchCount} berichten ophalen'),
            onTap: () async {
              final v = await _choose('Berichten per map', AppSettings.fetchCountChoices,
                  s.fetchCount, (n) => '$n berichten');
              if (v != null) ctrl.update((s) => s.copyWith(fetchCount: v));
            },
          ),
          _header('Acties'),
          SwitchListTile(
            secondary: const Icon(Icons.delete_sweep_outlined),
            title: const Text('Bevestigen voor verwijderen'),
            subtitle: const Text('Definitief verwijderen vraagt altijd bevestiging'),
            value: s.confirmDelete,
            onChanged: (v) => ctrl.update((s) => s.copyWith(confirmDelete: v)),
          ),
          ListTile(
            leading: const Icon(Icons.swipe_left_outlined),
            title: const Text('Naar links vegen'),
            subtitle: Text('${s.swipeLeft.label} · naar rechts: gelezen/ongelezen'),
            onTap: () async {
              final v = await _choose(
                  'Naar links vegen', SwipeAction.values, s.swipeLeft, (a) => a.label);
              if (v != null) ctrl.update((s) => s.copyWith(swipeLeft: v));
            },
          ),
          _header('Versturen'),
          SwitchListTile(
            secondary: const Icon(Icons.location_off_outlined),
            title: const Text("Metadata uit foto's halen"),
            subtitle: const Text('Verwijdert o.a. de locatie uit JPEG, PNG en WebP'),
            value: s.stripPhotoMetadata,
            onChanged: (v) => ctrl.update((s) => s.copyWith(stripPhotoMetadata: v)),
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: const Text('PGP-versleuteling'),
            subtitle: const Text('Sleutels van jezelf en je contacten'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => PgpScreen(accounts: _accounts))),
          ),
          if (_notificationsSupported) ...[
            _header('Meldingen'),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Melding bij nieuwe mail'),
              subtitle: const Text('Controleert op de achtergrond de inbox van elk account'),
              value: s.notifications,
              onChanged: (v) => _setNotifications(ctrl, v),
            ),
            ListTile(
              enabled: s.notifications,
              leading: const Icon(Icons.schedule),
              title: const Text('Controleren'),
              subtitle: Text(_intervalLabel(s.notificationInterval)),
              onTap: () async {
                final v = await _choose('Hoe vaak controleren', AppSettings.intervalChoices,
                    s.notificationInterval, _intervalLabel);
                if (v == null) return;
                await ctrl.update((s) => s.copyWith(notificationInterval: v));
                await MailNotifications.schedule(enabled: true, intervalMinutes: v);
              },
            ),
            ListTile(
              enabled: s.notifications,
              leading: const Icon(Icons.manage_accounts_outlined),
              title: const Text('Meldingen per account'),
              subtitle: Text(_mutedAccountsLabel(s)),
              onTap: () => _manageMutedAccounts(ctrl),
            ),
            ListTile(
              enabled: s.notifications,
              leading: const Icon(Icons.notifications_off_outlined),
              title: const Text('Afzenders zonder melding'),
              subtitle: Text(
                  s.mutedSenders.isEmpty ? 'Geen' : '${s.mutedSenders.length} uitgesloten'),
              onTap: () => showDialog<void>(
                  context: context, builder: (_) => _MutedSendersDialog(ctrl)),
            ),
          ],
          _header('Accounts'),
          for (final a in _accounts)
            ListTile(
              leading: const Icon(Icons.account_circle_outlined),
              title: Text(a.displayName.isEmpty ? a.email : a.displayName),
              subtitle: Text(a.signature.isEmpty
                  ? '${a.email} · geen handtekening'
                  : '${a.email} · handtekening ingesteld'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editAccount(a),
            ),
          _header('Over'),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Mail'),
            subtitle: Text(_version == null ? 'Versie onbekend' : 'Versie $_version'),
          ),
          ListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: const Text('Nieuwe versies'),
            subtitle: const Text('Releases op GitHub'),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => launchUrl(releasesUrl, mode: LaunchMode.externalApplication),
          ),
          const SizedBox(height: 16),
          Center(
            child: Text('Trackers worden altijd uit mails verwijderd.',
                style: theme.textTheme.bodySmall),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _header(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text,
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600)),
      );
}

/// Afzenders (adres of domein) uitsluiten van meldingen.
class _MutedSendersDialog extends StatefulWidget {
  final SettingsController ctrl;
  const _MutedSendersDialog(this.ctrl);

  @override
  State<_MutedSendersDialog> createState() => _MutedSendersDialogState();
}

class _MutedSendersDialogState extends State<_MutedSendersDialog> {
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _add() {
    final rule = AppSettings.parseMutedSender(_input.text);
    setState(() => _error = rule == null ? 'Vul een e-mailadres of domein in' : null);
    if (rule == null) return;
    _input.clear();
    widget.ctrl.setSenderMuted(rule, true);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.ctrl,
        builder: (context, _) {
          final list = widget.ctrl.value.mutedSenders.toList()..sort();
          return AlertDialog(
            title: const Text('Afzenders zonder melding'),
            content: SizedBox(
              width: double.maxFinite,
              child: ListView(
                shrinkWrap: true,
                children: [
                  TextField(
                    key: const Key('mutedSender'),
                    controller: _input,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    onSubmitted: (_) => _add(),
                    decoration: InputDecoration(
                      labelText: 'Adres of domein',
                      hintText: 'info@winkel.nl of winkel.nl',
                      errorText: _error,
                      suffixIcon: IconButton(
                        tooltip: 'Toevoegen',
                        icon: const Icon(Icons.add),
                        onPressed: _add,
                      ),
                    ),
                  ),
                  for (final e in list)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(e),
                      subtitle: e.startsWith('@') ? const Text('Hele domein') : null,
                      trailing: IconButton(
                        tooltip: 'Verwijderen',
                        icon: const Icon(Icons.close),
                        onPressed: () => widget.ctrl.setSenderMuted(e, false),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Sluiten')),
            ],
          );
        },
      );
}
