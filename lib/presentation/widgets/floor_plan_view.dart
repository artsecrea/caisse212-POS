import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../data/database/app_database.dart' as db;
import '../../domain/models/floor_plan.dart';
import '../../providers/database_providers.dart';
import '../../providers/order_provider.dart';
import '../../utils/app_localizations.dart';
import '../../utils/currency_formatter.dart';

/// The table picker's plan view: the back office's floor plan, drawn
/// read-only, with the till's own table states laid over it.
///
/// Positions come from the plan; who is sitting where comes from the till
/// (`area_tables.orderId`), never from the server's `state`, because the till
/// owns table states. A table the plan names but this till has not synced is
/// drawn greyed and cannot be picked.
class FloorPlanView extends ConsumerStatefulWidget {
  /// The area chosen in the picker, if any: opens on its plan.
  final int? initialAreaId;

  /// Told when the cashier switches area on the plan, so the grid opens on
  /// the same one.
  final ValueChanged<int>? onAreaChanged;

  /// Whether a table passes the picker's search / status / waiter filters.
  /// Tables that do not are dimmed, not hidden: the plan keeps its shape.
  final bool Function(db.AreaTable table) matches;

  /// What tapping a table does — the picker's own selection handler, so the
  /// plan opens, transfers and pays exactly like the grid.
  final void Function(db.AreaTable table) onSelect;

  const FloorPlanView({
    super.key,
    required this.initialAreaId,
    this.onAreaChanged,
    required this.matches,
    required this.onSelect,
  });

  @override
  ConsumerState<FloorPlanView> createState() => _FloorPlanViewState();
}

class _FloorPlanViewState extends ConsumerState<FloorPlanView> {
  int? _areaId;

  @override
  void initState() {
    super.initState();
    _areaId = widget.initialAreaId;
  }

  @override
  void didUpdateWidget(covariant FloorPlanView old) {
    super.didUpdateWidget(old);
    if (widget.initialAreaId != old.initialAreaId &&
        widget.initialAreaId != null) {
      _areaId = widget.initialAreaId;
    }
  }

