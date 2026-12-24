import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/services/api_service.dart';
import 'package:caisse212/services/data_sync_service.dart';

/// Component photos used to be dropped by the catalogue sync, so the kiosk
/// and the waiter app could never show them.
void main() {
  late AppDatabase db;
  late _MenuApi api;
  late DataSyncService sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    api = _MenuApi(prefs);
    sync = DataSyncService(db, api, prefs);
  });
  tearDown(() => db.close());

  Future<Map<int, String?>> images() async =>
      {for (final c in await db.select(db.components).get()) c.id: c.imageUrl};

  test('the menu sync keeps each component image', () async {
    await sync.syncMenu();
    expect(await images(), {70: 'https://cdn.example/algerienne.jpg', 71: null});
  });

  test('a later sync updates and clears the image like the server says', () async {
    await sync.syncMenu();
    api.components = [
      {'id': 70, 'name': 'Algérienne', 'price': 5, 'componentGroupId': 7},
      {'id': 71, 'name': 'Samouraï', 'price': 6, 'componentGroupId': 7, 'imageUrl': 'https://cdn.example/s.jpg'},
    ];
    await sync.syncMenu();
    expect(await images(), {70: null, 71: 'https://cdn.example/s.jpg'});
  });
}

class _MenuApi extends ApiService {
  _MenuApi(super.prefs);

  List<Map<String, dynamic>> components = [
    {
      'id': 70,
      'name': 'Algérienne',
      'price': 5,
      'componentGroupId': 7,
      'imageUrl': 'https://cdn.example/algerienne.jpg',
    },
    {'id': 71, 'name': 'Samouraï', 'price': 6, 'componentGroupId': 7},
  ];

  @override
  Future<bool> refreshSubscription({bool onlyIfDue = false}) async => false;

  @override
  Future<List<Map<String, dynamic>>> fetchCategories() async => [
        {'id': 1, 'name': 'Burgers'},
      ];

  @override
  Future<List<Map<String, dynamic>>> fetchProducts() async => [
        {'id': 10, 'name': 'Classic Burger', 'price': 55, 'finalPrice': 55, 'categoryId': 1},
      ];

  @override
  Future<List<Map<String, dynamic>>> fetchVariants() async => [];

  @override
  Future<List<Map<String, dynamic>>> fetchSerials({int? productId}) async => [];

  @override
  Future<List<Map<String, dynamic>>> fetchComponentGroups() async => [
        {'id': 7, 'name': 'Sauces'},
      ];

  @override
  Future<List<Map<String, dynamic>>> fetchComponents() async => components;

  @override
  Future<List<Map<String, dynamic>>> fetchProductComponents() async => [];

  @override
  Future<List<Map<String, dynamic>>> fetchStations() async => [];
}
