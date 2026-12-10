import 'dart:io';

import 'package:path/path.dart' as p;

/// Turns an untrusted file name from an offer into a safe base name.
///
/// * keeps only the last path component (no absolute paths, no traversal);
/// * removes control characters and characters invalid on macOS/Android/FAT;
/// * Unicode NFC is preserved as sent (Dart has no built-in normaliser);
/// * forbids "", ".", ".." and leading dots (no hidden files);
/// * limits the length to 200 UTF-16 code units, keeping the extension.
String sanitizeFileName(String raw) {
  var name = raw.replaceAll('\\', '/');
  name = name.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '';
  name = name.replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"|?*]'), '_');
  name = name.trim();
  while (name.startsWith('.')) {
    name = name.substring(1);
  }
  if (name.isEmpty) name = 'fichier';
  if (name.length > 200) {
    final ext = p.extension(name);
    final keepExt = ext.length <= 20 ? ext : '';
    name = name.substring(0, 200 - keepExt.length) + keepExt;
  }
  return name;
}

/// Returns a path in [dir] that does not exist yet: "photo.jpg",
/// "photo (1).jpg", "photo (2).jpg"... Existing files are never overwritten.
String uniqueDestination(String dir, String safeName) {
  final base = p.basenameWithoutExtension(safeName);
  final ext = p.extension(safeName);
  var candidate = p.join(dir, safeName);
  var i = 1;
  while (File(candidate).existsSync() || Directory(candidate).existsSync()) {
    candidate = p.join(dir, '$base ($i)$ext');
    i++;
  }
  return candidate;
}