  void _pick(int areaId) {
    setState(() => _areaId = areaId);
    widget.onAreaChanged?.call(areaId);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final plans = ref.watch(floorPlansProvider).valueOrNull ?? const [];
    final tables = <int, db.AreaTable>{
      for (final t
          in ref.watch(areaTablesProvider).valueOrNull ?? const <db.AreaTable>[])
        t.id: t
    };

    if (plans.isEmpty) {
      return _Empty(text: l10n.translate('floor_plan_none'));
    }

    final current = plans.firstWhere(
      (p) => p.areaId == _areaId,
      orElse: () => plans.first,
    );
    final floors = floorsOf(plans);
    final onFloor = [
      for (final p in plans)
        if (p.floor == current.floor) p
    ];

    String floorLabel(int? floor) => floor == null
        ? l10n.translate('floor_none')
        : l10n.translate('floor_n').replaceAll('{0}', '$floor');

    final scheme = Theme.of(context).colorScheme;

    // One row: the floors (when there are several), then the areas drawn on
    // the chosen floor. Everything under it is the plan.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (floors.length > 1 || onFloor.length > 1)
          _ChipRow(children: [
            if (floors.length > 1) ...[
              for (final f in floors)
                ChoiceChip(
                  avatar: const Icon(Icons.layers_outlined, size: 18),
                  label: Text(floorLabel(f)),
                  selected: f == current.floor,
                  showCheckmark: false,
                  onSelected: (_) =>
                      _pick(plans.firstWhere((p) => p.floor == f).areaId),
                ),
              if (onFloor.length > 1)
                VerticalDivider(
                    width: 16, indent: 8, endIndent: 8,
                    color: scheme.outlineVariant),
            ],
            if (onFloor.length > 1)
              for (final p in onFloor)
                ChoiceChip(
                  label: Text(p.areaName),
                  selected: p.areaId == current.areaId,
                  showCheckmark: false,
                  onSelected: (_) => _pick(p.areaId),
                ),
          ]),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: current.hasDrawing
                    ? _ZoomablePlan(
                        // A new area starts un-zoomed.
                        key: ValueKey(current.areaId),
                        child: _PlanCanvas(
                          plan: current,
                          tables: tables,
                          matches: widget.matches,
                          onSelect: widget.onSelect,
                        ),
                      )
                    : _Empty(text: l10n.translate('floor_plan_area_empty')),
              ),
              if (current.unplacedTableIds.isNotEmpty) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: 170,
                  child: _UnplacedList(
                    ids: current.unplacedTableIds,
                    tables: tables,
                    matches: widget.matches,
                    onSelect: widget.onSelect,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Zoom into a dense plan and move around it.
///
/// Fingers pinch and drag, a mouse wheel zooms; and because many till
/// screens take one touch at a time, + / − / fit buttons are always there.
/// Once zoomed in, dragging the plan with one finger (or the mouse) moves
/// it. A tap on a table still picks the table.
class _ZoomablePlan extends StatefulWidget {
  final Widget child;
  const _ZoomablePlan({super.key, required this.child});

  @override
  State<_ZoomablePlan> createState() => _ZoomablePlanState();
}

class _ZoomablePlanState extends State<_ZoomablePlan>
    with SingleTickerProviderStateMixin {
  static const double _minScale = 1;
  static const double _maxScale = 4;
  static const double _step = 1.5;

  final _controller = TransformationController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _tween;
  Size _viewport = Size.zero;

  double get _scale => _controller.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    // Rebuild for the buttons' enabled state as the scale changes.
    _controller.addListener(() => setState(() {}));
    _animation.addListener(() {
      if (_tween != null) _controller.value = _tween!.value;
    });
  }

  @override
  void dispose() {
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _animateTo(Matrix4 target) {
    _tween = Matrix4Tween(begin: _controller.value, end: target).animate(
        CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic));
    _animation.forward(from: 0);
  }

  /// Zoom by [factor] around the middle of the view, keeping the plan
  /// covering the view (no empty margin dragged into sight).
  void _zoomBy(double factor) {
    final size = _viewport;
    if (size.isEmpty) return;
    final m = _controller.value;
    final s = _scale;
    final next = (s * factor).clamp(_minScale, _maxScale);
    if (next <= _minScale + 0.001) {
      _animateTo(Matrix4.identity());
      return;
    }
    final tx = m.getTranslation().x, ty = m.getTranslation().y;
    final cx = size.width / 2, cy = size.height / 2;
    // The plan point under the centre stays under the centre.
    final px = (cx - tx) / s, py = (cy - ty) / s;
    final nx = (cx - px * next).clamp(size.width * (1 - next), 0.0);
    final ny = (cy - py * next).clamp(size.height * (1 - next), 0.0);
    _animateTo(Matrix4.identity()
      ..translateByDouble(nx, ny, 0, 1)
      ..scaleByDouble(next, next, 1, 1));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final scale = _scale;
    final zoomed = scale > _minScale + 0.01;

    Widget button(IconData icon, String tip, VoidCallback? onTap) =>
        IconButton(
          icon: Icon(icon),
          tooltip: tip,
          onPressed: onTap,
          iconSize: 26,
          // Finger-sized: these are the only zoom a single-touch screen has.
          constraints: const BoxConstraints.tightFor(width: 52, height: 52),
        );

    return LayoutBuilder(builder: (context, constraints) {
      _viewport = constraints.biggest;
      return Stack(
        children: [
          Positioned.fill(
            child: InteractiveViewer(
              transformationController: _controller,
              minScale: _minScale,
              maxScale: _maxScale,
              // Moving only makes sense once zoomed; at 1x the plan already
              // fills the view.
              panEnabled: zoomed,
              onInteractionStart: (_) => _animation.stop(),
              child: widget.child,
            ),
          ),
          PositionedDirectional(
            end: 10,
            bottom: 10,
            child: Material(
              color: scheme.surfaceContainerHigh,
              elevation: 3,
              borderRadius: AppTheme.brMd,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  button(Icons.add, l10n.translate('floor_plan_zoom_in'),
                      scale < _maxScale - 0.01 ? () => _zoomBy(_step) : null),
                  Divider(height: 1, color: scheme.outlineVariant),
                  button(Icons.remove, l10n.translate('floor_plan_zoom_out'),
                      zoomed ? () => _zoomBy(1 / _step) : null),
                  Divider(height: 1, color: scheme.outlineVariant),
                  button(Icons.fit_screen, l10n.translate('floor_plan_fit'),
                      zoomed ? () => _animateTo(Matrix4.identity()) : null),
                ],
              ),
            ),
          ),
          if (zoomed)
            PositionedDirectional(
              start: 10,
              bottom: 10,
              child: IgnorePointer(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: scheme.inverseSurface.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.open_with,
                          size: 16, color: scheme.onInverseSurface),
                      const SizedBox(width: 6),
                      Text(
                        '${(scale * 100).round()}%  ·  ${l10n.translate('floor_plan_drag_hint')}',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onInverseSurface),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }
}

class _ChipRow extends StatelessWidget {
  final List<Widget> children;
  const _ChipRow({required this.children});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final c in children)
                Padding(padding: const EdgeInsets.only(right: 8), child: c),
            ],
          ),
        ),
      );
}

