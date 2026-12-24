import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../../data/database/app_database.dart';
import '../../domain/models/line_payment.dart' show isLinePaid;
import '../../providers/database_providers.dart'
    show currentUserProvider, databaseProvider, sharedPreferencesProvider;
import '../../providers/network_provider.dart' show lastKnownOnlineStatusProvider;
import '../../providers/order_provider.dart' show orderRepositoryProvider;
import '../../providers/settings_provider.dart' show settingsProvider;
import '../../providers/sync_manager_provider.dart' show syncManagerProvider;
import '../../utils/order_code.dart';
import '../lan_notification_hub.dart';
import '../order_log_service.dart';
import '../product_cost_resolver.dart';
import '../z_day_resolver.dart';
import 'kiosk_catalogue.dart';
import 'kiosk_live_service.dart';
import 'kiosk_media_store.dart';
import 'kiosk_orders.dart';
import 'kiosk_profile.dart';
import 'kiosk_registry.dart';

/// `/kiosk/v1/*`: everything a self-service kiosk calls (docs/KIOSK_API.md).
///
/// Its own namespace with its own auth: a kiosk is paired and carries a token,
/// it never sends the server password and never calls `/orders` or
/// `/waiters/*`. Mounted by [ServerService]; [firePrints] is the till's
/// background print pipeline (kitchen + order ticket, by the print rules for
/// source KIOSK).
class KioskApi {
  final Ref _ref;
  final Future<void> Function(int orderId, String? cashierName) firePrints;

  KioskApi(this._ref, {required this.firePrints});

  static const _json = {'Content-Type': 'application/json; charset=utf-8'};

  AppDatabase get _db => _ref.read(databaseProvider);
  KioskRegistry get _registry => _ref.read(kioskRegistryProvider);
  KioskLiveService get _live => _ref.read(kioskLiveServiceProvider);

  Router get router {
    final r = Router();
    r.get('/health', _health);
    r.post('/pairing/requests', _startPairing);
    r.get('/pairing/requests/<id>', _pollPairing);
    r.get('/assets/logo', _logo);
    r.get('/assets/media/<name>', _media);

    r.get('/config', _authed(_config));
    r.get('/catalogue', _authed(_catalogue));
    r.get('/availability', _authed(_availability));
    r.get('/events', _authed(_events));
    r.post('/orders/verify', _authed(_verify));
    r.post('/orders', _authed(_place));
    r.get('/orders/<uid>', (Request req, String uid) => _authed((q, k) => _readOrder(q, k, uid))(req));
    r.post('/heartbeat', _authed(_heartbeat));
    r.all('/<ignored|.*>',
        (Request _) => _error(404, 'NOT_FOUND', 'Unknown kiosk endpoint'));
    return r;
  }

  // ------------------------------------------------------------------ plumbing

  static Response _ok(Object body, {int status = 200, Map<String, String>? headers}) =>
      Response(status, body: jsonEncode(body), headers: {..._json, ...?headers});

  static Response _error(int status, String code, String message,
          [Map<String, dynamic>? details]) =>
      Response(status,
          body: jsonEncode({
            'error': code,
            'message': message,
            if (details != null) 'details': details,
          }),
          headers: _json);

