import 'dart:async';

import 'package:drift/drift.dart' hide Component;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../../data/database/app_database.dart';
import '../../providers/database_providers.dart'
    show apiServiceProvider, categoryScopeProvider, databaseProvider;
import '../account_status_store.dart';
import '../lan_notification_hub.dart';
import '../z_day_resolver.dart';
import 'kiosk_catalogue.dart';
import 'kiosk_profile.dart';

/// Whether kiosks may take orders right now, and why not.
class KioskOpenState {
  final bool open;

  /// NO_SESSION, KIOSK_ORDERING_OFF or ACCOUNT_DISABLED.
  final String? reason;

  const KioskOpenState(this.open, [this.reason]);

  Map<String, dynamic> toJson() => {'open': open, 'closedReason': reason};

  @override
  bool operator ==(Object other) =>
      other is KioskOpenState && other.open == open && other.reason == reason;

  @override
  int get hashCode => Object.hash(open, reason);
}

/// The catalogue as kiosks see it, rebuilt only when something it is made of
/// was written, and the nudges that tell kiosks to come and fetch.
///
/// Watches the tables instead of hooking each writer (catalogue sync, the 86
/// button, the cloud pull…), like [KdsChangeSignal]. Events carry versions,
/// never payloads (docs/KIOSK_API.md §4.6):
/// * `catalogue` — prices, products or rules moved; reload on idle;
/// * `availability` — only "86" flags moved; grey out at once;
/// * `open` — kiosk ordering opened or closed;
/// * `config` — the kiosk profile changed; reload on idle.
class KioskLiveService {
  static String channel(int kioskId) => 'kiosk:$kioskId';
  static const allChannel = 'kiosk:*';

  final AppDatabase _db;
  final Ref _ref;
  final LanNotificationHub _hub;
  final Duration delay;

  KioskCatalogue? _catalogue;
  Future<KioskCatalogue>? _building;
  bool _dirty = true;
  KioskOpenState? _lastOpen;
  KioskCatalogue? _announced;

  StreamSubscription<Set<TableUpdate>>? _catalogueSub;
  StreamSubscription<Set<TableUpdate>>? _sessionSub;
  StreamSubscription<Object?>? _accountSub;
  ProviderSubscription<KioskProfile>? _profileSub;
  ProviderSubscription<List<int>?>? _scopeSub;
  Timer? _timer;

  KioskLiveService(this._db, this._ref, this._hub,
      {this.delay = const Duration(seconds: 1)});

  bool get isRunning => _catalogueSub != null;

  void start() {
    if (_catalogueSub != null) return;
    _catalogueSub = _db
        .tableUpdates(TableUpdateQuery.onAllTables([
          _db.categories,
          _db.products,
          _db.productVariants,
          _db.variantAttributeValues,
          _db.components,
          _db.componentGroups,
          _db.productComponents,
          _db.productComponentGroups,
        ]))
        .listen((_) {
      _dirty = true;
      _schedule();
    });
    _sessionSub = _db
        .tableUpdates(TableUpdateQuery.onAllTables([_db.cashSessions]))
        .listen((_) => _schedule());
    _accountSub = AccountStatusStore.changes.listen((_) => _schedule());
    _profileSub = _ref.listen<KioskProfile>(kioskProfileProvider, (_, __) {
      if (_hub.subscriberCount(allChannel) > 0) {
        _hub.publish(allChannel, const LanEvent('config', {}));
      }
      _schedule();
    });
    _scopeSub = _ref.listen<List<int>?>(categoryScopeProvider, (_, __) {
      _dirty = true;
      _schedule();
    });
  }

  Future<void> stop() async {
    await _catalogueSub?.cancel();
    await _sessionSub?.cancel();
    await _accountSub?.cancel();
    _profileSub?.close();
    _scopeSub?.close();
    _catalogueSub = null;
    _sessionSub = null;
    _accountSub = null;
    _profileSub = null;
    _scopeSub = null;
    _timer?.cancel();
    _timer = null;
    // Stopped = blind to writes: the next read rebuilds.
    _dirty = true;
  }

  /// The current catalogue, rebuilt first when a write made it stale.
  /// Concurrent callers share one build.
  Future<KioskCatalogue> catalogue() {
    final cached = _catalogue;
    if (!_dirty && cached != null) return Future.value(cached);
    return _building ??= () async {
      try {
        _dirty = false;
        final built = await buildKioskCatalogue(_db,
            scope: _ref.read(categoryScopeProvider));
        _catalogue = built;
        return built;
      } catch (e) {
        _dirty = true;
        rethrow;
      } finally {
        _building = null;
      }
    }();
  }

  Future<KioskOpenState> openState() async {
    if (_ref.read(apiServiceProvider).isAccountBlocked) {
      return const KioskOpenState(false, 'ACCOUNT_DISABLED');
    }
    if (!_ref.read(kioskProfileProvider).enabled) {
      return const KioskOpenState(false, 'KIOSK_ORDERING_OFF');
    }
    // The shift, not who is logged in: a kiosk keeps selling while the
    // cashier steps away, but not into a paused or closed shift.
    if (await ZDayResolver(_db).activeSession() == null) {
      return const KioskOpenState(false, 'NO_SESSION');
    }
    return const KioskOpenState(true);
  }

  /// Throttled like [KdsChangeSignal]: the first write schedules one check
  /// [delay] later and every write until then rides along, so a catalogue
  /// sync of 500 rows is one rebuild.
  void _schedule() {
    if (_timer != null) return;
    _timer = Timer(delay, () async {
      _timer = null;
      try {
        await _publishChanges();
      } catch (e) {
        Logger.instance.warning('KioskLiveService: change check failed: $e');
      }
    });
  }

  Future<void> _publishChanges() async {
    // Nobody listening: leave the rebuild to the next request, and forget what
    // was announced (the next subscriber is told the versions in its hello).
    if (_hub.subscriberCount(allChannel) == 0) {
      _announced = null;
      _lastOpen = null;
      return;
    }
    final after = await catalogue();
    final announced = _announced;
    // Compared with what kiosks were last TOLD, not with the previous build: a
    // request may have rebuilt the catalogue before this timer fired.
    if (announced != null && announced.version != after.version) {
      _hub.publish(allChannel, LanEvent('catalogue', {'version': after.version}));
    } else if (announced != null &&
        announced.availabilityVersion != after.availabilityVersion) {
      _hub.publish(allChannel, LanEvent('availability', after.availability()));
    }
    _announced = after;
    final open = await openState();
    if (_lastOpen != null && _lastOpen != open) {
      _hub.publish(allChannel, LanEvent('open', open.toJson()));
    }
    _lastOpen = open;
  }

  /// Tells one kiosk its pairing is gone, so it drops the token at once
  /// instead of on its next call.
  void publishRevoked(int kioskId) {
    _hub.publish(channel(kioskId), const LanEvent('pairing', {'status': 'REVOKED'}));
  }

  /// Records what a kiosk that just subscribed was told in its hello, so the
  /// first change after that is announced.
  void noteSubscribed(KioskCatalogue catalogue, KioskOpenState open) {
    _announced ??= catalogue;
    _lastOpen ??= open;
  }
}

final kioskLiveServiceProvider = Provider<KioskLiveService>((ref) {
  final service = KioskLiveService(
    ref.watch(databaseProvider),
    ref,
    ref.watch(lanNotificationHubProvider),
  );
  ref.onDispose(service.stop);
  return service;
});
