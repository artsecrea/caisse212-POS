import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../shared_storage.dart';
import 'kiosk_profile.dart' show kioskMediaPathPrefix;

/// Why a file could not be added to the kiosk media.
class KioskMediaException implements Exception {
  /// `TOO_LARGE` or `UNSUPPORTED`.
  final String code;
  const KioskMediaException(this.code);

  @override
  String toString() => 'KioskMediaException($code)';
}

/// The idle-screen images and videos and the order-type photos the owner
/// uploads on the till, served to kiosks at `/kiosk/v1/assets/media/<file>`.
///
/// A file is stored under the first 16 hex of its sha256: the same file is
/// stored once, and a name never changes content, so kiosks cache it forever.
class KioskMediaStore {
  final Future<Directory> Function() _directory;

  KioskMediaStore(this._directory);

  static const maxBytes = 300 * 1024 * 1024;
  static final namePattern =
      RegExp(r'^[a-f0-9]{16}\.(jpg|jpeg|png|webp|gif|mp4|webm|mov|m4v)$');

  static const _types = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'gif': 'image/gif',
    'mp4': 'video/mp4',
    'webm': 'video/webm',
    'mov': 'video/quicktime',
    'm4v': 'video/x-m4v',
  };

  static const imageExtensions = ['jpg', 'jpeg', 'png', 'webp', 'gif'];
  static const videoExtensions = ['mp4', 'webm', 'mov', 'm4v'];

  static String _extensionOf(String path) =>
      p.extension(path).replaceFirst('.', '').toLowerCase();

  static String contentType(String name) =>
      _types[_extensionOf(name)] ?? 'application/octet-stream';

  static bool isVideo(String pathOrUrl) =>
      videoExtensions.contains(_extensionOf(Uri.tryParse(pathOrUrl)?.path ?? pathOrUrl));

  /// The file name behind a served path, or null for an outside URL.
  static String? nameOf(String url) => url.startsWith(kioskMediaPathPrefix)
      ? url.substring(kioskMediaPathPrefix.length)
      : null;

  /// The machine-wide folder next to the database when the till runs on
  /// shared storage, else the app's own support folder.
  static Future<Directory> defaultDirectory() async {
    final shared = SharedStorage.active;
    final base = shared != null
        ? p.join(shared, 'data')
        : (await getApplicationSupportDirectory()).path;
    return Directory(p.join(base, 'kiosk_media'));
  }

  /// Copies [source] in and returns the path kiosks load it from.
  Future<String> add(File source) async {
    final ext = _extensionOf(source.path);
    if (!_types.containsKey(ext)) throw const KioskMediaException('UNSUPPORTED');
    if (await source.length() > maxBytes) throw const KioskMediaException('TOO_LARGE');
    final digest = await sha256.bind(source.openRead()).first;
    final name = '${digest.toString().substring(0, 16)}.$ext';
    final dir = await _directory();
    await dir.create(recursive: true);
    final target = File(p.join(dir.path, name));
    if (!await target.exists()) {
      // Through a temporary name: a kiosk must never read half a file.
      final partial = File('${target.path}.part');
      await source.copy(partial.path);
      await partial.rename(target.path);
    }
    return '$kioskMediaPathPrefix$name';
  }

  /// The stored file for a served [name], or null.
  Future<File?> file(String name) async {
    if (!namePattern.hasMatch(name)) return null;
    final f = File(p.join((await _directory()).path, name));
    return await f.exists() ? f : null;
  }

  /// Deletes every stored file not in [keep]; returns how many went.
  Future<int> prune(Set<String> keep) async {
    final dir = await _directory();
    if (!await dir.exists()) return 0;
    var removed = 0;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = p.basename(e.path);
      if (keep.contains(name)) continue;
      if (!namePattern.hasMatch(name) && !name.endsWith('.part')) continue;
      try {
        await e.delete();
        removed++;
      } catch (_) {
        // A file a kiosk is streaming right now goes at the next save.
      }
    }
    return removed;
  }
}

final kioskMediaStoreProvider =
    Provider<KioskMediaStore>((ref) => KioskMediaStore(KioskMediaStore.defaultDirectory));
