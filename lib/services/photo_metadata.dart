import 'dart:typed_data';

enum PhotoResult {
  /// Geen foto, of niets te verwijderen.
  unchanged,

  /// Metadata verwijderd.
  cleaned,

  /// Foto of video waarvan we de metadata niet kunnen verwijderen.
  unsupported,
}

/// Verwijdert locatie, camera-gegevens e.d. uit een foto, zonder de foto
/// opnieuw te comprimeren. Ondersteunt JPEG, PNG en WebP. Alleen de draairichting
/// blijft bewaard, anders zou de foto gekanteld aankomen.
(Uint8List, PhotoResult) stripPhotoMetadata(String name, Uint8List data) {
  try {
    final cleaned = switch (data) {
      [0xFF, 0xD8, 0xFF, ...] => _jpeg(data),
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, ...] => _png(data),
      [0x52, 0x49, 0x46, 0x46, _, _, _, _, 0x57, 0x45, 0x42, 0x50, ...] => _webp(data),
      _ => null,
    };
    if (cleaned != null) {
      return cleaned.length == data.length && _equal(cleaned, data)
          ? (data, PhotoResult.unchanged)
          : (cleaned, PhotoResult.cleaned);
    }
  } on FormatException {
    return (data, PhotoResult.unsupported);
  } on RangeError {
    return (data, PhotoResult.unsupported);
  }
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  const other = {
    'heic', 'heif', 'avif', 'tif', 'tiff', 'dng', 'raw', 'cr2', 'nef', 'arw',
    'mp4', 'mov', 'm4v', '3gp',
  };
  // Aan de inhoud herkennen (ftyp-container of TIFF), ook bij een andere naam.
  final container = data.length > 12 && String.fromCharCodes(data.sublist(4, 8)) == 'ftyp';
  final tiff = data.length > 4 &&
      (data[0] == 0x49 && data[1] == 0x49 && data[2] == 0x2A ||
          data[0] == 0x4D && data[1] == 0x4D && data[3] == 0x2A);
  return (
    data,
    other.contains(ext) || container || tiff ? PhotoResult.unsupported : PhotoResult.unchanged
  );
}

bool _equal(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _startsWith(Uint8List d, int at, String s) {
  if (at + s.length > d.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (d[at + i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

Uint8List _jpeg(Uint8List d) {
  final body = BytesBuilder();
  var orientation = 1;
  var i = 2;
  var ended = false;
  while (!ended) {
    if (d[i] != 0xFF) throw const FormatException('JPEG-marker verwacht');
    while (d[i + 1] == 0xFF) {
      i++; // opvulbytes
    }
    final marker = d[i + 1];
    if (marker == 0xD9) {
      // Alles na het einde (bijv. de video van een "motion photo") vervalt.
      body.add(const [0xFF, 0xD9]);
      ended = true;
      break;
    }
    final len = (d[i + 2] << 8) | d[i + 3];
    final end = i + 2 + len;
    if (len < 2 || end > d.length) throw const FormatException('JPEG-segment te lang');
    var keep = true;
    if (marker >= 0xE0 && marker <= 0xEF) {
      // Alleen wat nodig is om de foto goed weer te geven: JFIF, kleurprofiel, Adobe.
      keep = marker == 0xE0 && _startsWith(d, i + 4, 'JFIF\x00') ||
          marker == 0xE2 && _startsWith(d, i + 4, 'ICC_PROFILE\x00') ||
          marker == 0xEE && _startsWith(d, i + 4, 'Adobe');
      if (marker == 0xE1 && _startsWith(d, i + 4, 'Exif\x00\x00')) {
        orientation = _exifOrientation(Uint8List.sublistView(d, i + 10, end));
      }
    } else if (marker == 0xFE) {
      keep = false; // commentaar
    }
    if (keep) body.add(Uint8List.sublistView(d, i, end));
    i = end;
    if (marker == 0xDA) {
      // Beelddata: loopt door tot een marker die geen RSTn of 0xFF00 is.
      final start = i;
      while (!(d[i] == 0xFF && d[i + 1] != 0 && !(d[i + 1] >= 0xD0 && d[i + 1] <= 0xD7))) {
        i++;
      }
      body.add(Uint8List.sublistView(d, start, i));
    }
  }
  final out = BytesBuilder()..add(const [0xFF, 0xD8]);
  if (orientation > 1) {
    out.add([
      0xFF, 0xE1, 0x00, 0x22, // APP1, lengte 34
      0x45, 0x78, 0x69, 0x66, 0, 0, // Exif
      0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8, // TIFF, big-endian
      0, 1, // één veld
      0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0,
      0, 0, 0, 0,
    ]);
  }
  out.add(body.takeBytes());
  return out.takeBytes();
}

int _exifOrientation(Uint8List tiff) {
  try {
    final b = ByteData.sublistView(tiff);
    final e = tiff[0] == 0x49 ? Endian.little : Endian.big;
    final ifd = b.getUint32(4, e);
    final count = b.getUint16(ifd, e);
    for (var i = 0; i < count; i++) {
      final at = ifd + 2 + i * 12;
      if (b.getUint16(at, e) == 0x0112) {
        final v = b.getUint16(at + 8, e);
        return v >= 1 && v <= 8 ? v : 1;
      }
    }
  } on RangeError {
    // Kapotte EXIF: dan geen draairichting.
  }
  return 1;
}

Uint8List _png(Uint8List d) {
  const drop = {'eXIf', 'tEXt', 'zTXt', 'iTXt', 'tIME'};
  final b = ByteData.sublistView(d);
  final out = BytesBuilder()..add(Uint8List.sublistView(d, 0, 8));
  var i = 8;
  while (true) {
    final end = i + 12 + b.getUint32(i);
    if (end > d.length) throw const FormatException('PNG-blok te lang');
    final type = String.fromCharCodes(d, i + 4, i + 8);
    if (!drop.contains(type)) out.add(Uint8List.sublistView(d, i, end));
    i = end;
    if (type == 'IEND') return out.takeBytes();
  }
}

Uint8List _webp(Uint8List d) {
  final b = ByteData.sublistView(d);
  final riffEnd = 8 + b.getUint32(4, Endian.little);
  if (riffEnd > d.length) throw const FormatException('WebP te kort');
  final chunks = BytesBuilder();
  var i = 12;
  while (i + 8 <= riffEnd) {
    final size = b.getUint32(i + 4, Endian.little);
    final end = i + 8 + size + (size.isOdd ? 1 : 0);
    if (end > d.length) throw const FormatException('WebP-blok te lang');
    final type = String.fromCharCodes(d, i, i + 4);
    if (type != 'EXIF' && type != 'XMP ') {
      final chunk = Uint8List.fromList(Uint8List.sublistView(d, i, end));
      if (type == 'VP8X') chunk[8] &= ~0x0C; // vlaggen "heeft EXIF/XMP" uit
      chunks.add(chunk);
    }
    i = end;
  }
  final body = chunks.takeBytes();
  final head = Uint8List.fromList(Uint8List.sublistView(d, 0, 12));
  ByteData.sublistView(head).setUint32(4, body.length + 4, Endian.little);
  return (BytesBuilder()
        ..add(head)
        ..add(body))
      .takeBytes();
}
