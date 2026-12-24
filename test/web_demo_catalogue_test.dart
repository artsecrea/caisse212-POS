import 'package:bcrypt/bcrypt.dart';
import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/demo/demo_catalogue.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// The web demo's sample restaurant is written straight into the schema, so
/// a schema change that breaks it should fail here, not in a client's browser.
void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await DemoCatalogue(db).seed();
  });

  tearDown(() => db.close());

  test('seeds staff whose PINs open the login', () async {
    final users = await db.select(db.users).get();
    expect(users.map((u) => u.username), ['gerant', 'caissier']);
    final manager = users.firstWhere((u) => u.username == 'gerant');
    final cashier = users.firstWhere((u) => u.username == 'caissier');
    expect(BCrypt.checkpw(DemoCatalogue.managerPin, manager.password), isTrue);
    expect(BCrypt.checkpw(DemoCatalogue.cashierPin, cashier.password), isTrue);
    expect(manager.type, 'ADMIN');
    expect(manager.staffPin, DemoCatalogue.managerPin);
    expect(cashier.permissions, contains('pos:orders:create'));
  });

  test('every product sits in a category and prices carry 10 % TVA', () async {
    final categories = {
      for (final c in await db.select(db.categories).get()) c.id
    };
    final products = await db.select(db.products).get();
    expect(products, isNotEmpty);
    for (final p in products) {
      expect(categories, contains(p.categoryId), reason: p.name);
      expect(p.finalPrice, p.price, reason: p.name);
      expect(p.tvaAmount, closeTo(p.finalPrice / 11, 0.01), reason: p.name);
    }
  });

  test('every option rule points at a group whose choices the product has',
      () async {
    final rules = await db.select(db.productComponentGroups).get();
    expect(rules, isNotEmpty);
    final components = await db.select(db.components).get();
    final links = await db.select(db.productComponents).get();
    for (final rule in rules) {
      final inGroup = components
          .where((c) => c.componentGroupId == rule.groupId)
          .map((c) => c.id)
          .toSet();
      final linked = links
          .where((l) => l.productId == rule.productId)
          .map((l) => l.componentId)
          .toSet();
      expect(inGroup, isNotEmpty);
      expect(linked.containsAll(inGroup), isTrue,
          reason: 'product ${rule.productId} group ${rule.groupId}');
      expect(rule.selectionType, rule.maxSelection == 1 ? 'SINGLE' : 'MULTIPLE');
    }
  });

  test('tables are spread over both areas', () async {
    final tables = await db.select(db.areaTables).get();
    expect(tables.where((t) => t.areaId == 1), hasLength(8));
    expect(tables.where((t) => t.areaId == 2), hasLength(6));
  });

  test('seeding twice is refused rather than duplicating rows', () async {
    await expectLater(DemoCatalogue(db).seed(), throwsA(anything));
    expect(await db.select(db.users).get(), hasLength(2));
  });
}
