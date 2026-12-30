import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'account_store.dart';
import 'attachment_cache.dart';
import 'mail_service.dart';
import 'new_mail.dart';
import 'settings_controller.dart';

/// Meldingen bij nieuwe mail. Alleen op Android: daar controleert een
/// achtergrondtaak (WorkManager) periodiek de inbox van elk IMAP-account.
class MailNotifications {
  static const _task = 'check-mail';
  static const _stateKey = 'inbox_states';
  static const _channel = AndroidNotificationDetails(
    'new_mail',
    'Nieuwe mail',
    channelDescription: 'Melding bij nieuwe berichten in de inbox',
    importance: Importance.defaultImportance,
    priority: Priority.defaultPriority,
    icon: 'ic_launcher_monochrome',
    category: AndroidNotificationCategory.email,
  );

  static bool get supported => !kIsWeb && Platform.isAndroid;

  static final _plugin = FlutterLocalNotificationsPlugin();

  static Future<void> _initPlugin() => _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_launcher_monochrome'),
        ),
      );

  /// Bij het starten van de app: WorkManager koppelen aan [callbackDispatcher].
  static Future<void> init() async {
    if (!supported) return;
    await Workmanager().initialize(callbackDispatcher);
  }

  /// Vraagt toestemming (Android 13+). Geeft `false` als de gebruiker weigert.
  static Future<bool> requestPermission() async {
    if (!supported) return false;
    await _initPlugin();
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return await android?.requestNotificationsPermission() ?? true;
  }

  /// Zet de periodieke controle aan of uit volgens de instellingen.
  static Future<void> schedule({required bool enabled, required int intervalMinutes}) async {
    if (!supported) return;
    if (!enabled) {
      await Workmanager().cancelByUniqueName(_task);
      return;
    }
    await Workmanager().registerPeriodicTask(
      _task,
      _task,
      frequency: Duration(minutes: intervalMinutes < 15 ? 15 : intervalMinutes),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }

  /// Eén controle: per account nieuwe ongelezen inbox-berichten melden.
  static Future<void> checkAll({MailService? service, AccountStore? store}) async {
    await AttachmentCache.clear(olderThan: const Duration(hours: 1));
    final settings = await SettingsController.read();
    if (!settings.notifications) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_stateKey);
    final states = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    final accounts = await (store ?? AccountStore()).loadAccounts();
    final mail = service ?? MailService();
    await _initPlugin();

    for (final a in accounts) {
      final imap = a.imap;
      if (imap == null) continue;
      if (settings.mutedAccounts.contains(a.id)) {
        // Beginpunt vergeten: na weer aanzetten geen meldingen voor alles van
        // de tussenliggende periode.
        states.remove(a.id);
        continue;
      }
      try {
        final result = await mail.checkInbox(imap, InboxState.fromJson(states[a.id]));
        states[a.id] = result.state.toJson();
        final fresh = result.fresh
            .where((m) => !settings.isSenderMuted(m.from?.firstOrNull?.email))
            .toList();
        if (fresh.isEmpty) continue;
        final (title, body) = notificationText(a.email, fresh);
        await _plugin.show(
          id: a.id.hashCode & 0x7fffffff,
          title: title,
          body: body,
          notificationDetails: const NotificationDetails(android: _channel),
        );
      } catch (_) {
        // Netwerk/inlogfout: volgende keer opnieuw proberen.
      }
    }
    await prefs.setString(_stateKey, jsonEncode(states));
  }
}

/// Startpunt van de achtergrondtaak (draait in een aparte isolate).
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await MailNotifications.checkAll();
    } catch (_) {}
    return true;
  });
}