class _Empty extends StatelessWidget {
  final String text;
  const _Empty({required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.map_outlined, size: 56, color: cs.outline),
          const SizedBox(height: 12),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant)),
        ],
      ),
    );
  }
}

/// The rectangle, inside [box], that a plan of [aspect] (width / height)
/// fills when letterboxed: as large as fits, centred.
Rect letterbox(Size box, double aspect) {
  if (box.isEmpty || aspect <= 0) return Offset.zero & box;
  var w = box.width, h = box.width / aspect;
  if (h > box.height) {
    h = box.height;
    w = h * aspect;
  }
  return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
}

class _PlanCanvas extends ConsumerWidget {
  final FloorPlan plan;
  final Map<int, db.AreaTable> tables;
  final bool Function(db.AreaTable) matches;
  final void Function(db.AreaTable) onSelect;

  const _PlanCanvas({
    required this.plan,
    required this.tables,
    required this.matches,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final currentTableId = ref.watch(orderProvider.select((o) => o.tableId));
    final dueByTable =
        ref.watch(unpaidTablesProvider).valueOrNull?.byTableId ?? const {};
    final currency = ref.watch(currencyFormatterProvider);

    // Decor and tables share one z order: higher z is drawn on top.
    final items = <({int z, bool table, Object item})>[
      for (final d in plan.decor) (z: d.layout.z, table: false, item: d),
      for (final t in plan.tables) (z: t.layout.z, table: true, item: t),
    ]..sort((a, b) {
        final byZ = a.z.compareTo(b.z);
        if (byZ != 0) return byZ;
        // Same z: decor under tables, so a table is never hidden by a label.
        return (a.table ? 1 : 0).compareTo(b.table ? 1 : 0);
      });

    return LayoutBuilder(builder: (context, constraints) {
      final rect = letterbox(constraints.biggest, plan.aspectRatio);
      final w = rect.width, h = rect.height;

      Widget place(PlanLayout l, Widget child) => Positioned(
            left: l.x * w,
            top: l.y * h,
            width: l.w * w,
            height: l.h * h,
            child: Transform.rotate(
              angle: l.rotation * math.pi / 180,
              child: child,
            ),
          );

      return Stack(children: [
        Positioned.fromRect(
          rect: rect,
          child: Container(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLowest,
              border: Border.all(color: cs.outlineVariant),
            ),
            child: Stack(clipBehavior: Clip.hardEdge, children: [
              if (plan.background case final bg?)
                Positioned.fill(
                  child: CachedNetworkImage(
                    imageUrl: bg.url,
                    // The rect already has the image's aspect.
                    fit: BoxFit.fill,
                    errorWidget: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
              for (final e in items)
                if (e.table)
                  place(
                    (e.item as PlanTable).layout,
                    _PlanTableShape(
                      plan: e.item as PlanTable,
                      local: tables[(e.item as PlanTable).tableId],
                      current: currentTableId ==
                          (e.item as PlanTable).tableId,
                      due: switch (
                          dueByTable[(e.item as PlanTable).tableId]) {
                        final d? when d.due > 0.005 => currency.format(d.due),
                        _ => null,
                      },
                      matches: matches,
                      onSelect: onSelect,
                    ),
                  )
                else
                  place(
                    (e.item as PlanDecor).layout,
                    IgnorePointer(
                        child: _DecorShape(decor: e.item as PlanDecor)),
                  ),
            ]),
          ),
        ),
      ]);
    });
  }
}

/// Border radius for [shape] on a box of [size].
BorderRadius? _radiusFor(PlanShape shape, Size size) => switch (shape) {
      PlanShape.rect => BorderRadius.zero,
      PlanShape.roundedRect =>
        BorderRadius.circular(math.min(size.width, size.height) * 0.2),
      PlanShape.circle => null,
    };

class _DecorShape extends StatelessWidget {
  final PlanDecor decor;
  const _DecorShape({required this.decor});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final argb = parsePlanColor(decor.color);
    final fill = argb == null ? cs.surfaceContainerHighest : Color(argb);
    final label = decor.label;

    if (decor.isText) {
      return Center(
        child: FittedBox(
          child: Text(label ?? '',
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: argb == null ? cs.onSurfaceVariant : fill)),
        ),
      );
    }
    return LayoutBuilder(builder: (context, c) {
      final shape = decor.layout.shape;
      return Container(
        decoration: BoxDecoration(
          color: fill.withValues(alpha: 0.85),
          shape: shape == PlanShape.circle ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: _radiusFor(shape, c.biggest),
        ),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(2),
        child: label == null
            ? null
            : FittedBox(
                child: Text(label,
                    style: TextStyle(
                        fontSize: 12,
                        color: fill.computeLuminance() > 0.5
                            ? Colors.black87
                            : Colors.white)),
              ),
      );
    });
  }
}

