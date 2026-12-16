import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'services/notifications.dart';
import 'services/settings_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = SettingsController();
  await settings.load();
  try {
    await MailNotifications.init();
  } catch (_) {
    // Meldingen zijn een extraatje: de app moet ook zonder werken.
  }
  runApp(MailClientApp(settings: settings));
}

class MailClientApp extends StatelessWidget {
  final SettingsController settings;
  final Widget home;

  const MailClientApp({super.key, required this.settings, this.home = const HomeScreen()});

  static ThemeData _theme(Color seed, Brightness brightness) => ThemeData(
        colorSchemeSeed: seed,
        brightness: brightness,
        useMaterial3: true,
        inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
      );

  @override
  Widget build(BuildContext context) {
    return SettingsScope(
      controller: settings,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final s = settings.value;
          return MaterialApp(
            title: 'Mail Client',
            debugShowCheckedModeBanner: false,
            themeMode: s.themeMode,
            theme: _theme(s.accent, Brightness.light),
            darkTheme: _theme(s.accent, Brightness.dark),
            home: home,
          );
        },
      ),
    );
  }
}
