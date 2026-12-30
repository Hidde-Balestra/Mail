import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/app_settings.dart';
import '../models/mail_account.dart';
import '../services/account_store.dart';
import '../services/mail_service.dart';
import '../services/pending_actions.dart';
import '../services/settings_controller.dart';
import '../services/threads.dart';
import 'account_screen.dart';
import 'compose_screen.dart';
import 'message_screen.dart';
import 'settings_screen.dart';
import 'thread_screen.dart';

class HomeScreen extends StatefulWidget {
  final AccountStore? store;
  final MailService? service;

  /// Hoe lang "Ongedaan maken" mogelijk is.
  final Duration undoDelay;

  const HomeScreen({
    super.key,
    this.store,
    this.service,
    this.undoDelay = const Duration(seconds: 5),
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final AccountStore _store = widget.store ?? AccountStore();
  late final MailService _service = widget.service ?? MailService();
  late final PendingActions _pending = PendingActions(
    delay: widget.undoDelay,
    onError: (key, e) {
      if (!mounted) return;
      setState(() => _hidden.remove(key));
      _messenger?.showSnackBar(SnackBar(content: Text(describeMailError(e))));
      _refresh();
    },
  );
  ScaffoldMessengerState? _messenger;

  List<MailAccount> _accounts = [];
  MailAccount? _account;
  bool _loadingAccounts = true;

  /// "Alle inboxen": inboxen van alle accounts met IMAP samen.
  bool _unified = false;

  /// IMAP-mappen per account-id.
  final Map<String, List<MailFolder>> _foldersByAccount = {};

  /// Geselecteerde map; `null` = lokale lijst "Verzonden" (accounts zonder IMAP).
  MailFolder? _folder;

  List<MailItem> _items = [];
  List<SentMail> _localSent = [];
  bool _loading = false;
  String? _error;

  /// Berichten die op verwijderen/archiveren wachten (sleutel = [MailItem.key]).
  final Set<String> _hidden = {};

  /// Zoeken: `null` = niet aan het zoeken.
  List<MailItem>? _searchResults;
  bool _searchOpen = false;
  bool _searching = false;
  final _searchCtrl = TextEditingController();

  /// Voorkomt dat een trage oude laadactie een nieuwere overschrijft.
  int _loadToken = 0;

  List<MailFolder> get _folders =>
      _account == null ? const [] : _foldersByAccount[_account!.id] ?? const [];

  List<MailAccount> get _imapAccounts => _accounts.where((a) => a.imap != null).toList();

  AppSettings get _settings => SettingsScope.read(context).value;

  @override
  void initState() {
    super.initState();
    _loadAccounts();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    // Openstaande verwijderingen nog uitvoeren: de gebruiker heeft niet op
    // "Ongedaan maken" getikt.
    _pending.flush();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAccounts({String? selectId}) async {
    final accounts = await _store.loadAccounts();
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _loadingAccounts = false;
    });
    if (accounts.isEmpty) {
      setState(() => _account = null);
      return;
    }
    final id = selectId ?? _account?.id;
    _selectAccount(accounts.firstWhere((a) => a.id == id, orElse: () => accounts.first));
  }

  void _resetList() {
    _items = [];
    _localSent = [];
    _error = null;
    _closeSearch(rebuild: false);
  }

  void _selectAccount(MailAccount a) {
    setState(() {
      _account = a;
      _unified = false;
      _folder = null;
      _resetList();
    });
    _refresh(reloadFolders: true);
  }

  void _selectUnified() {
    setState(() {
      _unified = true;
      _folder = MailFolder.inbox;
      _resetList();
    });
    _refresh();
  }

  Future<void> _refresh({bool reloadFolders = true}) async {
    final acc = _account;
    if (acc == null) return;
    final token = ++_loadToken;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_unified) {
        await _refreshUnified(token);
        return;
      }
      if (acc.imap == null) {
        final sent = await _store.loadSent(acc.id);
        if (token == _loadToken && mounted) setState(() => _localSent = sent);
        return;
      }
      if (reloadFolders || _folders.isEmpty) {
        final folders = await _service.listFolders(acc.imap!);
        if (token != _loadToken || !mounted) return;
        setState(() {
          _foldersByAccount[acc.id] = folders;
          // Huidige map behouden (op pad), anders Inbox.
          _folder = folders.where((f) => f.encodedPath == _folder?.encodedPath).firstOrNull ??
              folders.where((f) => f.role == FolderRole.inbox).firstOrNull ??
              folders.firstOrNull;
        });
      }
      final folder = _folder;
      if (folder == null) return;
      final msgs = await _service.fetchFolder(acc.imap!, folder.encodedPath,
          count: _settings.fetchCount);
      if (token == _loadToken && mounted) {
        setState(() => _items = [for (final m in msgs) MailItem(acc, folder, m)]);
      }
    } catch (e) {
      if (token == _loadToken && mounted) setState(() => _error = describeMailError(e));
    } finally {
      if (token == _loadToken && mounted) setState(() => _loading = false);
    }
  }

  /// Haalt de inbox van elk IMAP-account op. Een account dat faalt blokkeert
  /// de rest niet; de fout wordt dan als melding getoond.
  Future<void> _refreshUnified(int token) async {
    final accounts = _imapAccounts;
    final errors = <String>[];
    final results = await Future.wait(accounts.map((a) async {
      try {
        // Mappen op de achtergrond, voor verplaatsen/archiveren vanuit het bericht.
        if (!_foldersByAccount.containsKey(a.id)) {
          _service.listFolders(a.imap!).then((f) => _foldersByAccount[a.id] = f,
              onError: (_) {});
        }
        final msgs = await _service.fetchFolder(a.imap!, MailFolder.inbox.encodedPath,
            count: _settings.fetchCount);
        return [for (final m in msgs) MailItem(a, MailFolder.inbox, m)];
      } catch (e) {
        errors.add('${a.email}: ${describeMailError(e)}');
        return <MailItem>[];
      }
    }));
    if (token != _loadToken || !mounted) return;
    setState(() {
      _items = sortByDate(results.expand((r) => r));
      if (errors.length == accounts.length && errors.isNotEmpty) _error = errors.join('\n');
    });
    if (errors.isNotEmpty && errors.length < accounts.length) {
      _messenger?.showSnackBar(SnackBar(content: Text(errors.join('\n'))));
    }
  }

  void _openFolder(MailFolder f) {
    Navigator.pop(context);
    if (!_unified && f.encodedPath == _folder?.encodedPath) return;
    setState(() {
      _unified = false;
      _folder = f;
      _resetList();
    });
    _refresh(reloadFolders: false);
  }

  Future<void> _addOrEditAccount([MailAccount? existing]) async {
    final result = await Navigator.push<MailAccount>(
      context,
      MaterialPageRoute(builder: (_) => AccountScreen(existing: existing)),
    );
    if (result != null) await _loadAccounts(selectId: result.id);
  }

  Future<void> _deleteAccount(MailAccount a) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Account verwijderen?'),
        content: Text('${a.email}, de opgeslagen wachtwoorden, lokaal bewaarde verzonden '
            'mails en een eventuele PGP-sleutel worden verwijderd. Zonder reservekopie '
            'van die sleutel kun je versleutelde mails niet meer lezen.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuleren')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Verwijderen')),
        ],
      ),
    );
    if (ok != true) return;
    await _store.deleteAccount(a.id);
    _foldersByAccount.remove(a.id);
    setState(() => _account = null);
    await _loadAccounts();
  }

  /// Herlaadt opgeslagen accountgegevens (bijv. na aanpassen vanuit het opstelscherm)
  /// zonder mappen en berichten opnieuw op te halen.
  Future<void> _syncAccountData() async {
    final accounts = await _store.loadAccounts();
    if (!mounted) return;
    setState(() {
      _accounts = accounts;
      _account = accounts.where((a) => a.id == _account?.id).firstOrNull ?? _account;
    });
  }

  Future<void> _compose() async {
    final sent = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
          builder: (_) => ComposeScreen(account: _account!, service: widget.service)),
    );
    await _syncAccountData();
    if (sent == true &&
        (_folder == null ||
            _folder!.role == FolderRole.sent ||
            _folder!.role == FolderRole.drafts)) {
      _refresh();
    }
  }

  Future<void> _openSettings() async {
    Navigator.pop(context);
    final before = _settings.fetchCount;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SettingsScreen(store: _store)),
    );
    await _syncAccountData();
    if (mounted && _settings.fetchCount != before) _refresh(reloadFolders: false);
  }

  // ------------------------------------------------------------- acties

  bool _hasRole(MailItem item, FolderRole role) =>
      (_foldersByAccount[item.account.id] ?? const []).any((f) => f.role == role);

  bool _isPermanentDelete(MailItem item) =>
      item.folder.role == FolderRole.trash || !_hasRole(item, FolderRole.trash);

  /// Archiveren kan alleen als er een Archief-map is (en we er niet al in staan).
  bool _canArchive(MailItem item) =>
      _hasRole(item, FolderRole.archive) && item.folder.role != FolderRole.archive;

  /// Verbergt het bericht direct en voert de actie pas na [HomeScreen.undoDelay]
  /// uit, tenzij "Ongedaan maken" is aangetikt.
  void _removeWithUndo(MailItem item, {required bool archive}) {
    final uid = item.uid;
    final imap = item.account.imap;
    if (uid == null || imap == null) return;
    final key = item.key;
    setState(() => _hidden.add(key));
    _pending.schedule(key, () async {
      if (archive) {
        await _service.archiveMessage(imap, item.folder.encodedPath, uid);
      } else {
        await _service.deleteMessage(imap, item.folder.encodedPath, uid);
      }
      if (!mounted) return;
      setState(() {
        _items.remove(item);
        _searchResults?.remove(item);
        _hidden.remove(key);
      });
    });
    final messenger = _messenger;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(
      content: Text(archive
          ? 'Gearchiveerd'
          : _isPermanentDelete(item)
              ? 'Definitief verwijderd'
              : 'Verplaatst naar Prullenbak'),
      duration: widget.undoDelay,
      persist: false, // anders blijft hij staan nadat de actie al is uitgevoerd
      action: SnackBarAction(
        label: 'Ongedaan maken',
        onPressed: () {
          if (_pending.cancel(key) && mounted) setState(() => _hidden.remove(key));
        },
      ),
    ));
  }

  /// Vraagt zo nodig bevestiging en verwijdert met "Ongedaan maken".
  Future<bool> _confirmAndDelete(MailItem item) async {
    final permanent = _isPermanentDelete(item);
    if (permanent || _settings.confirmDelete) {
      final ok = await confirmDeleteDialog(context, permanent: permanent);
      if (ok != true || !mounted) return false;
    }
    _removeWithUndo(item, archive: false);
    return true;
  }

  Future<void> _toggleSeen(MailItem item) async {
    final m = item.message;
    final seen = !m.isSeen;
    setState(() => m.isSeen = seen);
    try {
      await _service.setSeen(item.account.imap!, item.folder.encodedPath, item.uid!, seen);
    } catch (e) {
      if (!mounted) return;
      setState(() => m.isSeen = !seen);
      _messenger?.showSnackBar(SnackBar(content: Text(describeMailError(e))));
    }
  }

  Future<void> _toggleFlag(MailItem item) async {
    final m = item.message;
    final flagged = !m.isFlagged;
    setState(() => m.isFlagged = flagged);
    try {
      await _service.setFlagged(item.account.imap!, item.folder.encodedPath, item.uid!, flagged);
    } catch (e) {
      if (!mounted) return;
      setState(() => m.isFlagged = !flagged);
      _messenger?.showSnackBar(SnackBar(content: Text(describeMailError(e))));
    }
  }

  Future<void> _showItemMenu(MailItem item) async {
    final m = item.message;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(m.isSeen ? Icons.mark_email_unread_outlined : Icons.drafts_outlined),
              title: Text(m.isSeen ? 'Markeren als ongelezen' : 'Markeren als gelezen'),
              onTap: () => Navigator.pop(c, 'seen'),
            ),
            ListTile(
              leading: Icon(m.isFlagged ? Icons.star : Icons.star_border),
              title: Text(m.isFlagged ? 'Ster verwijderen' : 'Ster toevoegen'),
              onTap: () => Navigator.pop(c, 'flag'),
            ),
            if (_canArchive(item))
              ListTile(
                leading: const Icon(Icons.archive_outlined),
                title: const Text('Archiveren'),
                onTap: () => Navigator.pop(c, 'archive'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Verwijderen'),
              onTap: () => Navigator.pop(c, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'seen':
        await _toggleSeen(item);
      case 'flag':
        await _toggleFlag(item);
      case 'archive':
        _removeWithUndo(item, archive: true);
      case 'delete':
        await _confirmAndDelete(item);
    }
  }

  Future<MessageOutcome> _openItem(MailItem item) async {
    final m = item.message;
    final wasSeen = m.isSeen;
    final outcome = await Navigator.push<MessageOutcome>(
          context,
          MaterialPageRoute(
            builder: (_) => MessageScreen(
              account: item.account,
              folder: item.folder,
              folders: _foldersByAccount[item.account.id] ?? [item.folder],
              header: m,
              service: widget.service,
            ),
          ),
        ) ??
        MessageOutcome.none;
    if (!mounted) return outcome;
    await _syncAccountData(); // beantwoorden kan de instellingen hebben aangepast
    switch (outcome) {
      case MessageOutcome.delete:
        _removeWithUndo(item, archive: false);
      case MessageOutcome.archive:
        _removeWithUndo(item, archive: true);
      case MessageOutcome.changed:
        _refresh();
      case MessageOutcome.none:
        if (!wasSeen && !m.isSeen) {
          setState(() => m.isSeen = true);
          _refresh(); // ongelezen-tellers bijwerken
        }
    }
    return outcome;
  }

  Future<void> _openThread(MailThread t) async {
    if (t.length == 1) {
      await _openItem(t.latest);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ThreadScreen(thread: t, onOpen: _openItem)),
    );
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------- zoeken

  Future<void> _runSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    setState(() => _searching = true);
    try {
      final targets = _unified
          ? [for (final a in _imapAccounts) (a, MailFolder.inbox)]
          : [(_account!, _folder!)];
      final results = await Future.wait(targets.map((t) async {
        final msgs = await _service.search(t.$1.imap!, t.$2.encodedPath, q,
            count: _settings.fetchCount);
        return [for (final m in msgs) MailItem(t.$1, t.$2, m)];
      }));
      if (!mounted) return;
      setState(() => _searchResults = sortByDate(results.expand((r) => r)));
    } catch (e) {
      _messenger?.showSnackBar(SnackBar(content: Text(describeMailError(e))));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _closeSearch({bool rebuild = true}) {
    void reset() {
      _searchOpen = false;
      _searchResults = null;
      _searchCtrl.clear();
    }

    rebuild ? setState(reset) : reset();
  }

  // ------------------------------------------------------------- weergave

  String get _title {
    if (_unified) return 'Alle inboxen';
    return _folder?.displayName ?? 'Verzonden';
  }

  @override
  Widget build(BuildContext context) {
    // Opnieuw opbouwen bij gewijzigde instellingen (bijv. gesprekken groeperen).
    SettingsScope.of(context);
    if (_loadingAccounts) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_account == null) return _welcome();

    final canSearch = _unified || (_account!.imap != null && _folder != null);
    return Scaffold(
      appBar: AppBar(
        leading: _searchOpen
            ? IconButton(
                tooltip: 'Zoeken sluiten',
                icon: const Icon(Icons.arrow_back),
                onPressed: _closeSearch,
              )
            : null,
        title: _searchOpen
            ? TextField(
                key: const Key('search'),
                controller: _searchCtrl,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Zoeken in ${_title.toLowerCase()}',
                  border: InputBorder.none,
                ),
                onSubmitted: _runSearch,
              )
            : Text(_title),
        actions: [
          if (!_searchOpen && canSearch)
            IconButton(
              tooltip: 'Zoeken',
              icon: const Icon(Icons.search),
              onPressed: () => setState(() => _searchOpen = true),
            ),
          if (!_searchOpen)
            IconButton(
              tooltip: 'Vernieuwen',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _refresh,
            ),
        ],
        bottom: (_loading && (_items.isNotEmpty || _localSent.isNotEmpty)) || _searching
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      drawer: _drawer(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _compose,
        icon: const Icon(Icons.edit),
        label: const Text('Opstellen'),
      ),
      body: RefreshIndicator(onRefresh: _refresh, child: _body()),
    );
  }

  Widget _welcome() => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.mail_outline, size: 80, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 16),
                Text('Welkom', style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 8),
                const Text('Koppel je eigen SMTP-server om te beginnen.',
                    textAlign: TextAlign.center),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: () => _addOrEditAccount(),
                  icon: const Icon(Icons.add),
                  label: const Text('Account toevoegen'),
                ),
              ],
            ),
          ),
        ),
      );

  static IconData _iconFor(FolderRole role) => switch (role) {
        FolderRole.inbox => Icons.inbox,
        FolderRole.drafts => Icons.drafts_outlined,
        FolderRole.sent => Icons.send_outlined,
        FolderRole.archive => Icons.archive_outlined,
        FolderRole.junk => Icons.report_gmailerrorred,
        FolderRole.trash => Icons.delete_outline,
        FolderRole.other => Icons.folder_outlined,
      };

  Widget _drawer() {
    final acc = _account!;
    final theme = Theme.of(context);
    final folders = _folders;
    final firstCustom = folders.indexWhere((f) => f.role == FolderRole.other);
    return Drawer(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          UserAccountsDrawerHeader(
            accountName: Text(acc.displayName),
            accountEmail: Text(acc.email),
            currentAccountPicture: CircleAvatar(
              child: Text(acc.displayName.isEmpty ? '?' : acc.displayName[0].toUpperCase()),
            ),
          ),
          if (_imapAccounts.length > 1)
            ListTile(
              leading: const Icon(Icons.all_inbox),
              title: const Text('Alle inboxen'),
              selected: _unified,
              onTap: () {
                Navigator.pop(context);
                if (!_unified) _selectUnified();
              },
            ),
          if (acc.imap == null)
            ListTile(
              leading: const Icon(Icons.send_outlined),
              title: const Text('Verzonden'),
              subtitle: const Text('Lokaal — geen IMAP ingesteld'),
              selected: true,
              onTap: () => Navigator.pop(context),
            )
          else if (folders.isEmpty)
            const ListTile(
              leading: SizedBox(
                  width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              title: Text('Mappen laden...'),
            ),
          for (var i = 0; i < folders.length; i++) ...[
            if (i == firstCustom)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Text('Mappen', style: TextStyle(color: Colors.grey)),
              ),
            ListTile(
              contentPadding: EdgeInsets.only(left: 16.0 + 20 * folders[i].depth, right: 16),
              leading: Icon(_iconFor(folders[i].role)),
              title: Text(folders[i].displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: folders[i].unseen > 0 && folders[i].role != FolderRole.trash
                  ? Text('${folders[i].unseen}',
                      style: TextStyle(
                          color: theme.colorScheme.primary, fontWeight: FontWeight.bold))
                  : null,
              selected: !_unified && folders[i].encodedPath == _folder?.encodedPath,
              onTap: () => _openFolder(folders[i]),
            ),
          ],
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Accounts', style: TextStyle(color: Colors.grey)),
          ),
          for (final a in _accounts)
            ListTile(
              leading: Icon(
                  a.id == acc.id && !_unified ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(a.email),
              subtitle: Text('${a.smtp.host}:${a.smtp.port}'),
              onTap: () {
                Navigator.pop(context);
                if (a.id != acc.id || _unified) _selectAccount(a);
              },
              trailing: PopupMenuButton<String>(
                onSelected: (v) {
                  Navigator.pop(context);
                  v == 'edit' ? _addOrEditAccount(a) : _deleteAccount(a);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Bewerken')),
                  PopupMenuItem(value: 'delete', child: Text('Verwijderen')),
                ],
              ),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Account toevoegen'),
            onTap: () {
              Navigator.pop(context);
              _addOrEditAccount();
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings_outlined),
            title: const Text('Instellingen'),
            onTap: _openSettings,
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final isLocal = !_unified && _account!.imap == null;
    final empty = isLocal ? _localSent.isEmpty : _items.isEmpty;
    if (_loading && empty && _searchResults == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return _centeredScrollable(Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.error),
          const SizedBox(height: 12),
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _refresh, child: const Text('Opnieuw proberen')),
        ],
      ));
    }
    return isLocal ? _localSentList() : _messageList();
  }

  Widget _centeredScrollable(Widget child) => LayoutBuilder(
        builder: (context, c) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: SizedBox(
            height: c.maxHeight,
            child: Center(child: Padding(padding: const EdgeInsets.all(24), child: child)),
          ),
        ),
      );

  Widget _messageList() {
    final searching = _searchResults != null;
    final source = (_searchResults ?? _items).where((i) => !_hidden.contains(i.key)).toList();
    if (source.isEmpty) {
      return _centeredScrollable(Text(searching
          ? 'Geen resultaten voor "${_searchCtrl.text.trim()}"'
          : _searchOpen
              ? 'Typ een zoekterm en druk op Enter'
              : '$_title is leeg'));
    }
    final threads = groupThreads(source, enabled: _settings.groupThreads && !searching);
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: threads.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) => _threadTile(threads[i]),
    );
  }

  Widget _threadTile(MailThread t) {
    final item = t.latest;
    final m = item.message;
    // In Verzonden/Concepten is de ontvanger interessanter dan de afzender.
    final showRecipient =
        item.folder.role == FolderRole.sent || item.folder.role == FolderRole.drafts;
    final addr = showRecipient ? m.to?.firstOrNull : m.from?.firstOrNull;
    final name = addr?.personalName ?? addr?.email ?? 'Onbekend';
    final unread = t.unread > 0;
    final style = TextStyle(fontWeight: unread ? FontWeight.bold : FontWeight.normal);
    final scheme = Theme.of(context).colorScheme;
    final subject = m.decodeSubject() ?? '(geen onderwerp)';

    final tile = ListTile(
      leading: CircleAvatar(child: Text(name.isEmpty ? '?' : name[0].toUpperCase())),
      title: Row(children: [
        Expanded(
          child: Text(showRecipient ? 'Aan: $name' : name,
              style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (t.length > 1)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text('${t.length}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ),
      ]),
      subtitle: Text(_unified ? '$subject\n${item.account.email}' : subject,
          style: style, maxLines: _unified ? 2 : 1, overflow: TextOverflow.ellipsis),
      isThreeLine: _unified,
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(_formatDate(m.decodeDate()), style: const TextStyle(fontSize: 12)),
          InkResponse(
            radius: 18,
            onTap: item.uid == null ? null : () => _toggleFlag(item),
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Icon(
                t.flagged ? Icons.star : Icons.star_border,
                key: Key('star_${item.key}'),
                size: 20,
                color: t.flagged ? Colors.amber : scheme.outline,
                semanticLabel: t.flagged ? 'Ster verwijderen' : 'Ster toevoegen',
              ),
            ),
          ),
        ],
      ),
      onTap: () => _openThread(t),
      onLongPress: item.uid == null ? null : () => _showItemMenu(item),
    );
    // Vegen alleen voor losse berichten: bij een gesprek is niet duidelijk welk bericht.
    if (t.length > 1 || item.uid == null) return tile;

    final archive = _settings.swipeLeft == SwipeAction.archive && _canArchive(item);
    return Dismissible(
      key: ValueKey(item.key),
      background: _swipeBackground(
        alignment: Alignment.centerLeft,
        color: scheme.primaryContainer,
        icon: m.isSeen ? Icons.mark_email_unread_outlined : Icons.drafts_outlined,
        label: m.isSeen ? 'Ongelezen' : 'Gelezen',
        foreground: scheme.onPrimaryContainer,
      ),
      secondaryBackground: _swipeBackground(
        alignment: Alignment.centerRight,
        color: archive ? scheme.tertiaryContainer : scheme.errorContainer,
        icon: archive ? Icons.archive_outlined : Icons.delete_outline,
        label: archive ? 'Archiveren' : 'Verwijderen',
        foreground: archive ? scheme.onTertiaryContainer : scheme.onErrorContainer,
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.startToEnd) {
          _toggleSeen(item);
          return false; // bericht blijft staan
        }
        if (archive) {
          _removeWithUndo(item, archive: true);
          return true;
        }
        return _confirmAndDelete(item);
      },
      child: tile,
    );
  }

  Widget _swipeBackground({
    required Alignment alignment,
    required Color color,
    required IconData icon,
    required String label,
    required Color foreground,
  }) =>
      Container(
        color: color,
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: foreground),
            const SizedBox(width: 8),
            Text(label, style: TextStyle(color: foreground)),
          ],
        ),
      );

  Widget _localSentList() {
    if (_localSent.isEmpty) {
      return _centeredScrollable(const Text('Nog geen verzonden berichten'));
    }
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: _localSent.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final m = _localSent[i];
        return ListTile(
          leading: const CircleAvatar(child: Icon(Icons.send, size: 18)),
          title: Text('Aan: ${m.to.join(', ')}', maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(m.subject.isEmpty ? '(geen onderwerp)' : m.subject,
              maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Text(_formatDate(m.sentAt), style: const TextStyle(fontSize: 12)),
          onTap: () => showDialog(
            context: context,
            builder: (c) => AlertDialog(
              title: Text(m.subject.isEmpty ? '(geen onderwerp)' : m.subject),
              content: SingleChildScrollView(
                child: SelectableText(
                  'Aan: ${m.to.join(', ')}\n'
                  '${m.cc.isNotEmpty ? 'CC: ${m.cc.join(', ')}\n' : ''}'
                  '${DateFormat('d MMM yyyy HH:mm').format(m.sentAt)}\n\n${m.body}',
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c), child: const Text('Sluiten')),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatDate(DateTime? d) {
    if (d == null) return '';
    final local = d.toLocal();
    final now = DateTime.now();
    if (local.year == now.year && local.month == now.month && local.day == now.day) {
      return DateFormat('HH:mm').format(local);
    }
    if (local.year == now.year) return DateFormat('d MMM').format(local);
    return DateFormat('d-M-yyyy').format(local);
  }
}
