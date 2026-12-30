import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Tijdelijke kopieën van bijlagen die met een andere app geopend zijn.
class AttachmentCache {
  static Future<Directory> _root() async =>
      Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}bijlagen');

  /// Schrijft [data] naar een eigen map per bericht/bijlage ([key]).
  static Future<File> write(String key, String fileName, List<int> data) async {
    final dir = Directory('${(await _root()).path}${Platform.pathSeparator}$key');
    await dir.create(recursive: true);
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    return file.writeAsBytes(data, flush: true);
  }

  /// Verwijdert kopieën ouder dan [olderThan] (standaard alles). Bestanden die
  /// nog in gebruik zijn, komen een volgende keer aan de beurt.
  static Future<void> clear({Duration olderThan = Duration.zero, Directory? root}) async {
    try {
      final dir = root ?? await _root();
      if (!await dir.exists()) return;
      final limit = DateTime.now().subtract(olderThan);
      await for (final e in dir.list()) {
        try {
          // De tijd van het bestand telt: die van de map verandert niet als
          // dezelfde bijlage opnieuw geopend wordt.
          var newest = DateTime.fromMillisecondsSinceEpoch(0);
          if (e is Directory) {
            await for (final f in e.list(recursive: true)) {
              final t = (await f.stat()).modified;
              if (t.isAfter(newest)) newest = t;
            }
          } else {
            newest = (await e.stat()).modified;
          }
          if (olderThan == Duration.zero || newest.isBefore(limit)) {
            await e.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (_) {}
  }
}
