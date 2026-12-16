import 'package:enough_mail/enough_mail.dart' hide MailAccount, ServerConfig;

/// Wat we de vorige keer van de inbox wisten.
class InboxState {
  final int uidValidity;
  final int lastUid;
  const InboxState(this.uidValidity, this.lastUid);

  Map<String, dynamic> toJson() => {'v': uidValidity, 'u': lastUid};

  static InboxState? fromJson(Object? json) {
    if (json is! Map) return null;
    final v = json['v'], u = json['u'];
    return v is int && u is int ? InboxState(v, u) : null;
  }

  @override
  bool operator ==(Object other) =>
      other is InboxState && other.uidValidity == uidValidity && other.lastUid == lastUid;

  @override
  int get hashCode => Object.hash(uidValidity, lastUid);
}

class NewMailResult {
  /// Ongelezen berichten die sinds de vorige controle zijn binnengekomen.
  final List<MimeMessage> fresh;
  final InboxState state;
  const NewMailResult(this.fresh, this.state);
}

/// Bepaalt welke van de [unseen] berichten nieuw zijn ten opzichte van [previous].
///
/// Bij de eerste controle (of als de server de UID's opnieuw heeft genummerd,
/// te zien aan een andere UIDVALIDITY) wordt niets gemeld: dan leggen we alleen
/// het beginpunt vast, anders krijg je een melding voor elke oude ongelezen mail.
NewMailResult computeNewMail({
  required InboxState? previous,
  required int uidValidity,
  required int highestUid,
  required List<MimeMessage> unseen,
}) {
  final fresh = previous == null || previous.uidValidity != uidValidity
      ? <MimeMessage>[]
      : unseen.where((m) => (m.uid ?? 0) > previous.lastUid).toList();
  fresh.sort((a, b) => (b.uid ?? 0).compareTo(a.uid ?? 0));
  var last = highestUid;
  for (final m in unseen) {
    if ((m.uid ?? 0) > last) last = m.uid!;
  }
  if (previous != null && previous.uidValidity == uidValidity && previous.lastUid > last) {
    last = previous.lastUid;
  }
  return NewMailResult(fresh, InboxState(uidValidity, last));
}

/// Tekst voor een melding: titel en inhoud.
(String, String) notificationText(String accountEmail, List<MimeMessage> fresh) {
  String sender(MimeMessage m) {
    final a = m.from?.firstOrNull;
    final n = a?.personalName;
    return n != null && n.isNotEmpty ? n : a?.email ?? 'Onbekend';
  }

  if (fresh.length == 1) {
    final m = fresh.first;
    return (sender(m), m.decodeSubject() ?? '(geen onderwerp)');
  }
  final names = fresh.map(sender).toSet().take(3).join(', ');
  return ('${fresh.length} nieuwe berichten', '$accountEmail · $names');
}
