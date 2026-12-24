import 'package:bcrypt/bcrypt.dart';
import 'package:drift/drift.dart';

import '../data/database/app_database.dart';

/// The web demo's restaurant: a French-language Moroccan café-restaurant,
/// prices in DH, TVA 10 % included. Written straight into the local database,
/// the same rows a catalogue sync would leave behind.
///
/// Staff (shown on the demo login screen):
/// - Gérant: password / PIN 1234, every permission
/// - Caissier: password / PIN 0000, a typical cashier's permissions
class DemoCatalogue {
  DemoCatalogue(this.db);

  final AppDatabase db;

  static const tvaRate = 0.10;

  static const managerPin = '1234';
  static const cashierPin = '0000';

  /// Cashier permissions as the back office seeds them for the CASHIER role.
  static const _cashierPermissions = 'pos:agenda:view,pos:commercial:set,'
      'pos:commercial:view,pos:customer:create,pos:customer:set,'
      'pos:customer:view,pos:devices:use,pos:notes:create,pos:notes:view,'
      'pos:orders:create,pos:orders:item:add,pos:orders:item:modify,'
      'pos:orders:item:remove,pos:orders:view,pos:printing,pos:products:view,'
      'pos:tables:set,pos:tables:view,pos:tickets:create,pos:tickets:view,'
      'pos:sessions:view,pos:cart:remove,pos:cart:clear';

  Future<void> seed() async {
    await db.transaction(() async {
      await _users();
      await _stations();
      await _areasAndTables();
      await _waiters();
      await _categories();
      await _options();
      await _products();
      await _customers();
    });
  }

  // bcrypt at the lowest cost: the browser has no isolate to hide a slow
  // hash behind, and these are public demo passwords anyway.
  String _hash(String pw) => BCrypt.hashpw(pw, BCrypt.gensalt(logRounds: 4));

  Future<void> _users() async {
    await db.into(db.users).insert(UsersCompanion.insert(
          id: const Value(1),
          username: 'gerant',
          password: _hash(managerPin),
          firstName: 'Gérant',
          lastName: 'Démo',
          displayName: const Value('Gérant'),
          type: 'ADMIN',
          permissions: const Value('pos:*'),
          staffPin: const Value(managerPin),
        ));
    await db.into(db.users).insert(UsersCompanion.insert(
          id: const Value(2),
          username: 'caissier',
          password: _hash(cashierPin),
          firstName: 'Caissier',
          lastName: 'Démo',
          displayName: const Value('Caissier'),
          type: 'CASHIER',
          permissions: const Value(_cashierPermissions),
          staffPin: const Value(cashierPin),
        ));
  }

  Future<void> _stations() async {
    const stations = {1: 'Bar', 2: 'Cuisine'};
    for (final e in stations.entries) {
      await db.into(db.stations).insert(StationsCompanion.insert(
            id: Value(e.key),
            name: e.value,
          ));
    }
  }

  Future<void> _areasAndTables() async {
    await db.into(db.areas).insert(
        AreasCompanion.insert(id: const Value(1), name: 'Salle'));
    await db.into(db.areas).insert(
        AreasCompanion.insert(id: const Value(2), name: 'Terrasse'));
    var id = 1;
    for (var n = 1; n <= 8; n++) {
      await db.into(db.areaTables).insert(AreaTablesCompanion.insert(
            id: Value(id++),
            name: 'T$n',
            capacity: Value(n.isEven ? 4 : 2),
            areaId: const Value(1),
          ));
    }
    for (var n = 1; n <= 6; n++) {
      await db.into(db.areaTables).insert(AreaTablesCompanion.insert(
            id: Value(id++),
            name: 'Terrasse $n',
            capacity: const Value(4),
            areaId: const Value(2),
          ));
    }
  }

  Future<void> _waiters() async {
    const waiters = [(1, 'Youssef', 'B.'), (2, 'Salma', 'K.')];
    for (final (id, first, last) in waiters) {
      await db.into(db.waiters).insert(WaitersCompanion.insert(
            id: Value(id),
            firstName: first,
            lastName: Value(last),
            pin: Value('${id}111'),
          ));
    }
  }

