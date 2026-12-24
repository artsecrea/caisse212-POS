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
import 'package:caisse212/services/kiosk/kiosk_media_store.dart';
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
  late Directory mediaDir;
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
    mediaDir = await Directory.systemTemp.createTemp('kiosk_media_test');
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
      kioskMediaStoreProvider.overrideWithValue(KioskMediaStore(() async => mediaDir)),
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
    if (await mediaDir.exists()) await mediaDir.delete(recursive: true);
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

    // The look a shop would set up, so the fixture carries every theme key.
    final store = container.read(kioskMediaStoreProvider);
    final src = await Directory.systemTemp.createTemp('kiosk_src');
    final idle = await store.add(await File('${src.path}/promo.mp4').writeAsBytes(List.filled(64, 1)));
    final dineIn = await store.add(await File('${src.path}/salle.jpg').writeAsBytes(List.filled(32, 2)));
    await src.delete(recursive: true);
    await container.read(kioskProfileProvider.notifier).save(const KioskProfile(enabled: true)
        .withTemplate(KioskTemplate.signature)
        .copyWith(
          // The kiosk's contract test still pins the old default primary.
          primaryColor: '#E63946',
          backgroundColor: () => '#101214',
          logoHeader: 'center',
          logoSize: 'large',
          idleLayout: 'split',
          askCustomerName: true,
          orderTypeImages: {'DINE_IN': dineIn},
          media: [
            KioskMedia(type: 'video', url: idle),
            const KioskMedia(type: 'image', url: 'https://example.com/menu.jpg', durationSeconds: 10),
          ],
        ));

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

  test('the config carries the look: template, colours, logo, idle screen, order-type photos', () async {
    final token = await pair();
    final store = container.read(kioskMediaStoreProvider);
    final src = await Directory.systemTemp.createTemp('kiosk_src');
    final photo = await store.add(await File('${src.path}/Emporter.PNG').writeAsBytes([1, 2, 3]));
    await src.delete(recursive: true);
    expect(photo, matches(RegExp(r'^/kiosk/v1/assets/media/[a-f0-9]{16}\.png$')));

    await container.read(kioskProfileProvider.notifier).save(const KioskProfile(enabled: true)
        .withTemplate(KioskTemplate.bistro)
        .copyWith(
          textColor: () => '#222222',
          logoIdle: 'top',
          logoShowName: false,
          idleVideoSound: true,
          idleShowWelcome: false,
          orderTypeImages: {'TAKE_AWAY': photo},
        ));
    final r = await http.get(url('/config'), headers: auth(token));
    expect(r.statusCode, 200);
    final theme = (jsonDecode(r.body) as Map)['theme'] as Map;
    expect(theme['template'], 'bistro');
    expect(theme['mode'], 'light');
    expect(theme['primaryColor'], '#B5452B');
    expect(theme['accentColor'], '#2F5D50');
    expect(theme['textColor'], '#222222');
    // Unset overrides and the template's corners are left out.
    expect(theme.containsKey('backgroundColor'), isFalse);
    expect(theme.containsKey('surfaceColor'), isFalse);
    expect(theme.containsKey('corners'), isFalse);
    expect(theme['logo'], {'idle': 'top', 'header': 'start', 'size': 'medium', 'showName': false});
    expect(theme['idle'], {'layout': 'fullscreen', 'videoSound': true, 'showWelcome': false});
    expect(theme['orderTypes'], {'TAKE_AWAY': {'imagePath': photo}});
    // The old keys are still there.
    expect(theme['productCardStyle'], 'large');
    expect(theme['categoryLayout'], 'side');
  });

  test('uploaded media is served without auth, cacheable, with byte ranges', () async {
    final store = container.read(kioskMediaStoreProvider);
    final src = await Directory.systemTemp.createTemp('kiosk_src');
    final bytes = List<int>.generate(1000, (i) => i % 256);
    final path = await store.add(await File('${src.path}/loop.mp4').writeAsBytes(bytes));
    // The same content twice is one file.
    expect(await store.add(await File('${src.path}/copy.MP4').writeAsBytes(bytes)), path);
    await src.delete(recursive: true);
    final media = Uri.parse('http://127.0.0.1:$port$path');

    final whole = await http.get(media);
    expect(whole.statusCode, 200);
    expect(whole.bodyBytes, bytes);
    expect(whole.headers['content-type'], 'video/mp4');
    expect(whole.headers['content-length'], '1000');
    expect(whole.headers['cache-control'], 'public, max-age=31536000, immutable');
    expect(whole.headers['accept-ranges'], 'bytes');

    final part = await http.get(media, headers: {'Range': 'bytes=100-199'});
    expect(part.statusCode, 206);
    expect(part.headers['content-range'], 'bytes 100-199/1000');
    expect(part.bodyBytes, bytes.sublist(100, 200));

    final tail = await http.get(media, headers: {'Range': 'bytes=-10'});
    expect(tail.statusCode, 206);
    expect(tail.bodyBytes, bytes.sublist(990));

    final open = await http.get(media, headers: {'Range': 'bytes=900-'});
    expect(open.statusCode, 206);
    expect(open.headers['content-range'], 'bytes 900-999/1000');

    expect((await http.get(media, headers: {'Range': 'bytes=5000-'})).statusCode, 416);
    expect((await http.get(media, headers: {'Range': 'nonsense'})).statusCode, 200);

    for (final bad in ['nothere0000000000.mp4', '0123456789abcdef.exe', '..%2Fsqd.db', '0123456789abcdef.png']) {
      final r = await http.get(url('/assets/media/$bad'));
      expect(r.statusCode, 404, reason: bad);
      expect(jsonDecode(r.body)['error'], 'NOT_FOUND');
    }
  });

  test('saving prunes uploads the profile no longer points at', () async {
    final store = container.read(kioskMediaStoreProvider);
    final src = await Directory.systemTemp.createTemp('kiosk_src');
    final kept = await store.add(await File('${src.path}/a.jpg').writeAsBytes([1]));
    final dropped = await store.add(await File('${src.path}/b.jpg').writeAsBytes([2]));
    await src.delete(recursive: true);
    final profile = KioskProfile(media: [KioskMedia(type: 'image', url: kept)]);
    expect(profile.mediaFileNames, {KioskMediaStore.nameOf(kept)});
    expect(await store.prune(profile.mediaFileNames), 1);
    expect(await store.file(KioskMediaStore.nameOf(kept)!), isNotNull);
    expect(await store.file(KioskMediaStore.nameOf(dropped)!), isNull);
  });

  test('profile JSON round-trips, and a profile saved before the look settings still loads', () {
    final full = const KioskProfile()
        .withTemplate(KioskTemplate.express)
        .copyWith(
          surfaceColor: () => '#F3F3F3',
          corners: () => 'round',
          logoIdle: 'hidden',
          logoHeader: 'center',
          logoSize: 'small',
          logoShowName: false,
          idleLayout: 'split',
          idleVideoSound: true,
          idleShowWelcome: false,
          orderTypeImages: {'DINE_IN': '/kiosk/v1/assets/media/0123456789abcdef.jpg'},
        );
    expect(KioskProfile.fromJson(jsonDecode(jsonEncode(full.toJson())) as Map<String, dynamic>).toJson(),
        full.toJson());

    final old = KioskProfile.fromJson({
      'enabled': true,
      'primaryColor': '#123456',
      'themeMode': 'dark',
      'media': [{'type': 'image', 'url': 'https://x/y.jpg'}],
    });
    expect(old.template, 'essential');
    expect(old.primaryColor, '#123456');
    expect(old.themeMode, 'dark');
    expect(old.accentColor, isNull);
    expect(old.corners, isNull);
    expect(old.logoIdle, 'center');
    expect(old.logoHeader, 'start');
    expect(old.logoSize, 'medium');
    expect(old.logoShowName, isTrue);
    expect(old.idleLayout, 'fullscreen');
    expect(old.idleVideoSound, isFalse);
    expect(old.idleShowWelcome, isTrue);
    expect(old.orderTypeImages, isEmpty);

    // Garbage is dropped, not trusted.
    final junk = KioskProfile.fromJson({
      'template': 'neon',
      'accentColor': 'red',
      'corners': 'wavy',
      'logoIdle': 'left',
      'idleLayout': 'grid',
      'orderTypeImages': {'DELIVERY': '/x.jpg', 'DINE_IN': 5},
    });
    expect(junk.template, 'essential');
    expect(junk.accentColor, isNull);
    expect(junk.corners, isNull);
    expect(junk.logoIdle, 'center');
    expect(junk.idleLayout, 'fullscreen');
    expect(junk.orderTypeImages, isEmpty);
  });
}
