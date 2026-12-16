import 'dart:async';

/// Acties die pas na een korte vertraging worden uitgevoerd, zodat de
/// gebruiker ze nog kan terugdraaien ("Ongedaan maken").
class PendingActions {
  final Duration delay;
  final void Function(Object key, Object error)? onError;
  final _pending = <Object, (Timer, Future<void> Function())>{};

  PendingActions({this.delay = const Duration(seconds: 5), this.onError});

  bool isPending(Object key) => _pending.containsKey(key);
  int get length => _pending.length;

  /// Plant [action] onder [key]. Een bestaande actie met dezelfde sleutel wordt vervangen.
  void schedule(Object key, Future<void> Function() action) {
    _pending.remove(key)?.$1.cancel();
    final timer = Timer(delay, () => _run(key));
    _pending[key] = (timer, action);
  }

  /// Annuleert de actie; geeft `true` als er iets te annuleren viel.
  bool cancel(Object key) {
    final entry = _pending.remove(key);
    entry?.$1.cancel();
    return entry != null;
  }

  Future<void> _run(Object key) async {
    final entry = _pending.remove(key);
    if (entry == null) return;
    try {
      await entry.$2();
    } catch (e) {
      onError?.call(key, e);
    }
  }

  /// Voert alle openstaande acties direct uit (bijv. bij afsluiten van het scherm).
  Future<void> flush() async {
    final keys = _pending.keys.toList();
    for (final k in keys) {
      _pending[k]?.$1.cancel();
    }
    await Future.wait(keys.map(_run));
  }
}