  static const _categoryList = [
    (1, 'Cafés', '#6D4C41'),
    (2, 'Thés & infusions', '#2E7D32'),
    (3, 'Jus frais', '#F9A825'),
    (4, 'Boissons', '#1565C0'),
    (5, 'Petit-déjeuner', '#EF6C00'),
    (6, 'Sandwichs & tacos', '#C62828'),
    (7, 'Pizzas', '#AD1457'),
    (8, 'Plats', '#5D4037'),
    (9, 'Desserts', '#7B1FA2'),
  ];

  Future<void> _categories() async {
    for (final (id, name, color) in _categoryList) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
            id: Value(id),
            name: name,
            color: Value(color),
            displayOrder: Value(id),
          ));
    }
  }

  // Option groups → (id, name, min, max, components [(id, name, price)]).
  static const _groupSugar = 1;
  static const _groupSauce = 2;
  static const _groupExtras = 3;
  static const _groupSize = 4;
  static const _groupCooking = 5;

  static const _groups = [
    (_groupSugar, 'Sucre', 1, 1, [
      (1, 'Sans sucre', 0.0),
      (2, 'Peu sucré', 0.0),
      (3, 'Sucré', 0.0),
    ]),
    (_groupSauce, 'Sauce', 1, 2, [
      (10, 'Algérienne', 0.0),
      (11, 'Biggy', 0.0),
      (12, 'Samouraï', 0.0),
      (13, 'Harissa', 0.0),
      (14, 'Mayonnaise', 0.0),
    ]),
    (_groupExtras, 'Suppléments', 0, null, [
      (20, 'Fromage', 5.0),
      (21, 'Frites', 8.0),
      (22, 'Œuf', 4.0),
      (23, 'Viande hachée', 10.0),
    ]),
    (_groupSize, 'Taille', 1, 1, [
      (30, 'Normal', 0.0),
      (31, 'XL', 10.0),
    ]),
    (_groupCooking, 'Cuisson', 1, 1, [
      (40, 'Saignant', 0.0),
      (41, 'À point', 0.0),
      (42, 'Bien cuit', 0.0),
    ]),
  ];

  Future<void> _options() async {
    var order = 0;
    for (final (id, name, min, max, components) in _groups) {
      await db.into(db.componentGroups).insert(ComponentGroupsCompanion.insert(
            id: Value(id),
            name: name,
            displayOrder: Value(id),
            minSelection: Value(min),
            maxSelection: Value(max),
          ));
      for (final (cid, cname, price) in components) {
        await db.into(db.components).insert(ComponentsCompanion.insert(
              id: Value(cid),
              name: cname,
              price: Value(price),
              componentGroupId: Value(id),
              displayOrder: Value(order++),
            ));
      }
    }
  }

  // (id, category, name, price TTC, station, option groups)
  static const _menu = [
    (101, 1, 'Espresso', 12.0, 1, [_groupSugar]),
    (102, 1, 'Café noir', 10.0, 1, [_groupSugar]),
    (103, 1, 'Café crème', 15.0, 1, [_groupSugar]),
    (104, 1, 'Cappuccino', 18.0, 1, [_groupSugar]),
    (105, 1, 'Café latte', 20.0, 1, [_groupSugar]),
    (106, 1, 'Nous-nous', 14.0, 1, [_groupSugar]),
    (201, 2, 'Thé à la menthe', 12.0, 1, [_groupSugar]),
    (202, 2, 'Théière (2 pers.)', 22.0, 1, [_groupSugar]),
    (203, 2, 'Verveine', 12.0, 1, [_groupSugar]),
    (204, 2, 'Infusion citron gingembre', 15.0, 1, [_groupSugar]),
    (301, 3, "Jus d'orange", 18.0, 1, [_groupSize]),
    (302, 3, 'Jus avocat', 25.0, 1, [_groupSize]),
    (303, 3, 'Panaché', 25.0, 1, [_groupSize]),
    (304, 3, 'Citronnade menthe', 16.0, 1, [_groupSize]),
    (305, 3, 'Smoothie fraise banane', 28.0, 1, [_groupSize]),
    (401, 4, 'Eau minérale 50 cl', 8.0, 1, <int>[]),
    (402, 4, 'Eau gazeuse', 12.0, 1, <int>[]),
    (403, 4, 'Coca-Cola', 12.0, 1, <int>[]),
    (404, 4, 'Schweppes citron', 12.0, 1, <int>[]),
    (405, 4, 'Red Bull', 25.0, 1, <int>[]),
    (501, 5, 'Petit-déj marocain', 35.0, 2, <int>[]),
    (502, 5, 'Petit-déj continental', 40.0, 2, <int>[]),
    (503, 5, 'Msemen au miel', 15.0, 2, <int>[]),
    (504, 5, 'Baghrir (3 pièces)', 15.0, 2, <int>[]),
    (505, 5, 'Omelette fromage', 25.0, 2, [_groupExtras]),
    (601, 6, 'Tacos poulet', 40.0, 2, [_groupSize, _groupSauce, _groupExtras]),
    (602, 6, 'Tacos mixte', 48.0, 2, [_groupSize, _groupSauce, _groupExtras]),
    (603, 6, 'Panini thon', 30.0, 2, [_groupSauce, _groupExtras]),
    (604, 6, 'Sandwich kefta', 35.0, 2, [_groupSauce, _groupExtras]),
    (605, 6, 'Burger classique', 45.0, 2,
        [_groupCooking, _groupSauce, _groupExtras]),
    (701, 7, 'Margherita', 45.0, 2, [_groupExtras]),
    (702, 7, 'Quatre fromages', 60.0, 2, [_groupExtras]),
    (703, 7, 'Thon olives', 55.0, 2, [_groupExtras]),
    (704, 7, 'Fruits de mer', 70.0, 2, [_groupExtras]),
    (801, 8, 'Tajine poulet citron', 70.0, 2, <int>[]),
    (802, 8, 'Couscous royal', 85.0, 2, <int>[]),
    (803, 8, 'Brochettes mixtes', 75.0, 2, [_groupCooking]),
    (804, 8, 'Pastilla poulet', 60.0, 2, <int>[]),
    (805, 8, 'Salade marocaine', 25.0, 2, <int>[]),
    (901, 9, 'Crêpe Nutella', 25.0, 2, <int>[]),
    (902, 9, 'Salade de fruits', 22.0, 2, <int>[]),
    (903, 9, 'Glace 2 boules', 20.0, 1, <int>[]),
    (904, 9, 'Cheesecake', 30.0, 2, <int>[]),
    (905, 9, 'Cornes de gazelle', 18.0, 2, <int>[]),
  ];

  Future<void> _products() async {
    final colors = {for (final (id, _, color) in _categoryList) id: color};
    for (final (id, category, name, price, station, groups) in _menu) {
      final tva = double.parse((price * tvaRate / (1 + tvaRate)).toStringAsFixed(2));
      await db.into(db.products).insert(ProductsCompanion.insert(
            id: Value(id),
            name: name,
            price: price,
            finalPrice: price,
            tvaAmount: Value(tva),
            categoryId: Value(category),
            stationId: Value(station),
            color: Value(colors[category]),
            barcode: Value('6110000${id.toString().padLeft(5, '0')}'),
          ));
      var order = 0;
      for (final groupId in groups) {
        final group = _groups.firstWhere((g) => g.$1 == groupId);
        final (_, _, min, max, components) = group;
        await db
            .into(db.productComponentGroups)
            .insert(ProductComponentGroupsCompanion.insert(
              productId: id,
              groupId: groupId,
              selectionType: Value(max == 1 ? 'SINGLE' : 'MULTIPLE'),
              minSelection: Value(min),
              maxSelection: Value(max),
              isRequired: Value(min > 0),
              displayOrder: Value(order++),
            ));
        for (final (cid, _, _) in components) {
          await db
              .into(db.productComponents)
              .insert(ProductComponentsCompanion.insert(
                productId: id,
                componentId: cid,
                maxQuantity: const Value(1),
              ));
        }
      }
    }
  }

  Future<void> _customers() async {
    const customers = [
      (1, 'Karim', 'Alaoui', '0661234567'),
      (2, 'Nadia', 'Bennani', '0662345678'),
      (3, 'Omar', 'Tazi', '0663456789'),
    ];
    for (final (id, first, last, phone) in customers) {
      await db.into(db.customers).insert(CustomersCompanion.insert(
            id: Value(id),
            firstName: Value(first),
            lastName: Value(last),
            phone: Value(phone),
            isSynced: const Value(true),
          ));
    }
  }
}