  static String? _address(Request r) {
    final info = r.context['shelf.io.connection_info'];
    try {
      return (info as dynamic)?.remoteAddress?.address as String?;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _body(Request r) async {
    try {
      final decoded = jsonDecode(await r.readAsString());
      return decoded is Map ? decoded.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// Bearer token + `X-Kiosk-Id`, checked against the paired kiosk rows.
  Handler _authed(FutureOr<Response> Function(Request, Kiosk) handler) {
    return (Request request) async {
      final auth = request.headers['authorization'] ?? '';
      final token = auth.toLowerCase().startsWith('bearer ') ? auth.substring(7).trim() : null;
      final kiosk = await _registry.authenticate(request.headers['x-kiosk-id'], token);
      if (kiosk == null) {
        return _error(401, 'KIOSK_NOT_PAIRED', 'Kiosk not paired with this till');
      }
      if (!kiosk.isActive) {
        return _error(403, 'KIOSK_DISABLED', 'Kiosk disabled on the till');
      }
      _registry.seen(kiosk.id,
          appVersion: request.headers['x-kiosk-version'], address: _address(request));
      return handler(request, kiosk);
    };
  }

  /// 503/423 when kiosks may not order right now, else null.
  Future<Response?> _closedResponse() async {
    final open = await _live.openState();
    if (open.open) return null;
    if (open.reason == 'ACCOUNT_DISABLED') {
      return _error(423, 'ACCOUNT_DISABLED', 'This till is deactivated.');
    }
    return _error(503, 'TILL_CLOSED', 'Kiosk ordering is closed',
        {'closedReason': open.reason});
  }

  KioskBusiness _business() {
    final prefs = _ref.read(sharedPreferencesProvider);
    final logo = prefs.getString('business_logo');
    return KioskBusiness(
      name: prefs.getString('business_name') ?? prefs.getString('pos_name') ?? '',
      address: prefs.getString('business_address'),
      phone: prefs.getString('business_phone'),
      hasLogo: logo != null && logo.isNotEmpty,
      currencySymbol: _ref.read(settingsProvider).currency,
    );
  }

  // ------------------------------------------------------------------ public

  Future<Response> _health(Request request) async {
    final deviceId = request.headers['x-kiosk-id'];
    final open = await _live.openState();
    KioskCatalogue? catalogue;
    try {
      catalogue = await _live.catalogue();
    } catch (e) {
      Logger.instance.warning('Kiosk health: catalogue build failed: $e');
    }
    Kiosk? row;
    if (deviceId != null && deviceId.isNotEmpty) {
      row = await (_db.select(_db.kiosks)..where((k) => k.deviceId.equals(deviceId)))
          .getSingleOrNull();
    }
    final prefs = _ref.read(sharedPreferencesProvider);
    return _ok({
      'status': 'ok',
      'api': 'kiosk/v1',
      'tillName': prefs.getString('pos_name') ?? prefs.getString('business_name') ?? 'Caisse',
      'paired': row?.tokenHash != null,
      if (row != null) 'kioskEnabled': row.isActive,
      ...open.toJson(),
      if (catalogue != null) 'catalogueVersion': catalogue.version,
      if (catalogue != null) 'availabilityVersion': catalogue.availabilityVersion,
      'serverTime': DateTime.now().toIso8601String(),
    });
  }

  Future<Response> _startPairing(Request request) async {
    final body = await _body(request);
    final deviceId = (body?['deviceId'] as String?)?.trim();
    if (body == null || deviceId == null || deviceId.length < 8 || deviceId.length > 128) {
      return _error(400, 'BAD_REQUEST', 'deviceId (8-128 characters) is required');
    }
    final r = _registry.startPairing(
      deviceId: deviceId,
      deviceName: (body['deviceName'] as String?) ?? 'Borne',
      platform: body['platform'] as String?,
      appVersion: body['appVersion'] as String?,
      address: _address(request),
    );
    return _ok({
      'requestId': r.id,
      'code': r.code,
      'expiresAt': r.expiresAt.toIso8601String(),
      'pollAfterSeconds': 2,
    }, status: 202);
  }

  Future<Response> _pollPairing(Request request, String id) async {
    final body = _registry.pollPairing(id);
    if (body == null) return _error(404, 'NOT_FOUND', 'Unknown pairing request');
    return _ok(body);
  }

  Future<Response> _logo(Request request) async {
    final raw = _ref.read(sharedPreferencesProvider).getString('business_logo');
    if (raw == null || raw.isEmpty) return _error(404, 'NOT_FOUND', 'No logo');
    try {
      final bytes = base64Decode(raw.contains(',') ? raw.split(',').last : raw);
      return Response.ok(bytes, headers: {
        'Content-Type': 'image/png',
        'Cache-Control': 'max-age=300',
      });
    } catch (_) {
      return _error(404, 'NOT_FOUND', 'No logo');
    }
  }

  /// An uploaded image or video. No auth, like the logo: the names are
  /// unguessable hashes and the content is what the shop shows its customers.
  /// One `Range: bytes=a-b` is honoured: video players seek with it.
  Future<Response> _media(Request request, String name) async {
    final file = await _ref.read(kioskMediaStoreProvider).file(name);
    if (file == null) return _error(404, 'NOT_FOUND', 'No such media');
    final length = await file.length();
    final headers = {
      'Content-Type': KioskMediaStore.contentType(name),
      'Cache-Control': 'public, max-age=31536000, immutable',
      'Accept-Ranges': 'bytes',
    };
    final range = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(request.headers['range']?.trim() ?? '');
    if (range != null && (range[1]!.isNotEmpty || range[2]!.isNotEmpty) && length > 0) {
      int start;
      int end;
      if (range[1]!.isEmpty) {
        // "bytes=-N": the last N bytes.
        final n = int.parse(range[2]!);
        start = (length - n).clamp(0, length - 1);
        end = length - 1;
      } else {
        start = int.parse(range[1]!);
        end = range[2]!.isEmpty ? length - 1 : int.parse(range[2]!).clamp(0, length - 1);
      }
      if (start >= length || start > end) {
        return Response(416, headers: {...headers, 'Content-Range': 'bytes */$length'});
      }
      return Response(206, body: file.openRead(start, end + 1), headers: {
        ...headers,
        'Content-Range': 'bytes $start-$end/$length',
        'Content-Length': '${end - start + 1}',
      });
    }
    return Response.ok(file.openRead(), headers: {...headers, 'Content-Length': '$length'});
  }

  // ------------------------------------------------------------------ reads

  Future<Response> _config(Request request, Kiosk kiosk) async {
    final body = kioskConfigBody(
      profile: _ref.read(kioskProfileProvider),
      business: _business(),
      kioskId: kiosk.id,
      kioskName: kiosk.name,
    );
    final etag = '"${body['version']}"';
    if (request.headers['if-none-match'] == etag) {
      return Response.notModified(headers: {'ETag': etag});
    }
    return _ok(body, headers: {'ETag': etag});
  }

  Future<Response> _catalogue(Request request, Kiosk kiosk) async {
    final catalogue = await _live.catalogue();
    if (request.headers['if-none-match'] == catalogue.etag) {
      return Response.notModified(headers: {'ETag': catalogue.etag});
    }
    return _ok(catalogue.body(), headers: {'ETag': catalogue.etag});
  }

  Future<Response> _availability(Request request, Kiosk kiosk) async =>
      _ok((await _live.catalogue()).availability());

  Future<Response> _events(Request request, Kiosk kiosk) async {
    final catalogue = await _live.catalogue();
    final open = await _live.openState();
    final hub = _ref.read(lanNotificationHubProvider);
    final stream = hub.subscribe(KioskLiveService.channel(kiosk.id), hello: {
      'kioskId': kiosk.id,
      'heartbeatSeconds': LanNotificationHub.heartbeatInterval.inSeconds,
      'catalogueVersion': catalogue.version,
      'availabilityVersion': catalogue.availabilityVersion,
      ...open.toJson(),
    });
    _live.noteSubscribed(catalogue, open);
    _registry.streamOpened(kiosk.id, address: _address(request));
    late final StreamSubscription<List<int>> sub;
    final out = StreamController<List<int>>(onCancel: () async {
      _registry.streamClosed(kiosk.id);
      await sub.cancel();
    });
    sub = stream.listen(out.add, onError: out.addError, onDone: out.close);
    return Response.ok(out.stream, headers: {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-cache',
      'Connection': 'keep-alive',
      'X-Accel-Buffering': 'no',
    }, context: {'shelf.io.buffer_output': false});
  }

  Future<Response> _heartbeat(Request request, Kiosk kiosk) async {
    final body = await _body(request) ?? const {};
    _registry.seen(
      kiosk.id,
      screen: body['screen'] as String?,
      appVersion: body['appVersion'] as String?,
      printerStatus: (body['printer'] as Map?)?['status'] as String?,
      catalogueVersion: body['catalogueVersion'] as String?,
      address: _address(request),
    );
    return _ok({'ok': true, 'serverTime': DateTime.now().toIso8601String()});
  }

  // ----------------------------------------------------------------- orders

  Future<Response> _verify(Request request, Kiosk kiosk) async {
    final body = await _body(request);
    if (body == null) return _error(400, 'BAD_REQUEST', 'JSON body expected');
    final closed = await _closedResponse();
    if (closed != null) return closed;
    final KioskCart cart;
    try {
      cart = KioskCart.fromJson(body);
    } on FormatException catch (e) {
      return _error(400, 'BAD_REQUEST', e.message);
    } catch (e) {
      return _error(400, 'BAD_REQUEST', 'Malformed cart');
    }
    final catalogue = await _live.catalogue();
    final quote = await quoteKioskCart(_db, cart, _ref.read(kioskProfileProvider),
        catalogueProductIds: catalogue.productIds);
    return _ok(quote.toJson(catalogueVersion: catalogue.version));
  }

  Future<Order?> _orderByUid(String uid) => (_db.select(_db.orders)
        ..where((o) => o.clientOrderUid.equals(uid))
        ..limit(1))
      .getSingleOrNull();

  Future<Response> _place(Request request, Kiosk kiosk) async {
    final body = await _body(request);
    if (body == null) return _error(400, 'BAD_REQUEST', 'JSON body expected');
    final uid = (body['clientOrderUid'] as String?)?.trim();
    if (uid == null || uid.length < 8 || uid.length > 64) {
      return _error(400, 'BAD_REQUEST', 'clientOrderUid (8-64 characters) is required');
    }
    final key = request.headers['idempotency-key'];
    if (key != null && key != uid) {
      return _error(400, 'BAD_REQUEST', 'Idempotency-Key must equal clientOrderUid');
    }

    // A retry of an order that went through: same answer, nothing new.
    final existing = await _orderByUid(uid);
    if (existing != null) return _replay(existing, kiosk);

    final closed = await _closedResponse();
    if (closed != null) return closed;

    final KioskCart cart;
    try {
      cart = KioskCart.fromJson(body);
    } on FormatException catch (e) {
      return _error(400, 'BAD_REQUEST', e.message);
    } catch (_) {
      return _error(400, 'BAD_REQUEST', 'Malformed cart');
    }
    final profile = _ref.read(kioskProfileProvider);
    final catalogue = await _live.catalogue();
    final quote = await quoteKioskCart(_db, cart, profile,
        catalogueProductIds: catalogue.productIds);
    final quoteJson = quote.toJson(catalogueVersion: catalogue.version);
    if (!quote.valid) {
      return _error(409, 'CART_INVALID', 'The cart has problems', quoteJson);
    }
    final expected = (body['expectedTotal'] as num?)?.toDouble();
    if (expected == null) {
      return _error(400, 'BAD_REQUEST', 'expectedTotal is required');
    }
    if ((expected - quote.total).abs() > 0.01) {
      return _error(409, 'PRICE_CHANGED', 'The total changed', quoteJson);
    }

    final session = await ZDayResolver(_db).activeSession();
    if (session == null) {
      return _error(503, 'TILL_CLOSED', 'No open cash session',
          {'closedReason': 'NO_SESSION'});
    }
    final settings = _ref.read(settingsProvider);
    final posUser = _ref.read(currentUserProvider);
    final zDay = await ZDayResolver(_db).forSessionOrCurrent(session.id);
    final reference = [
      (body['customerName'] as String?)?.trim(),
      (body['tableTag'] as String?)?.trim(),
    ].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
    final now = DateTime.now();

    late final int orderId;
    var replayed = false;
    try {
      orderId = await _db.transaction<int>(() async {
        // Re-checked inside the transaction: two sends of the same order that
        // raced past the check above must not both insert.
        final raced = await _orderByUid(uid);
        if (raced != null) {
          replayed = true;
          return raced.id;
        }
        final code = await _uniqueCode();
        final id = await _db.into(_db.orders).insert(OrdersCompanion.insert(
              code: code,
              // Born COMPLETED like every till order: "held" and "paid" are
              // derived from the lines, never written to the status.
              status: const drift.Value('COMPLETED'),
              type: drift.Value(cart.type),
              persons: const drift.Value(1),
              source: const drift.Value('KIOSK'),
              sourceId: drift.Value(kiosk.id),
              clientOrderUid: drift.Value(uid),
              reference: drift.Value(reference.isEmpty ? null : reference),
              createdBy: drift.Value(posUser?.id),
              takenBy: drift.Value(posUser?.id),
              sessionId: drift.Value(session.id),
              sessionOrderNo: drift.Value(await _db.nextSessionOrderNo(session.id,
                  mode: settings.orderNumberResetMode)),
              zDay: drift.Value(zDay),
              date: drift.Value(now),
              createdAt: drift.Value(now),
              updatedAt: drift.Value(now),
            ));
        final costs = ProductCostResolver(_db);
        for (final priced in quote.lines) {
          final item = priced.item;
          final lineId = await _db.into(_db.orderProducts).insert(
                OrderProductsCompanion.insert(
                  orderId: id,
                  productId: item.productId,
                  variantId: drift.Value(item.variantId),
                  quantity: drift.Value(item.quantity),
                  unitaryPrice: item.finalPrice,
                  cost: await costs.resolveValue(
                      productId: item.productId, variantId: item.variantId),
                  unitaryDiscount: drift.Value(item.discount),
                  note: drift.Value(item.note),
                  unitaryTva: drift.Value(item.tva),
                  state: drift.Value(settings.defaultKdsState),
                  zDay: drift.Value(zDay),
                ),
              );
          for (final c in item.components) {
            await _db.into(_db.orderProductComponents).insert(
                  OrderProductComponentsCompanion.insert(
                    componentId: c.componentId,
                    orderProductId: lineId,
                    quantity: drift.Value(c.quantity),
                    price: drift.Value(c.price),
                    name: drift.Value(c.name),
                    removalCharge: drift.Value(c.removalCharge),
                  ),
                );
          }
        }
        return id;
      });
    } catch (e, st) {
      Logger.instance.error('Kiosk place failed: $e\n$st');
      return _error(500, 'INTERNAL', 'Could not save the order');
    }

    final order = await (_db.select(_db.orders)..where((o) => o.id.equals(orderId))).getSingle();
    if (replayed) return _replay(order, kiosk);

    await OrderLogService(_db).logOrderCreated(orderId, 'Order placed on kiosk ${kiosk.name}');
    unawaited(firePrints(orderId, posUser?.firstName));
    _autoSync(orderId);
    return _ok(await _orderBody(order, kiosk), status: 201);
  }

  Future<Response> _replay(Order order, Kiosk kiosk) async {
    if (order.sourceId != kiosk.id || order.source != 'KIOSK') {
      return _error(409, 'IDEMPOTENCY_CONFLICT', 'clientOrderUid already used');
    }
    return _ok(await _orderBody(order, kiosk), headers: {'Idempotent-Replay': 'true'});
  }

  Future<Response> _readOrder(Request request, Kiosk kiosk, String uid) async {
    final order = await _orderByUid(uid);
    if (order == null || order.sourceId != kiosk.id || order.source != 'KIOSK') {
      return _error(404, 'NOT_FOUND', 'No such order from this kiosk');
    }
    return _ok(await _orderBody(order, kiosk));
  }

  /// What the kiosk prints and shows, read back from what the till saved, so a
  /// replay answers exactly like the first send.
  Future<Map<String, dynamic>> _orderBody(Order order, Kiosk kiosk) async {
    final current = await _ref.read(orderRepositoryProvider).getOrderById(order.id);
    final items = current?.items ?? const [];
    final lineRows = await (_db.select(_db.orderProducts)
          ..where((l) => l.orderId.equals(order.id)))
        .get();
    final live = lineRows.where((l) => l.state != 'CANCELED').toList();
    final String status;
    if (order.status == 'CANCELED' || (lineRows.isNotEmpty && live.isEmpty)) {
      status = 'CANCELED';
    } else if (live.isNotEmpty && live.every((l) => isLinePaid(l.state, l.ticketId))) {
      status = 'PAID';
    } else {
      status = 'UNPAID';
    }
    final total = kioskMoney(items.fold(0.0, (s, i) => s + i.totalPrice));
    final tva = kioskMoney(items.fold(0.0, (s, i) => s + i.totalTva));
    final profile = _ref.read(kioskProfileProvider);
    final number = order.sessionOrderNo;
    return {
      'clientOrderUid': order.clientOrderUid,
      'orderId': order.id,
      if (number != null) 'number': number,
      'code': order.code,
      'status': status,
      'paymentMode': 'AT_COUNTER',
      'type': order.type,
      'createdAt': order.createdAt.toIso8601String(),
      'totals': {'tvaAmount': tva, 'total': total},
      'lines': [
        for (final i in items)
          {
            'productId': i.productId,
            if (i.variantId != null) 'variantId': i.variantId,
            'name': i.displayName,
            'quantity': i.quantity,
            'unitPrice': kioskMoney(i.finalPrice + i.componentTotal),
            'total': kioskMoney(i.totalPrice),
            if (i.note != null && i.note!.trim().isNotEmpty) 'note': i.note,
            'components': [
              for (final c in i.components)
                {
                  'componentId': c.componentId,
                  'name': c.name,
                  'quantity': c.quantity,
                  'unitPrice': kioskMoney(c.price),
                  if (c.removalCharge) 'removalCharge': true,
                },
            ],
          },
      ],
      'ticket': {
        'header': _business().name,
        'orderLabel': number != null ? '#$number' : order.code,
        if (order.reference != null) 'reference': order.reference,
        'footer': profile.ticketFooter,
      },
    };
  }

  Future<String> _uniqueCode() async {
    for (var attempt = 0; attempt < 8; attempt++) {
      final code = generateOrderCode();
      final clash = await (_db.select(_db.orders)..where((o) => o.code.equals(code)))
          .getSingleOrNull();
      if (clash == null) return code;
    }
    return 'K${DateTime.now().millisecondsSinceEpoch}';
  }

  /// Same as a till order: pushed at once when online, otherwise the periodic
  /// sync picks up the row (it is saved with isSynced = false).
  void _autoSync(int orderId) {
    try {
      if (!_ref.read(lastKnownOnlineStatusProvider)) return;
      unawaited(_ref
          .read(syncManagerProvider.notifier)
          .autoSyncOrder(orderId)
          .catchError((Object e) {
        Logger.instance.warning('Kiosk order autoSync failed: $e');
        return false;
      }));
    } catch (e) {
      Logger.instance.warning('Kiosk order autoSync kickoff failed: $e');
    }
  }
}