class _PlanTableShape extends StatelessWidget {
  final PlanTable plan;
  final db.AreaTable? local;
  final bool current;

  /// What is still owed on the table, formatted; null when nothing is.
  final String? due;
  final bool Function(db.AreaTable) matches;
  final void Function(db.AreaTable) onSelect;

  const _PlanTableShape({
    required this.plan,
    required this.local,
    required this.current,
    this.due,
    required this.matches,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final table = local;
    final occupied = table?.orderId != null;
    final hue = occupied ? Colors.orange : Colors.green;
    final known = table != null;
    final fill = known
        ? AppTheme.tintFill(context, hue)
        : cs.surfaceContainerHighest;
    final edge = current
        ? cs.primary
        : (known ? AppTheme.tintBorder(context, hue) : cs.outlineVariant);
    final ink = known ? AppTheme.tintOn(context, hue) : cs.outline;
    final shown = known && matches(table);

    return Opacity(
      opacity: shown ? 1 : 0.35,
      child: LayoutBuilder(builder: (context, c) {
        final shape = plan.layout.shape;
        final radius = _radiusFor(shape, c.biggest);
        return Material(
          color: fill,
          shape: shape == PlanShape.circle
              ? CircleBorder(side: BorderSide(color: edge, width: current ? 3 : 1.5))
              : RoundedRectangleBorder(
                  borderRadius: radius ?? BorderRadius.zero,
                  side: BorderSide(color: edge, width: current ? 3 : 1.5),
                ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: known ? () => onSelect(table) : null,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: FittedBox(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      table?.name ?? plan.name,
                      style: TextStyle(
                          fontWeight: FontWeight.w800, color: ink, fontSize: 16),
                    ),
                    if (due != null)
                      Text(
                        due!,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: ink),
                      )
                    else if ((table?.capacity ?? plan.capacity) case final cap?)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.person_outline, size: 11, color: ink),
                        Text('$cap',
                            style: TextStyle(fontSize: 11, color: ink)),
                      ]),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}

class _UnplacedList extends StatelessWidget {
  final List<int> ids;
  final Map<int, db.AreaTable> tables;
  final bool Function(db.AreaTable) matches;
  final void Function(db.AreaTable) onSelect;

  const _UnplacedList({
    required this.ids,
    required this.tables,
    required this.matches,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final known = [
      for (final id in ids)
        if (tables[id] case final t?) t
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.translate('floor_plan_unplaced'),
            style: TextStyle(
                fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(
            children: [
              for (final t in known)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Opacity(
                    opacity: matches(t) ? 1 : 0.35,
                    child: Material(
                      color: AppTheme.tintFill(context,
                          t.orderId != null ? Colors.orange : Colors.green),
                      borderRadius: AppTheme.brSm,
                      child: InkWell(
                        borderRadius: AppTheme.brSm,
                        onTap: () => onSelect(t),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 14),
                          child: Text(t.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
