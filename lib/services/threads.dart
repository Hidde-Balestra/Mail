import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;

import '../models/mail_account.dart';
import 'mail_service.dart';

/// Een bericht in de lijst, samen met het account en de map waar het in staat
/// (nodig voor "Alle inboxen", waar berichten van meerdere accounts staan).
class MailItem {
  final MailAccount account;
  final MailFolder folder;
  final MimeMessage message;

  const MailItem(this.account, this.folder, this.message);

  int? get uid => message.uid;

  /// Unieke sleutel binnen de app (account + map + UID).
  String get key => '${account.id}|${folder.encodedPath}|${message.uid}';
}

/// Een gesprek: berichten met hetzelfde (genormaliseerde) onderwerp, nieuwste eerst.
class MailThread {
  final List<MailItem> items;
  const MailThread(this.items);

  MailItem get latest => items.first;
  int get length => items.length;
  int get unread => items.where((i) => !i.message.isSeen).length;
  bool get flagged => items.any((i) => i.message.isFlagged);
}

final _prefix = RegExp(
  r'^\s*((re|aw|antw|sv|vs|fwd?|wg|doorst|tr|rif)(\[\d+\])?\s*:\s*)+',
  caseSensitive: false,
);

/// Onderwerp zonder "Re:", "Fwd:", "Antw:", "Doorst:" enz., in kleine letters.
String normalizeSubject(String? subject) {
  var s = (subject ?? '').trim();
  s = s.replaceFirst(_prefix, '');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
}

/// Sorteert berichten op datum, nieuwste eerst (onbekende datum achteraan).
List<MailItem> sortByDate(Iterable<MailItem> items) {
  final list = items.toList();
  list.sort((a, b) {
    final da = a.message.decodeDate();
    final db = b.message.decodeDate();
    if (da == null && db == null) return 0;
    if (da == null) return 1;
    if (db == null) return -1;
    return db.compareTo(da);
  });
  return list;
}

/// Groepeert [items] (al gesorteerd, nieuwste eerst) in gesprekken. Een gesprek
/// staat op de plek van zijn nieuwste bericht. Zonder [enabled] wordt elk bericht
/// een eigen "gesprek".
List<MailThread> groupThreads(List<MailItem> items, {bool enabled = true}) {
  if (!enabled) return [for (final i in items) MailThread([i])];
  final groups = <String, List<MailItem>>{};
  final order = <String>[];
  var n = 0;
  for (final item in items) {
    final subject = normalizeSubject(item.message.decodeSubject());
    // Zonder onderwerp niet samenvoegen: dat zijn meestal losse berichten.
    final key = subject.isEmpty ? '#${n++}' : '${item.account.id}|$subject';
    final list = groups.putIfAbsent(key, () {
      order.add(key);
      return [];
    });
    list.add(item);
  }
  return [for (final k in order) MailThread(groups[k]!)];
}
