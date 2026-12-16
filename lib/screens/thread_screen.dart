import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/threads.dart';
import 'message_screen.dart';

/// Toont alle berichten van één gesprek; een tik opent het bericht.
class ThreadScreen extends StatefulWidget {
  final MailThread thread;

  /// Opent een bericht en geeft terug wat er mee gebeurd is.
  final Future<MessageOutcome> Function(MailItem item) onOpen;

  const ThreadScreen({super.key, required this.thread, required this.onOpen});

  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  late final List<MailItem> _items = [...widget.thread.items];

  Future<void> _open(MailItem item) async {
    final outcome = await widget.onOpen(item);
    if (!mounted) return;
    setState(() {
      if (outcome == MessageOutcome.delete || outcome == MessageOutcome.archive) {
        _items.remove(item);
      }
    });
    if (_items.isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final subject = widget.thread.latest.message.decodeSubject() ?? '(geen onderwerp)';
    return Scaffold(
      appBar: AppBar(title: Text(subject, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: ListView.separated(
        itemCount: _items.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final m = _items[i].message;
          final from = m.from?.firstOrNull;
          final name = from?.personalName ?? from?.email ?? 'Onbekend';
          final date = m.decodeDate();
          final style = TextStyle(fontWeight: m.isSeen ? FontWeight.normal : FontWeight.bold);
          return ListTile(
            leading: CircleAvatar(child: Text(name.isEmpty ? '?' : name[0].toUpperCase())),
            title: Text(name, style: style),
            subtitle: Text(m.decodeSubject() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: date == null
                ? null
                : Text(DateFormat('d MMM HH:mm').format(date.toLocal()),
                    style: const TextStyle(fontSize: 12)),
            onTap: () => _open(_items[i]),
          );
        },
      ),
    );
  }
}
