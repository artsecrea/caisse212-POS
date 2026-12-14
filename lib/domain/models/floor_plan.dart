import 'dart:convert';

/// An area's floor plan as the back office draws it
/// (GET /api/pos/floor-plans, same contract as V2's /api/v3/pos/floor-plans).
///
/// Read-only on the till: editing stays in the back office. Every coordinate
/// is a FRACTION 0..1 of the plan, never pixels, so the plan scales to any
/// screen. The table `state` the server sends is only its copy; the till owns
/// table states and overlays its own.
///
/// Parsing is forgiving on purpose: a plan is decoration around the table
/// list, and one malformed shape must never cost the cashier the picker.
class FloorPlan {
  final int areaId;
  final String areaName;

  /// Null = "no floor set" (grouped last).
  final int? floor;
  final PlanBackground? background;
  final List<PlanDecor> decor;
  final List<PlanTable> tables;

  /// Tables of this area with no position yet — listed beside the plan so
  /// they can still be picked.
  final List<int> unplacedTableIds;

  const FloorPlan({
    required this.areaId,
    required this.areaName,
    this.floor,
    this.background,
    this.decor = const [],
    this.tables = const [],
    this.unplacedTableIds = const [],
  });

  /// Something to draw: an image or at least one placed table or decor item.
  bool get hasDrawing =>
      background != null || tables.isNotEmpty || decor.isNotEmpty;

  /// The plan's aspect ratio: the image's when there is one, else 16:9.
  double get aspectRatio {
    final b = background;
    if (b != null && b.width > 0 && b.height > 0) return b.width / b.height;
    return 16 / 9;
  }

  static FloorPlan? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _int(raw['areaId']);
    if (id == null) return null;
    return FloorPlan(
      areaId: id,
      areaName: (raw['areaName'] ?? '').toString(),
      floor: _int(raw['floor']),
      background: PlanBackground.fromJson(raw['background']),
      decor: [
        for (final d in _list(raw['decor']))
          if (PlanDecor.fromJson(d) case final decor?) decor
      ],
      tables: [
        for (final t in _list(raw['tables']))
          if (PlanTable.fromJson(t) case final table?) table
      ],
      unplacedTableIds: [
        for (final v in _list(raw['unplacedTableIds']))
          if (_int(v) case final id?) id
      ],
    );
  }

  /// The whole reply, in the server's order (floor, then name).
  static List<FloorPlan> listFromJson(Object? raw) => [
        for (final e in _list(raw))
          if (FloorPlan.fromJson(e) case final plan?) plan
      ];

  /// For the local cache: the area entry exactly as the server sent it is
  /// what gets stored, so this is only used by tests and debugging.
  static List<FloorPlan> decodeCache(String json) =>
      listFromJson(jsonDecode(json));
}

/// Floors in display order: numbered floors ascending, "no floor" last.
List<int?> floorsOf(Iterable<FloorPlan> plans) {
  final floors = plans.map((p) => p.floor).toSet().toList()
    ..sort((a, b) {
      if (a == b) return 0;
      if (a == null) return 1;
      if (b == null) return -1;
      return a.compareTo(b);
    });
  return floors;
}

class PlanBackground {
  final String url;
  final double width;
  final double height;

  const PlanBackground(
      {required this.url, required this.width, required this.height});

  static PlanBackground? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final url = (raw['url'] ?? '').toString().trim();
    if (url.isEmpty) return null;
    return PlanBackground(
      url: url,
      width: _double(raw['width']) ?? 0,
      height: _double(raw['height']) ?? 0,
    );
  }
}

enum PlanShape {
  rect,
  circle,
  roundedRect;

  static PlanShape parse(Object? raw) =>
      switch (raw?.toString().toUpperCase()) {
        'CIRCLE' => circle,
        'ROUNDED_RECT' => roundedRect,
        _ => rect,
      };
}

/// Where a shape sits: fractions of the plan, top-left origin.
class PlanLayout {
  final PlanShape shape;
  final double x, y, w, h;

  /// Degrees, clockwise.
  final double rotation;

  /// Higher is drawn on top.
  final int z;

  const PlanLayout({
    this.shape = PlanShape.rect,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.rotation = 0,
    this.z = 0,
  });

  static PlanLayout? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final x = _double(raw['x']), y = _double(raw['y']);
    final w = _double(raw['w']), h = _double(raw['h']);
    if (x == null || y == null || w == null || h == null) return null;
    if (w <= 0 || h <= 0) return null;
    return PlanLayout(
      shape: PlanShape.parse(raw['shape']),
      x: x,
      y: y,
      w: w,
      h: h,
      rotation: _double(raw['rotation']) ?? 0,
      z: _int(raw['z']) ?? 0,
    );
  }
}

/// Walls, the bar, doors, plants, labels: drawn, never selectable.
class PlanDecor {
  /// WALL, BAR, DOOR, PLANT, TEXT, DECOR — or anything free-form.
  final String kind;
  final String? label;

  /// `#RRGGBB` or `#AARRGGBB`, null for the default.
  final String? color;
  final PlanLayout layout;

  const PlanDecor(
      {required this.kind, this.label, this.color, required this.layout});

  bool get isText => kind.toUpperCase() == 'TEXT';

  static PlanDecor? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final layout = PlanLayout.fromJson(raw['layout']);
    if (layout == null) return null;
    final label = raw['label']?.toString().trim();
    final color = raw['color']?.toString().trim();
    return PlanDecor(
      kind: (raw['kind'] ?? 'DECOR').toString(),
      label: (label == null || label.isEmpty) ? null : label,
      color: (color == null || color.isEmpty) ? null : color,
      layout: layout,
    );
  }
}

class PlanTable {
  final int tableId;
  final String name;
  final int? capacity;

  /// The server's copy of the state. The till's own state wins on screen.
  final String? state;
  final PlanLayout layout;

  const PlanTable({
    required this.tableId,
    required this.name,
    this.capacity,
    this.state,
    required this.layout,
  });

  static PlanTable? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _int(raw['tableId']);
    final layout = PlanLayout.fromJson(raw['layout']);
    if (id == null || layout == null) return null;
    return PlanTable(
      tableId: id,
      name: (raw['name'] ?? '').toString(),
      capacity: _int(raw['capacity']),
      state: raw['state']?.toString(),
      layout: layout,
    );
  }
}

/// `#RRGGBB` / `#AARRGGBB` / `RRGGBB` as an ARGB int, or null.
int? parsePlanColor(String? raw) {
  if (raw == null) return null;
  var hex = raw.trim().replaceFirst('#', '');
  if (hex.length == 6) hex = 'FF$hex';
  if (hex.length != 8) return null;
  return int.tryParse(hex, radix: 16);
}

List<Object?> _list(Object? raw) => raw is List ? raw : const [];

int? _int(Object? raw) => raw is num
    ? raw.toInt()
    : (raw is String ? int.tryParse(raw.trim()) : null);

double? _double(Object? raw) {
  final v = raw is num
      ? raw.toDouble()
      : (raw is String ? double.tryParse(raw.trim()) : null);
  return v == null || !v.isFinite ? null : v;
}
