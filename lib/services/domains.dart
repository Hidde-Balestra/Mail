/// Tweede-niveau-labels die bij de extensie horen (bijv. `example.co.uk`).
const _secondLevel = {'co', 'com', 'org', 'net', 'gov', 'ac', 'edu'};

/// Het domein dat iemand registreert: `mail.winkel.nl` → `winkel.nl`,
/// `www.shop.co.uk` → `shop.co.uk`. Een benadering zonder de volledige
/// Public Suffix List; goed genoeg om domeinen met elkaar te vergelijken.
String registrableDomain(String host) {
  var h = host.trim().toLowerCase();
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  final labels = h.split('.');
  if (labels.length <= 2 || isIpHost(h)) return h;
  final n = labels.last.length == 2 && _secondLevel.contains(labels[labels.length - 2]) ? 3 : 2;
  return labels.sublist(labels.length - n).join('.');
}

bool sameDomain(String a, String b) => registrableDomain(a) == registrableDomain(b);

/// Het deel na de `@`, of `null`.
String? emailDomain(String? email) {
  final at = email?.lastIndexOf('@') ?? -1;
  return at < 0 || at == email!.length - 1 ? null : email.substring(at + 1).toLowerCase();
}

bool isIpHost(String host) =>
    host.contains(':') || RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
