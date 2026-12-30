import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_settings.dart';

/// Houdt de [AppSettings] bij en bewaart ze in SharedPreferences.
class SettingsController extends ChangeNotifier {
  static const _key = 'app_settings';

  AppSettings _settings;
  SettingsController([this._settings = const AppSettings()]);

  AppSettings get value => _settings;

  /// Leest de opgeslagen instellingen (zonder listeners te storen bij een fout).
  static Future<AppSettings> read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const AppSettings();
    try {
      return AppSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const AppSettings();
    }
  }

  Future<void> load() async {
    _settings = await read();
    notifyListeners();
  }

  Future<void> update(AppSettings Function(AppSettings s) change) async {
    _settings = change(_settings);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(_settings.toJson()));
  }

  Future<void> trustSender(String email) => update((s) =>
      s.copyWith(trustedSenders: {...s.trustedSenders, email.toLowerCase()}));

  Future<void> untrustSender(String email) => update((s) => s.copyWith(
      trustedSenders: {...s.trustedSenders}..remove(email.toLowerCase())));

  Future<void> setAccountMuted(String accountId, bool muted) => update((s) => s.copyWith(
      mutedAccounts: muted
          ? {...s.mutedAccounts, accountId}
          : ({...s.mutedAccounts}..remove(accountId))));

  /// [rule] is een adres of `@domein`, zie [AppSettings.parseMutedSender].
  Future<void> setSenderMuted(String rule, bool muted) => update((s) => s.copyWith(
      mutedSenders: muted
          ? {...s.mutedSenders, rule.toLowerCase()}
          : ({...s.mutedSenders}..remove(rule.toLowerCase()))));
}

/// Maakt de [SettingsController] beschikbaar in de widgetboom.
class SettingsScope extends InheritedNotifier<SettingsController> {
  const SettingsScope({super.key, required SettingsController controller, required super.child})
      : super(notifier: controller);

  static SettingsController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SettingsScope>();
    assert(scope != null, 'Geen SettingsScope gevonden');
    return scope!.notifier!;
  }

  /// Zonder afhankelijkheid (voor gebruik in callbacks).
  static SettingsController read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsScope>()!.notifier!;
}
