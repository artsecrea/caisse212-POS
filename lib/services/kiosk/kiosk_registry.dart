import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' hide Component;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../providers/database_providers.dart' show databaseProvider;

/// A kiosk asking to be paired, waiting for someone at the till.
class KioskPairingRequest {
  final String id;

  /// Shown on the kiosk AND on the till: the person approving checks they
  /// match, so they approve the kiosk in front of them and not another one.
  final String code;
  final String deviceId;
  final String deviceName;
  final String? platform;
  final String? appVersion;
  final String? address;
  final DateTime createdAt;
  final DateTime expiresAt;

  /// PENDING, APPROVED, REJECTED or EXPIRED.
  String status;
  int? kioskId;
  String? kioskName;

  /// Handed out once on the first poll after approval, then forgotten.
  String? _token;

  KioskPairingRequest({
    required this.id,
    required this.code,
    required this.deviceId,
    required this.deviceName,
    this.platform,
    this.appVersion,
    this.address,
    required this.createdAt,
    required this.expiresAt,
    this.status = 'PENDING',
  });
}

/// The last state a kiosk reported (heartbeat) and whether it holds a stream.
class KioskPresence {
  final int kioskId;
  final DateTime lastSeen;
  final bool live;
  final String? screen;
  final String? appVersion;
  final String? address;
  final String? printerStatus;
  final String? catalogueVersion;

  const KioskPresence({
    required this.kioskId,
    required this.lastSeen,
    this.live = false,
    this.screen,
    this.appVersion,
    this.address,
    this.printerStatus,
    this.catalogueVersion,
  });

  /// A kiosk beats every 60 s; two missed beats and it is offline.
  static const onlineWindow = Duration(seconds: 150);

  bool onlineAt(DateTime now) => live || now.difference(lastSeen) < onlineWindow;

  KioskPresence copyWith({
    DateTime? lastSeen,
    bool? live,
    String? screen,
    String? appVersion,
    String? address,
    String? printerStatus,
    String? catalogueVersion,
  }) =>
      KioskPresence(
        kioskId: kioskId,
        lastSeen: lastSeen ?? this.lastSeen,
        live: live ?? this.live,
        screen: screen ?? this.screen,
        appVersion: appVersion ?? this.appVersion,
        address: address ?? this.address,
        printerStatus: printerStatus ?? this.printerStatus,
        catalogueVersion: catalogueVersion ?? this.catalogueVersion,
      );
}

String hashKioskToken(String token) =>
    sha256.convert(utf8.encode(token)).toString();

/// Pairing, tokens and presence for self-service kiosks.
///
/// Pairing requests and presence live in memory: they describe the room right
/// now. What must survive a restart (the kiosk row and its token hash) is in
/// the `kiosks` table.
class KioskRegistry {
  final AppDatabase _db;
  final DateTime Function() _now;
  final Random _random;

  static const pairingTtl = Duration(minutes: 5);
  static const maxPending = 16;

  final Map<String, KioskPairingRequest> _requests = {};
  final Map<int, KioskPresence> _presence = {};
  final Map<int, int> _streams = {};
  final _changes = StreamController<void>.broadcast();

  KioskRegistry(this._db, {DateTime Function()? now, Random? random})
      : _now = now ?? DateTime.now,
        _random = random ?? Random.secure();

  /// Pairing requests, presence or kiosk rows changed: the Devices screen
  /// redraws.
  Stream<void> get changes => _changes.stream;

  // ---------------------------------------------------------------- pairing

  KioskPairingRequest startPairing({
    required String deviceId,
    required String deviceName,
    String? platform,
    String? appVersion,
    String? address,
  }) {
    _purge();
    // The same kiosk asking again (restarted app, retry) keeps its request
    // and its code, so the person at the till is not chasing a moving number.
    for (final r in _requests.values) {
      if (r.deviceId == deviceId && r.status == 'PENDING') return r;
    }
    while (_requests.length >= maxPending) {
      _requests.remove(_requests.keys.first);
    }
    final now = _now();
    final code = _random.nextInt(1000000).toString().padLeft(6, '0');
    final request = KioskPairingRequest(
      id: 'pr_${_hex(12)}',
      code: '${code.substring(0, 3)} ${code.substring(3)}',
      deviceId: deviceId,
      deviceName: deviceName.trim().isEmpty ? 'Borne' : deviceName.trim(),
      platform: platform,
      appVersion: appVersion,
      address: address,
      createdAt: now,
      expiresAt: now.add(pairingTtl),
    );
    _requests[request.id] = request;
    _changes.add(null);
    return request;
  }

