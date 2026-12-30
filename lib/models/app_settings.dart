import 'package:flutter/material.dart';

/// Wanneer externe afbeeldingen in HTML-mails geladen worden.
enum RemoteImagePolicy {
  /// Blokkeren, behalve voor vertrouwde afzenders (met knop "Afbeeldingen laden").
  ask,

  /// Altijd laden (trackers worden nog steeds verwijderd).
  always;

  String get label => switch (this) {
        RemoteImagePolicy.ask => 'Eerst vragen',
        RemoteImagePolicy.always => 'Altijd laden',
      };
}

/// Wat er gebeurt als je een bericht in de lijst naar links veegt.
enum SwipeAction {
  delete,
  archive;

  String get label => switch (this) {
        SwipeAction.delete => 'Verwijderen',
        SwipeAction.archive => 'Archiveren',
      };
}

/// App-brede instellingen (niet per account).
@immutable
class AppSettings {
  final ThemeMode themeMode;

  /// ARGB-waarde van de accentkleur.
  final int accentColor;

  /// Schaal van de mailtekst (1.0 = normaal).
  final double mailTextScale;
  final RemoteImagePolicy remoteImages;

  /// E-mailadressen (lowercase) waarvan afbeeldingen altijd geladen worden.
  final Set<String> trustedSenders;
  final bool confirmDelete;
  final SwipeAction swipeLeft;

  /// Aantal berichten dat per map wordt opgehaald.
  final int fetchCount;
  final bool groupThreads;
  final bool notifications;

  /// Hoe vaak (in minuten) op nieuwe mail wordt gecontroleerd. Android staat
  /// minimaal 15 minuten toe.
  final int notificationInterval;

  /// Id's van accounts waarvoor geen meldingen komen.
  final Set<String> mutedAccounts;

  /// Afzenders zonder meldingen (lowercase): een adres (`info@winkel.nl`) of een
  /// heel domein (`@winkel.nl`, inclusief subdomeinen).
  final Set<String> mutedSenders;

  /// Locatie en andere metadata verwijderen uit foto's die je verstuurt.
  final bool stripPhotoMetadata;

  static const accentChoices = <int>[
    0xFF3B6FD8, // blauw (standaard)
    0xFF0F9D8A, // groen-blauw
    0xFF2E7D32, // groen
    0xFFE8711A, // oranje
    0xFFC2185B, // roze
    0xFF6A4FC9, // paars
    0xFF546E7A, // grijsblauw
  ];
  static const fetchCountChoices = <int>[25, 50, 100, 200];
  static const intervalChoices = <int>[15, 30, 60, 180];

  const AppSettings({
    this.themeMode = ThemeMode.system,
    this.accentColor = 0xFF3B6FD8,
    this.mailTextScale = 1.0,
    this.remoteImages = RemoteImagePolicy.ask,
    this.trustedSenders = const {},
    this.confirmDelete = false,
    this.swipeLeft = SwipeAction.delete,
    this.fetchCount = 50,
    this.groupThreads = false,
    this.notifications = false,
    this.notificationInterval = 15,
    this.mutedAccounts = const {},
    this.mutedSenders = const {},
    this.stripPhotoMetadata = true,
  });

  Color get accent => Color(accentColor);

  bool shouldLoadImagesFrom(String? sender) =>
      remoteImages == RemoteImagePolicy.always ||
      (sender != null && trustedSenders.contains(sender.toLowerCase()));

  /// Maakt van invoer een regel voor [mutedSenders]: een adres, of `@domein`.
  /// Geeft `null` als het geen van beide is.
  static String? parseMutedSender(String input) {
    final v = input.trim().toLowerCase();
    final m = RegExp(r'^([^\s@<>,;]*@)?((?:[^\s@<>,;.]+\.)+[^\s@<>,;.]+)$').firstMatch(v);
    if (m == null) return null;
    return m[1] == null ? '@$v' : v;
  }

  /// Of het hele domein van [sender] gedempt is.
  bool isDomainMuted(String? sender) {
    final at = sender?.lastIndexOf('@') ?? -1;
    if (at < 0) return false;
    final domain = sender!.substring(at + 1).toLowerCase();
    return mutedSenders.any((r) =>
        r.startsWith('@') && (domain == r.substring(1) || domain.endsWith('.${r.substring(1)}')));
  }

