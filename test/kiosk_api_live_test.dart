import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, HttpOverrides, Platform;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/server_provider.dart';
import 'package:caisse212/services/kiosk/kiosk_profile.dart';
import 'package:caisse212/services/kiosk/kiosk_registry.dart';
import 'package:caisse212/services/server_service.dart';

/// `/kiosk/v1/*` over real HTTP against a running [ServerService]: pairing,
/// token auth, the catalogue bundle and its ETag, verify, place with its
/// idempotent retry, and the push events (docs/KIOSK_API.md).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const MethodChannel('dev.fluttercommunity.plus/connectivity')
      .setMockMethodCallHandler((call) async {
    if (call.method == 'check') return <String>['none'];
    return null;
  });

  late AppDatabase db;
  late ProviderContainer container;
  late ServerService server;
  const port = 18117;
  const deviceId = 'kiosk-device-0001';
  Uri url(String path) => Uri.parse('http://127.0.0.1:$port/kiosk/v1$path');

  Future<void> seed() async {
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        id: const Value(1), name: 'Burgers', displayOrder: const Value(1)));
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        id: const Value(2), name: 'Hidden', isActive: const Value(false)));
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(10),
        name: 'Cheese Burger',
        price: 50,
        finalPrice: 55,
        discountAmount: const Value(5),
        tvaAmount: const Value(5),
        categoryId: const Value(1)));
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(11),
        name: 'Frites',
        price: 15,
        finalPrice: 15,
        categoryId: const Value(1)));
    // Never offered: inactive category, serial-tracked.
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(12),
        name: 'Secret',
        price: 9,
        finalPrice: 9,
        categoryId: const Value(2)));
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(13),
        name: 'Phone',
        price: 900,
        finalPrice: 900,
        categoryId: const Value(1),
        isSerialTracked: const Value(true)));
    // Sauces: pick 1 or 2, the first is free.
    await db.into(db.componentGroups).insert(ComponentGroupsCompanion.insert(
        id: const Value(7),
        name: 'Sauces',
        selectionType: const Value('MULTIPLE'),
        minSelection: const Value(1),
        maxSelection: const Value(2),
        freeQuantity: const Value(1)));
    await db.into(db.components).insert(ComponentsCompanion.insert(
        id: const Value(70), name: 'Algérienne', price: const Value(5), componentGroupId: const Value(7)));
    await db.into(db.components).insert(ComponentsCompanion.insert(
        id: const Value(71), name: 'Samouraï', price: const Value(6), componentGroupId: const Value(7)));
    await db.into(db.productComponents).insert(
        ProductComponentsCompanion.insert(productId: 10, componentId: 70));
    await db.into(db.productComponents).insert(
        ProductComponentsCompanion.insert(productId: 10, componentId: 71));
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({'business_name': 'Yani Sushi'});
    final prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    await db.into(db.cashSessions).insert(CashSessionsCompanion.insert(
        id: const Value(1), code: '1', cashierId: 1, moneyAtStart: 0.0));
    await seed();
    await container
        .read(kioskProfileProvider.notifier)
        .save(const KioskProfile(enabled: true));
    server = container.read(serverServiceProvider);
    // A server password must NOT lock kiosks out: they have their own token.
    await server.start(port: port, password: 'secret');
  });

  tearDown(() async {
    await server.stop();
    container.dispose();
    await db.close();
  });

  Future<String> pair() async {
    final start = await http.post(url('/pairing/requests'),
        body: jsonEncode({'deviceId': deviceId, 'deviceName': 'Borne entrée', 'platform': 'android'}));
    expect(start.statusCode, 202);
    final requestId = jsonDecode(start.body)['requestId'] as String;
    final registry = container.read(kioskRegistryProvider);
    expect(registry.pendingRequests().single.code, jsonDecode(start.body)['code']);
    await registry.approve(requestId);
    final poll = await http.get(url('/pairing/requests/$requestId'));
    final body = jsonDecode(poll.body) as Map<String, dynamic>;
    expect(body['status'], 'APPROVED');
    return body['kioskToken'] as String;
  }

  Map<String, String> auth(String token) =>
      {'Authorization': 'Bearer $token', 'X-Kiosk-Id': deviceId};

  Map<String, dynamic> burgerLine({List<int> sauces = const [70, 71], int qty = 2}) => {
        'lineUid': 'l-1',
        'productId': 10,
        'quantity': qty,
        'components': [for (final s in sauces) {'componentId': s, 'quantity': 1}],
      };

  test('health answers before pairing and tells the kiosk it is not paired', () async {
    final r = await http.get(url('/health'), headers: {'X-Kiosk-Id': deviceId});
    expect(r.statusCode, 200);
    final body = jsonDecode(r.body);
    expect(body['paired'], isFalse);
    expect(body['open'], isTrue);
    expect(body['catalogueVersion'], isNotEmpty);
  });

  test('pairing hands the token out once, and the token opens the API', () async {
    final unauth = await http.get(url('/catalogue'));
    expect(unauth.statusCode, 401);
    expect(jsonDecode(unauth.body)['error'], 'KIOSK_NOT_PAIRED');

    final token = await pair();
    expect(token, startsWith('kt_'));

    final health = await http.get(url('/health'), headers: {'X-Kiosk-Id': deviceId});
    expect(jsonDecode(health.body)['paired'], isTrue);

    final config = await http.get(url('/config'), headers: auth(token));
    expect(config.statusCode, 200);
    final cfg = jsonDecode(config.body);
    expect(cfg['business']['name'], 'Yani Sushi');
    expect(cfg['payment']['modes'], ['AT_COUNTER']);
    final etag = config.headers['etag']!;
    final again = await http.get(url('/config'), headers: {...auth(token), 'If-None-Match': etag});
    expect(again.statusCode, 304);

    final wrong = await http.get(url('/config'),
        headers: {'Authorization': 'Bearer kt_nope', 'X-Kiosk-Id': deviceId});
    expect(wrong.statusCode, 401);
  });

  test('the catalogue is filtered and merged by the till', () async {
    final token = await pair();
    final r = await http.get(url('/catalogue'), headers: auth(token));
    expect(r.statusCode, 200);
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    expect([for (final c in body['categories']) c['id']], [1]);
    final products = {for (final p in body['products']) p['id']: p};
    expect(products.keys.toSet(), {10, 11}, reason: 'inactive category and serial-tracked are left out');
    final burger = products[10];
    expect(burger['price'], 55.0);
    expect(burger['originalPrice'], 60.0);
    expect(burger['available'], isTrue);
    final group = burger['componentGroups'].single;
    expect(group['name'], 'Sauces');
    expect(group['minSelection'], 1);
    expect(group['maxSelection'], 2);
    expect(group['freeQuantity'], 1);
    expect([for (final c in group['components']) c['id']], [70, 71]);

    final etag = r.headers['etag']!;
    expect((await http.get(url('/catalogue'), headers: {...auth(token), 'If-None-Match': etag})).statusCode, 304);

    // 86: the item stays in the bundle, greyed out, and the ETag moves.
    await (db.update(db.products)..where((p) => p.id.equals(11)))
        .write(const ProductsCompanion(isAvailable: Value(false)));
    final after = await http.get(url('/catalogue'), headers: {...auth(token), 'If-None-Match': etag});
    expect(after.statusCode, 200);
    final frites = (jsonDecode(after.body)['products'] as List).firstWhere((p) => p['id'] == 11);
    expect(frites['available'], isFalse);
    final avail = jsonDecode((await http.get(url('/availability'), headers: auth(token))).body);
    expect(avail['unavailableProductIds'], [11]);
  });

  test('verify prices with the till rules and lists every problem', () async {
    final token = await pair();
    final ok = await http.post(url('/orders/verify'),
        headers: auth(token), body: jsonEncode({'type': 'TAKE_AWAY', 'lines': [burgerLine()]}));
    expect(ok.statusCode, 200);
    final quote = jsonDecode(ok.body);
    expect(quote['valid'], isTrue);
    // (55 + one free sauce + the dearer one charged: 6) x 2. The free unit is
    // the dearest, so Samouraï (6) is free and Algérienne (5) is billed.
    expect(quote['totals']['total'], 120.0);

    await (db.update(db.products)..where((p) => p.id.equals(11)))
        .write(const ProductsCompanion(isAvailable: Value(false)));
    final bad = await http.post(url('/orders/verify'),
        headers: auth(token),
        body: jsonEncode({
          'type': 'DELIVERY',
          'lines': [
            burgerLine(sauces: const []),
            {'lineUid': 'l-2', 'productId': 11, 'quantity': 1},
            {'lineUid': 'l-3', 'productId': 12, 'quantity': 1},
            {'lineUid': 'l-4', 'productId': 10, 'quantity': 99, 'components': []},
          ],
        }));
    final issues = jsonDecode(bad.body)['issues'] as List;
    final codes = {for (final i in issues) '${i['lineUid']}:${i['code']}'};
    expect(codes, containsAll(<String>[
      'null:ORDER_TYPE_NOT_ALLOWED',
      'l-1:OPTIONS_REQUIRED',
      'l-2:PRODUCT_UNAVAILABLE',
      'l-3:UNKNOWN_PRODUCT',
      'l-4:QUANTITY_LIMIT',
    ]));
  });

  test('place creates one KIOSK order, priced by the till, and a retry replays it', () async {
    final token = await pair();
    final order = {
      'clientOrderUid': '0b9e6c1a-4a8e-4b3e-9a51-7f2b7c9e1d10',
      'type': 'TAKE_AWAY',
      'paymentMode': 'AT_COUNTER',
      'expectedTotal': 120.0,
      'customerName': 'Sara',
      // A client-sent price is ignored: the till prices components itself.
      'lines': [
        {...burgerLine(), 'components': [
          {'componentId': 70, 'quantity': 1, 'price': 0},
          {'componentId': 71, 'quantity': 1, 'price': 0},
        ]},
      ],
    };
    final headers = {...auth(token), 'Idempotency-Key': order['clientOrderUid'] as String};
    final first = await http.post(url('/orders'), headers: headers, body: jsonEncode(order));
    expect(first.statusCode, 201, reason: first.body);
    final placed = jsonDecode(first.body);
    expect(placed['number'], 1);
    expect(placed['status'], 'UNPAID');
    expect(placed['totals']['total'], 120.0);
    expect(placed['ticket']['orderLabel'], '#1');

    final retry = await http.post(url('/orders'), headers: headers, body: jsonEncode(order));
    expect(retry.statusCode, 200);
    expect(jsonDecode(retry.body)['orderId'], placed['orderId']);

    final rows = await db.select(db.orders).get();
    expect(rows, hasLength(1));
    final row = rows.single;
    expect(row.source, 'KIOSK');
    expect(row.status, 'COMPLETED');
    expect(row.sessionId, 1);
    expect(row.reference, 'Sara');
    final lines = await db.select(db.orderProducts).get();
    expect(lines.single.unitaryPrice, 55.0);
    final opts = await db.select(db.orderProductComponents).get();
    expect({for (final c in opts) c.componentId: c.price}, {70: 5.0, 71: 0.0});

    final read = await http.get(url('/orders/${order['clientOrderUid']}'), headers: auth(token));
    expect(jsonDecode(read.body)['number'], 1);
  });

  test('a stale total is refused with the new quote', () async {
    final token = await pair();
    final r = await http.post(url('/orders'),
        headers: auth(token),
        body: jsonEncode({
          'clientOrderUid': 'uid-price-changed-1',
          'type': 'TAKE_AWAY',
          'expectedTotal': 100.0,
          'lines': [burgerLine()],
        }));
    expect(r.statusCode, 409);
    final body = jsonDecode(r.body);
    expect(body['error'], 'PRICE_CHANGED');
    expect(body['details']['totals']['total'], 120.0);
    expect(await db.select(db.orders).get(), isEmpty);
  });

  test('closed, disabled and unpaired kiosks are told so', () async {
    final token = await pair();
    await container.read(kioskProfileProvider.notifier).save(const KioskProfile(enabled: false));
    final closed = await http.post(url('/orders/verify'),
        headers: auth(token), body: jsonEncode({'type': 'TAKE_AWAY', 'lines': [burgerLine()]}));
    expect(closed.statusCode, 503);
    expect(jsonDecode(closed.body)['details']['closedReason'], 'KIOSK_ORDERING_OFF');

    final kiosk = (await db.select(db.kiosks).get()).single;
    final registry = container.read(kioskRegistryProvider);
    await registry.setEnabled(kiosk.id, false);
    expect((await http.get(url('/config'), headers: auth(token))).statusCode, 403);
    await registry.unpair(kiosk.id);
    expect((await http.get(url('/config'), headers: auth(token))).statusCode, 401);
  });

  test('an 86 reaches a connected kiosk as an availability event', () async {
    final token = await pair();
    final client = http.Client();
    addTearDown(client.close);
    final response = await client.send(http.Request('GET', url('/events'))..headers.addAll(auth(token)));
    expect(response.statusCode, 200);
    final events = <String>[];
    final gotIt = Completer<void>();
    final sub = response.stream.transform(utf8.decoder).listen((chunk) {
      for (final line in const LineSplitter().convert(chunk)) {
        if (line.startsWith('event: ')) events.add(line.substring(7));
      }
      if (events.contains('availability') && !gotIt.isCompleted) gotIt.complete();
    });
    addTearDown(sub.cancel);
    // Let the hello arrive before the write.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await (db.update(db.products)..where((p) => p.id.equals(11)))
        .write(const ProductsCompanion(isAvailable: Value(false)));
    await gotIt.future.timeout(const Duration(seconds: 5));
    expect(events.first, 'connected');
    expect(events, isNot(contains('catalogue')));
  });

  // The kiosk app (kskecrea) parses these exact bodies in its own tests. Run
  // with KIOSK_FIXTURES_OUT=<kskecrea>/test/fixtures to refresh its copy after
  // a contract change.
  test('contract snapshot: every body the kiosk app parses decodes as JSON', () async {
    final token = await pair();
    final out = <String, Object?>{};
    Future<Map<String, dynamic>> get(String path, String name) async {
      final r = await http.get(url(path), headers: auth(token));
      expect(r.statusCode, 200, reason: path);
      return (out[name] = jsonDecode(r.body)) as Map<String, dynamic>;
    }

    await get('/health', 'health');
    await get('/config', 'config');
    final catalogue = await get('/catalogue', 'catalogue');
    expect(catalogue['products'], isNotEmpty);
    await get('/availability', 'availability');

    final cart = {'type': 'TAKE_AWAY', 'lines': [burgerLine(), {'lineUid': 'l-2', 'productId': 11, 'quantity': 1}]};
    final verify = await http.post(url('/orders/verify'), headers: auth(token), body: jsonEncode(cart));
    final quote = out['quote_valid'] = jsonDecode(verify.body) as Map<String, dynamic>;
    expect(quote['valid'], isTrue);
    final bad = await http.post(url('/orders/verify'),
        headers: auth(token),
        body: jsonEncode({'type': 'TAKE_AWAY', 'lines': [burgerLine(sauces: const []), {'lineUid': 'l-9', 'productId': 999, 'quantity': 1}]}));
    out['quote_invalid'] = jsonDecode(bad.body);

    final place = await http.post(url('/orders'),
        headers: {...auth(token), 'Idempotency-Key': 'snapshot-order-0001'},
        body: jsonEncode({
          ...cart,
          'clientOrderUid': 'snapshot-order-0001',
          'paymentMode': 'AT_COUNTER',
          'expectedTotal': (quote['totals'] as Map)['total'],
          'customerName': 'Sara',
        }));
    expect(place.statusCode, 201, reason: place.body);
    out['placed'] = jsonDecode(place.body);
    final stale = await http.post(url('/orders'),
        headers: {...auth(token), 'Idempotency-Key': 'snapshot-order-0002'},
        body: jsonEncode({...cart, 'clientOrderUid': 'snapshot-order-0002', 'paymentMode': 'AT_COUNTER', 'expectedTotal': 1.0}));
    expect(stale.statusCode, 409);
    out['error_price_changed'] = jsonDecode(stale.body);

    final dir = Platform.environment['KIOSK_FIXTURES_OUT'];
    if (dir != null && dir.isNotEmpty) {
      await Directory(dir).create(recursive: true);
      for (final e in out.entries) {
        await File('$dir/${e.key}.json').writeAsString(const JsonEncoder.withIndent('  ').convert(e.value));
      }
    }
  });
}
