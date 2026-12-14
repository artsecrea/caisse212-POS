import 'package:drift/drift.dart';

/// The last floor plans pulled from GET /pos/floor-plans, one row per area,
/// so the table picker can draw them offline.
///
/// Stored as the area's JSON entry exactly as the server sent it and parsed
/// by `FloorPlan.fromJson` on read: the plan is drawn, never queried, and a
/// field the back office adds later is kept rather than dropped by a column
/// list that does not know it yet.
// Row class renamed: `FloorPlan` is the parsed domain model.
@DataClassName('FloorPlanRow')
class FloorPlans extends Table {
  IntColumn get areaId => integer()();

  /// Position in the server's reply (floor, then name).
  IntColumn get sortIndex => integer().withDefault(const Constant(0))();
  TextColumn get payload => text()();
  DateTimeColumn get updatedAt =>
      dateTime().clientDefault(() => DateTime.now())();

  @override
  Set<Column> get primaryKey => {areaId};
}