  /// Of er voor [sender] geen melding moet komen.
  bool isSenderMuted(String? sender) =>
      sender != null && (mutedSenders.contains(sender.toLowerCase()) || isDomainMuted(sender));

  AppSettings copyWith({
    ThemeMode? themeMode,
    int? accentColor,
    double? mailTextScale,
    RemoteImagePolicy? remoteImages,
    Set<String>? trustedSenders,
    bool? confirmDelete,
    SwipeAction? swipeLeft,
    int? fetchCount,
    bool? groupThreads,
    bool? notifications,
    int? notificationInterval,
    Set<String>? mutedAccounts,
    Set<String>? mutedSenders,
    bool? stripPhotoMetadata,
  }) =>
      AppSettings(
        themeMode: themeMode ?? this.themeMode,
        accentColor: accentColor ?? this.accentColor,
        mailTextScale: mailTextScale ?? this.mailTextScale,
        remoteImages: remoteImages ?? this.remoteImages,
        trustedSenders: trustedSenders ?? this.trustedSenders,
        confirmDelete: confirmDelete ?? this.confirmDelete,
        swipeLeft: swipeLeft ?? this.swipeLeft,
        fetchCount: fetchCount ?? this.fetchCount,
        groupThreads: groupThreads ?? this.groupThreads,
        notifications: notifications ?? this.notifications,
        notificationInterval: notificationInterval ?? this.notificationInterval,
        mutedAccounts: mutedAccounts ?? this.mutedAccounts,
        mutedSenders: mutedSenders ?? this.mutedSenders,
        stripPhotoMetadata: stripPhotoMetadata ?? this.stripPhotoMetadata,
      );

  Map<String, dynamic> toJson() => {
        'themeMode': themeMode.name,
        'accentColor': accentColor,
        'mailTextScale': mailTextScale,
        'remoteImages': remoteImages.name,
        'trustedSenders': trustedSenders.toList()..sort(),
        'confirmDelete': confirmDelete,
        'swipeLeft': swipeLeft.name,
        'fetchCount': fetchCount,
        'groupThreads': groupThreads,
        'notifications': notifications,
        'notificationInterval': notificationInterval,
        'mutedAccounts': mutedAccounts.toList()..sort(),
        'mutedSenders': mutedSenders.toList()..sort(),
        'stripPhotoMetadata': stripPhotoMetadata,
      };

  /// Leest instellingen; onbekende of ontbrekende waarden vallen terug op de standaard.
  factory AppSettings.fromJson(Map<String, dynamic> json) {
    const d = AppSettings();
    T pick<T>(String key, T fallback) {
      final v = json[key];
      return v is T ? v : fallback;
    }

    Set<String> pickSet(String key) {
      final v = json[key];
      return v is List ? v.whereType<String>().toSet() : const {};
    }

    E pickEnum<E extends Enum>(List<E> values, String key, E fallback) {
      final v = json[key];
      return values.where((e) => e.name == v).firstOrNull ?? fallback;
    }

    final scale = json['mailTextScale'];
    return AppSettings(
      themeMode: pickEnum(ThemeMode.values, 'themeMode', d.themeMode),
      accentColor: pick('accentColor', d.accentColor),
      mailTextScale:
          scale is num ? scale.toDouble().clamp(0.8, 1.6) : d.mailTextScale,
      remoteImages: pickEnum(RemoteImagePolicy.values, 'remoteImages', d.remoteImages),
      trustedSenders: pickSet('trustedSenders'),
      confirmDelete: pick('confirmDelete', d.confirmDelete),
      swipeLeft: pickEnum(SwipeAction.values, 'swipeLeft', d.swipeLeft),
      fetchCount: pick('fetchCount', d.fetchCount),
      groupThreads: pick('groupThreads', d.groupThreads),
      notifications: pick('notifications', d.notifications),
      notificationInterval: pick('notificationInterval', d.notificationInterval),
      mutedAccounts: pickSet('mutedAccounts'),
      mutedSenders: pickSet('mutedSenders'),
      stripPhotoMetadata: pick('stripPhotoMetadata', d.stripPhotoMetadata),
    );
  }
}