  /// The request's state for the kiosk polling it. The token rides along
  /// exactly once.
  Map<String, dynamic>? pollPairing(String requestId) {
    _purge();
    final r = _requests[requestId];
    if (r == null) return null;
    final body = <String, dynamic>{'status': r.status};
    if (r.status == 'APPROVED') {
      body['kioskId'] = r.kioskId;
      body['kioskName'] = r.kioskName;
      if (r._token != null) {
        body['kioskToken'] = r._token;
        r._token = null;
        // Delivered: nothing left to wait for.
        _requests.remove(requestId);
        _changes.add(null);
      }
    }
    return body;
  }

  List<KioskPairingRequest> pendingRequests() {
    _purge();
    return _requests.values.where((r) => r.status == 'PENDING').toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  /// Approves [requestId]: the kiosk row for its device is created (or reused
  /// when the device was paired before) and given a fresh token, which
  /// revokes any older one.
  Future<Kiosk?> approve(String requestId, {String? name}) async {
    _purge();
    final r = _requests[requestId];
    if (r == null || r.status != 'PENDING') return null;
    final token = 'kt_${_hex(32)}';
    final now = _now();
    final kioskName = (name == null || name.trim().isEmpty) ? r.deviceName : name.trim();

    final kiosk = await _db.transaction(() async {
      final existing = await (_db.select(_db.kiosks)
            ..where((k) => k.deviceId.equals(r.deviceId)))
          .getSingleOrNull();
      final companion = KiosksCompanion(
        name: Value(kioskName),
        ip: Value(r.address),
        isActive: const Value(true),
        deviceId: Value(r.deviceId),
        tokenHash: Value(hashKioskToken(token)),
        platform: Value(r.platform),
        appVersion: Value(r.appVersion),
        pairedAt: Value(now),
        updatedAt: Value(now),
      );
      if (existing != null) {
        await (_db.update(_db.kiosks)..where((k) => k.id.equals(existing.id)))
            .write(companion);
        return (_db.select(_db.kiosks)..where((k) => k.id.equals(existing.id)))
            .getSingle();
      }
      final maxId = await (_db.selectOnly(_db.kiosks)
            ..addColumns([_db.kiosks.id.max()]))
          .map((row) => row.read(_db.kiosks.id.max()))
          .getSingle();
      final id = (maxId ?? 0) + 1;
      await _db.into(_db.kiosks).insert(companion.copyWith(
            id: Value(id),
            createdAt: Value(now),
          ));
      return (_db.select(_db.kiosks)..where((k) => k.id.equals(id))).getSingle();
    });

    r
      ..status = 'APPROVED'
      ..kioskId = kiosk.id
      ..kioskName = kiosk.name
      .._token = token;
    _changes.add(null);
    return kiosk;
  }

  void reject(String requestId) {
    final r = _requests[requestId];
    if (r == null || r.status != 'PENDING') return;
    r.status = 'REJECTED';
    _changes.add(null);
  }

  /// Takes the kiosk's token away: its next call answers KIOSK_NOT_PAIRED.
  Future<void> unpair(int kioskId) async {
    await (_db.update(_db.kiosks)..where((k) => k.id.equals(kioskId))).write(
        KiosksCompanion(
            tokenHash: const Value(null), updatedAt: Value(_now())));
    _presence.remove(kioskId);
    _changes.add(null);
  }

  Future<void> setEnabled(int kioskId, bool enabled) async {
    await (_db.update(_db.kiosks)..where((k) => k.id.equals(kioskId))).write(
        KiosksCompanion(isActive: Value(enabled), updatedAt: Value(_now())));
    _changes.add(null);
  }

  // ------------------------------------------------------------------- auth

  /// The kiosk row behind a request's `X-Kiosk-Id` + bearer token, or null
  /// when they do not match a paired kiosk. A disabled kiosk is still
  /// returned (the caller answers KIOSK_DISABLED rather than "not paired").
  Future<Kiosk?> authenticate(String? deviceId, String? token) async {
    if (deviceId == null || deviceId.isEmpty || token == null || token.isEmpty) {
      return null;
    }
    final row = await (_db.select(_db.kiosks)
          ..where((k) => k.deviceId.equals(deviceId)))
        .getSingleOrNull();
    if (row == null || row.tokenHash == null) return null;
    return _constantTimeEquals(row.tokenHash!, hashKioskToken(token)) ? row : null;
  }

  /// Whether [deviceId] belongs to a paired kiosk (for `/health`).
  Future<bool> isPaired(String? deviceId) async {
    if (deviceId == null || deviceId.isEmpty) return false;
    final row = await (_db.select(_db.kiosks)
          ..where((k) => k.deviceId.equals(deviceId)))
        .getSingleOrNull();
    return row?.tokenHash != null;
  }

  // --------------------------------------------------------------- presence

  void seen(int kioskId,
      {String? screen,
      String? appVersion,
      String? address,
      String? printerStatus,
      String? catalogueVersion}) {
    final now = _now();
    final before = _presence[kioskId];
    _presence[kioskId] = (before ?? KioskPresence(kioskId: kioskId, lastSeen: now))
        .copyWith(
      lastSeen: now,
      live: (_streams[kioskId] ?? 0) > 0,
      screen: screen,
      appVersion: appVersion,
      address: address,
      printerStatus: printerStatus,
      catalogueVersion: catalogueVersion,
    );
    if (before == null || before.screen != screen || before.printerStatus != printerStatus) {
      _changes.add(null);
    }
  }

  void streamOpened(int kioskId, {String? address}) {
    _streams[kioskId] = (_streams[kioskId] ?? 0) + 1;
    seen(kioskId, address: address);
    _changes.add(null);
  }

  void streamClosed(int kioskId) {
    final left = (_streams[kioskId] ?? 1) - 1;
    if (left <= 0) {
      _streams.remove(kioskId);
    } else {
      _streams[kioskId] = left;
    }
    final p = _presence[kioskId];
    if (p != null) _presence[kioskId] = p.copyWith(live: left > 0, lastSeen: _now());
    _changes.add(null);
  }

  KioskPresence? presenceOf(int kioskId) => _presence[kioskId];

  bool isOnline(int kioskId) => _presence[kioskId]?.onlineAt(_now()) ?? false;

  // ---------------------------------------------------------------- helpers

  void _purge() {
    final now = _now();
    var changed = false;
    for (final r in _requests.values) {
      if (r.status == 'PENDING' && now.isAfter(r.expiresAt)) {
        r.status = 'EXPIRED';
        changed = true;
      }
    }
    // Finished requests linger a little so a late poll still learns the
    // outcome, then go.
    _requests.removeWhere((_, r) =>
        r.status != 'PENDING' && now.difference(r.expiresAt) > pairingTtl);
    if (changed) _changes.add(null);
  }

  String _hex(int bytes) => List<int>.generate(bytes, (_) => _random.nextInt(256))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  void dispose() => _changes.close();
}

final kioskRegistryProvider = Provider<KioskRegistry>((ref) {
  final registry = KioskRegistry(ref.watch(databaseProvider));
  ref.onDispose(registry.dispose);
  return registry;
});

/// Redraws the Devices screen's kiosk panel on every registry change and every
/// few seconds, so a kiosk that went quiet flips to offline on its own.
final kioskRegistryTickProvider = StreamProvider.autoDispose<int>((ref) async* {
  final registry = ref.watch(kioskRegistryProvider);
  var tick = 0;
  yield tick;
  final controller = StreamController<int>();
  final timer = Timer.periodic(const Duration(seconds: 5), (_) {
    if (!controller.isClosed) controller.add(++tick);
  });
  final sub = registry.changes.listen((_) {
    if (!controller.isClosed) controller.add(++tick);
  });
  ref.onDispose(() {
    timer.cancel();
    sub.cancel();
    controller.close();
  });
  yield* controller.stream;
});
