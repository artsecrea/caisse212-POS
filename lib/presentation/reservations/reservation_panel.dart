import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../data/database/app_database.dart';
import '../../domain/models/reservation_models.dart';
import '../../providers/database_providers.dart';
import '../../providers/reservation_providers.dart';
import '../../providers/resource_providers.dart';
import '../../services/reservation_service.dart';
import '../../utils/app_localizations.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/customer_display.dart';
import 'reservation_actions.dart';
import 'side_panel.dart';
import 'time_grid_picker.dart';

/// Category names for grouping the services list.
final serviceCategoryNamesProvider = FutureProvider<Map<int, String>>((
  ref,
) async {
  final db = ref.watch(databaseProvider);
  final cats = await db.select(db.categories).get();
  return {for (final c in cats) c.id: c.name};
});

/// One line of the reservation being built: a timed service on a person or
/// room, or a retail product that only rides along to the till.
class BasketLine {
  int? itemId;
  final int productId;
  final int? variantId;
  final String name;
  double quantity;

  /// Agreed price when it is not the catalogue's (a cart override, a booking
  /// made at an older price); null = the catalogue's.
  double? unitPrice;
  final double catalogPrice;

  /// Null for a retail product.
  final int? durationMinutes;
  DateTime? start;
  DateTime? end;

  /// What staff picked, at most one per resource type (a person, a room…).
  /// A type with no pick is left to the server, which takes the first free
  /// one. Only picks the service actually needs are sent.
  final List<int> resourceIds;

  /// Staff set this line's time by hand; it no longer follows the one before.
  bool pinned;

  BasketLine({
    this.itemId,
    required this.productId,
    this.variantId,
    required this.name,
    this.quantity = 1,
    this.unitPrice,
    required this.catalogPrice,
    this.durationMinutes,
    this.start,
    this.end,
    List<int>? resourceIds,
    this.pinned = false,
  }) : resourceIds = [...?resourceIds];

  bool get timed => (durationMinutes ?? 0) > 0;
  double get price => (unitPrice ?? catalogPrice) * quantity;
  Duration get length => end != null && start != null
      ? end!.difference(start!)
      : Duration(minutes: durationMinutes ?? 0);

  factory BasketLine.service(Product p, {List<int>? resourceIds}) => BasketLine(
    productId: p.id,
    name: p.name,
    catalogPrice: p.finalPrice,
    durationMinutes: p.planDurationMinutes,
    resourceIds: resourceIds,
  );

  factory BasketLine.retail(Product p) =>
      BasketLine(productId: p.id, name: p.name, catalogPrice: p.finalPrice);
}

/// What the panel is about to book, for the agenda to outline: one piece per
/// service, in each column it holds. Empty [resourceIds] = left to the server.
typedef PreviewSegment = ({
  List<int> resourceIds,
  DateTime start,
  DateTime end,
});

/// One kind of resource a service needs, and who or what may fill it.
typedef ResourceNeed = ({String type, List<AgendaResource> options});

/// A customer handed in by the caller (the cart's, a reservation's).
class PanelCustomer {
  final int? localId;
  final String? name;
  final String? phone;
  const PanelCustomer({this.localId, this.name, this.phone});
}

enum _Mode { appointment, block }

/// Opens the reservation panel beside the agenda. Returns the saved
/// reservation, `true` for a saved block, or null when dismissed.
Future<Object?> showReservationPanel(
  BuildContext context, {
  Reservation? existing,
  required DateTime start,
  DateTime? end,
  int? resourceId,
  List<BasketLine> lines = const [],
  PanelCustomer? customer,
  int stepMinutes = 15,
  void Function(List<PreviewSegment> segments)? onRangeChanged,
}) {
  return showSidePanel<Object>(
    context,
    ReservationPanel(
      existing: existing,
      start: start,
      end: end,
      resourceId: resourceId,
      initialLines: lines,
      customer: customer,
      stepMinutes: stepMinutes,
      onRangeChanged: onRangeChanged,
    ),
    // Wide enough for the booking and the services grid side by side,
    // while a strip of the day stays visible behind it; a mid-size till
    // gives up more of the day so the two still fit.
    width: () {
      final w = MediaQuery.sizeOf(context).width;
      return (w * (w >= 1300 ? 0.62 : 0.8)).clamp(520.0, 980.0).toDouble();
    }(),
  );
}

/// Create or edit a reservation the way salon agendas do it: beside the day,
/// with the time and the person already set by where staff tapped. Built for
/// a touch screen: the customer is typed straight in (known ones are offered
/// as you type), services are tiles to tap, the time is a grid of buttons.
///
///   * every service has its own time and person (a colour by Leila while
///     Sarah does the cut); untouched services follow one another, and
///     dragging them into another order chains them again;
///   * retail products can be added, but at least one service is required;
///   * an overlap with another booking is shown before saving, and such a
///     booking goes in unconfirmed, to be sorted out on the agenda;
///   * "next free times" searches the week for the whole basket.
class ReservationPanel extends ConsumerStatefulWidget {
  final Reservation? existing;
  final DateTime start;
  final DateTime? end;
  final int? resourceId;
  final List<BasketLine> initialLines;
  final PanelCustomer? customer;
  final int stepMinutes;
  final void Function(List<PreviewSegment> segments)? onRangeChanged;

  const ReservationPanel({
    super.key,
    this.existing,
    required this.start,
    this.end,
    this.resourceId,
    this.initialLines = const [],
    this.customer,
    this.stepMinutes = 15,
    this.onRangeChanged,
  });

  @override
  ConsumerState<ReservationPanel> createState() => _ReservationPanelState();
}

class _ReservationPanelState extends ConsumerState<ReservationPanel> {
  _Mode _mode = _Mode.appointment;
  late DateTime _start = widget.start;
  late DateTime _blockEnd =
      widget.end ?? widget.start.add(Duration(minutes: widget.stepMinutes * 2));
  late int? _resourceId = widget.resourceId;
  late final List<BasketLine> _lines = [...widget.initialLines];

  // Customer: typed straight in; known customers are offered as you type.
  final _name = TextEditingController();
  final _phone = TextEditingController();
  List<Customer> _matches = const [];
  int? _localCustomerId;
  String _lastQuery = '';
  Timer? _searchDebounce;

  // Catalogue
  bool _showRetail = false;
  final _catalogQuery = TextEditingController();

  /// Category filter of the services grid; null = all.
  int? _category;

  // Server checks
  Timer? _checkDebounce;
  bool _checking = false;
  AvailabilitySlot? _slot;
  List<AvailabilitySlot> _nearby = const [];
  bool _searchingNext = false;
  List<AvailabilitySlot>? _next;

  // Block
  String _blockKind = 'BREAK';
  final _blockTitle = TextEditingController();

  final _note = TextEditingController();
  bool _confirmed = false;
  bool _saving = false;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _start = e.startAt;
      _note.text = e.note ?? '';
      _confirmed = e.status != ReservationStatus.booked;
      _name.text = e.customer?.name ?? '';
      _phone.text = e.customer?.phone ?? '';
      for (final it in e.items) {
        _lines.add(
          BasketLine(
            itemId: it.id,
            productId: it.productId,
            variantId: it.variantId,
            name: it.name,
            quantity: it.quantity,
            unitPrice: it.unitPrice,
            catalogPrice: it.unitPrice,
            durationMinutes: it.timed ? it.durationMinutes : null,
            start: it.timed ? it.startAt : null,
            end: it.timed ? it.endAt : null,
            resourceIds: it.resourceIds,
            pinned: true,
          ),
        );
      }
    } else if (widget.customer != null) {
      final c = widget.customer!;
      _localCustomerId = c.localId;
      _name.text = c.name ?? '';
      _phone.text = c.phone ?? '';
    }
    // The column tapped is a first pick for each service; kept only where
    // the service needs that kind of resource.
    for (final l in _lines) {
      if (l.timed && l.resourceIds.isEmpty && !_isEdit && _resourceId != null) {
        l.resourceIds.add(_resourceId!);
      }
    }
    _relayout();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scheduleCheck());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _checkDebounce?.cancel();
    for (final c in [_name, _phone, _catalogQuery, _blockTitle, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  // ── Timing ──────────────────────────────────────────────────────────────

  List<BasketLine> get _timed => _lines.where((l) => l.timed).toList();
  List<BasketLine> get _retail => _lines.where((l) => !l.timed).toList();

  /// Unpinned services follow one another from [_start]; pinned ones stay.
  void _relayout() {
    var t = _start;
    for (final l in _timed) {
      if (!l.pinned || l.start == null) {
        final len = l.length;
        l.start = t;
        l.end = t.add(len);
      }
      t = l.end!;
    }
  }

  DateTime get _rangeStart => _timed.isEmpty
      ? _start
      : _timed.map((l) => l.start!).reduce((a, b) => a.isBefore(b) ? a : b);
  DateTime get _rangeEnd => _timed.isEmpty
      ? (widget.end ?? _start.add(Duration(minutes: widget.stepMinutes * 2)))
      : _timed.map((l) => l.end!).reduce((a, b) => a.isAfter(b) ? a : b);

  /// Shifts everything (pinned services too) so the booking starts at [t].
  void _moveAllTo(DateTime t, {List<SlotItem>? fromSlot}) {
    final delta = t.difference(_rangeStart);
    setState(() {
      _blockEnd = _blockEnd.add(t.difference(_start));
      _start = t;
      for (final l in _timed) {
        l.start = l.start!.add(delta);
        l.end = l.end!.add(delta);
      }
      if (fromSlot != null) {
        final timed = _timed;
        for (var i = 0; i < timed.length && i < fromSlot.length; i++) {
          timed[i]
            ..start = fromSlot[i].startAt
            ..end = fromSlot[i].endAt;
          // The slot was found for these resources: take them.
          if (fromSlot[i].resourceIds.isNotEmpty) {
            timed[i].resourceIds
              ..clear()
              ..addAll(fromSlot[i].resourceIds);
          }
        }
      }
      _next = null;
    });
    _changed(recheck: fromSlot == null);
  }

  /// Services dragged into a new order: they chain again from the same start.
  void _reorder(int oldIndex, int newIndex) {
    final timed = _timed;
    if (newIndex > oldIndex) newIndex--;
    if (newIndex == oldIndex) return;
    final start = _rangeStart;
    timed.insert(newIndex, timed.removeAt(oldIndex));
    setState(() {
      _lines
        ..removeWhere((l) => l.timed)
        ..insertAll(0, timed);
      _start = start;
      for (final l in timed) {
        l.pinned = false;
      }
      _relayout();
    });
    _changed();
  }

  void _removeLine(BasketLine l) {
    setState(() {
      _lines.remove(l);
      _relayout();
    });
    if (l.timed) _changed();
  }

  void _changed({bool recheck = true}) {
    setState(() {
      if (recheck) {
        _slot = null;
        _nearby = const [];
      }
    });
    if (recheck) _scheduleCheck();
  }

  /// The basket is a plain chain on one person: the server can say whether
  /// it fits exactly here. Hand-placed services are checked on save.
  bool get _simpleChain {
    final t = _timed;
    if (t.isEmpty || t.any((l) => l.pinned)) return false;
    final first = (_sent(t.first)..sort()).join(',');
    return t.every((l) => (_sent(l)..sort()).join(',') == first);
  }

  void _scheduleCheck() {
    _checkDebounce?.cancel();
    if (!_simpleChain || !ref.read(canReserveProvider)) return;
    _checkDebounce = Timer(const Duration(milliseconds: 300), _check);
  }

  Future<void> _check() async {
    final t = _timed;
    final pins = _sent(t.first);
    final start = _rangeStart;
    setState(() => _checking = true);
    try {
      final slots = await ref
          .read(reservationServiceProvider)
          .availability(
            productIds: [for (final l in t) l.productId],
            date: dayStartOf(start),
            resourceIds: pins.isEmpty ? null : pins,
            step: widget.stepMinutes,
            excludeReservationId: widget.existing?.id,
          );
      if (!mounted || start != _rangeStart) return;
      final exact = slots.where((s) => s.startAt == start).firstOrNull;
      final now = DateTime.now();
      setState(() {
        _slot = exact;
        _nearby = exact != null
            ? const []
            : (slots.where((s) => s.startAt.isAfter(now)).toList()..sort(
                    (a, b) => a.startAt
                        .difference(start)
                        .inMinutes
                        .abs()
                        .compareTo(b.startAt.difference(start).inMinutes.abs()),
                  ))
                  .take(6)
                  .toList();
      });
    } catch (_) {
      // Not knowing is not a refusal: the save still decides.
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _findNext() async {
    final t = _timed;
    if (t.isEmpty) return;
    final pins = _simpleChain ? _sent(t.first) : const <int>[];
    setState(() => _searchingNext = true);
    try {
      final slots = await ref
          .read(reservationServiceProvider)
          .availability(
            productIds: [for (final l in t) l.productId],
            date: dayStartOf(_rangeStart),
            days: 7,
            resourceIds: pins.isEmpty ? null : pins,
            step: widget.stepMinutes,
            excludeReservationId: widget.existing?.id,
          );
      final now = DateTime.now();
      if (mounted) {
        setState(
          () => _next = slots.where((s) => s.startAt.isAfter(now)).toList(),
        );
      }
    } catch (e) {
      if (mounted) reservationToast('$e', isError: true);
    } finally {
      if (mounted) setState(() => _searchingNext = false);
    }
  }

  /// Hours the time picker offers: the day's opening hours, or 7–22.
  (int, int) _pickerHours(AgendaDay? day) {
    final open = day?.openHours ?? const [];
    if (open.isEmpty) return (7, 22);
    var first = 23, last = 1;
    for (final r in open) {
      first = math.min(first, r.start.hour);
      last = math.max(last, r.end.minute > 0 ? r.end.hour + 1 : r.end.hour);
    }
    return (first, last);
  }

  Future<DateTime?> _pickTime(DateTime initial, AgendaDay? day) {
    final (first, last) = _pickerHours(day);
    return showTimeGridPicker(
      context,
      initial: initial,
      stepMinutes: widget.stepMinutes,
      firstHour: first,
      lastHour: last,
    );
  }

  // ── Customer ────────────────────────────────────────────────────────────

  /// Typing in the name or the phone: a picked customer no longer matches,
  /// and customers matching what was typed are offered under the fields.
  void _customerTyped(String q) {
    _localCustomerId = null;
    setState(() {});
    _searchDebounce?.cancel();
    _lastQuery = q;
    _searchDebounce = Timer(const Duration(milliseconds: 200), () async {
      final text = q.trim().toLowerCase();
      if (text.length < 2) {
        if (mounted) setState(() => _matches = const []);
        return;
      }
      final db = ref.read(databaseProvider);
      final like = '%$text%';
      final rows =
          await (db.select(db.customers)
                ..where(
                  (c) =>
                      c.firstName.lower().like(like) |
                      c.lastName.lower().like(like) |
                      c.phone.like(like) |
                      c.phoneNormalized.like(like),
                )
                ..limit(5))
              .get();
      if (mounted && _lastQuery == q) setState(() => _matches = rows);
    });
  }

  void _pickCustomer(Customer c) {
    FocusScope.of(context).unfocus();
    setState(() {
      _localCustomerId = c.id;
      _matches = const [];
      _name.text = '${c.firstName} ${c.lastName}'.trim();
      _phone.text = c.phone ?? '';
    });
  }

  void _clearCustomer() => setState(() {
    _localCustomerId = null;
    _matches = const [];
    _name.clear();
    _phone.clear();
  });

  bool get _hasCustomer =>
      _name.text.trim().isNotEmpty || _phone.text.trim().isNotEmpty;

  // ── Overlaps (from the cached day) ──────────────────────────────────────

  /// Other bookings sharing a person or room with this basket, beyond what
  /// that resource can hold at once.
  List<_Overlap> _overlaps(AgendaDay day, Map<int, AgendaResource> resources) {
    final out = <_Overlap>[];
    for (final l in _timed) {
      for (final rid in _sent(l)) {
        final hits = [
          for (final r in day.reservations)
            if (r.holdsSlot && r.id != widget.existing?.id)
              for (final it in r.items)
                if (it.timed &&
                    it.resourceIds.contains(rid) &&
                    it.startAt.isBefore(l.end!) &&
                    it.endAt.isAfter(l.start!))
                  (resourceId: rid, other: r, item: it),
        ];
        final capacity = resources[rid]?.capacity ?? 1;
        if (hits.length >= capacity) out.addAll(hits);
      }
    }
    return out;
  }

  // ── Save ────────────────────────────────────────────────────────────────

  Future<void> _save(bool overlapping) async {
    setState(() => _saving = true);
    final service = ref.read(reservationServiceProvider);
    Object? result;
    if (_mode == _Mode.block) {
      final ok = await runReservationWrite(ref, context, () async {
        await service.addBlock(
          resourceId: _resourceId!,
          kind: _blockKind,
          title: _blockTitle.text,
          startAt: _start,
          endAt: _blockEnd,
        );
        return true;
      }, successKey: 'res_saved');
      if (ok == true && mounted) {
        final visible = ref.read(agendaVisibleDateProvider);
        if (visible != null) await pullAgendaWeekFromWidget(ref, visible);
      }
      result = ok;
    } else {
      // Unconfirmed bookings may stack; confirmed ones may not.
      final tentative = _isEdit
          ? widget.existing!.status == ReservationStatus.booked
          : !_confirmed || overlapping;
      final draft = await _draft(allowOverlap: tentative && overlapping);
      final forced = await _draft(overbook: true);
      final stacked = await _draft(allowOverlap: true, tentative: true);
      if (!mounted) return;
      Future<Reservation> send(ReservationDraft d) =>
          _isEdit ? service.update(widget.existing!.id, d) : service.create(d);
      result = await runReservationWrite(
        ref,
        context,
        () => send(draft),
        successKey: 'res_saved',
        overbook: () => send(forced),
        allowOverlap: tentative || !_isEdit ? () => send(stacked) : null,
      );
      if (result == null && mounted) _changed();
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (result != null) Navigator.of(context).pop(result);
  }

  Future<ReservationDraft> _draft({
    bool overbook = false,
    bool allowOverlap = false,
    bool tentative = false,
  }) async {
    // A customer row the server knows can go by id when there is no phone;
    // otherwise name + phone, which the server matches or creates.
    int? customerId;
    if (_phone.text.trim().isEmpty && _localCustomerId != null) {
      final db = ref.read(databaseProvider);
      final row = await (db.select(
        db.customers,
      )..where((c) => c.id.equals(_localCustomerId!))).getSingleOrNull();
      if (row != null && row.isSynced) customerId = row.id;
    }
    return ReservationDraft(
      startAt: _rangeStart,
      customerId: customerId,
      customerName: _name.text,
      customerPhone: _phone.text,
      note: _note.text,
      status: _isEdit
          ? null
          : (_confirmed && !allowOverlap && !tentative
                ? ReservationStatus.confirmed
                : ReservationStatus.booked),
      overbook: overbook,
      allowOverlap: allowOverlap,
      items: [
        for (final l in [..._timed, ..._retail])
          ReservationDraftItem(
            id: l.itemId,
            productId: l.productId,
            variantId: l.variantId,
            quantity: l.quantity,
            unitPrice: l.unitPrice,
            timed: l.timed,
            startAt: l.start,
            endAt: l.end,
            // Only picks the service needs; any type left out the server
            // fills with the first free one.
            resourceIds: _sent(l),
          ),
      ],
    );
  }

  // ── Build ───────────────────────────────────────────────────────────────

  String? _lastReported;

  void _reportRange() {
    final List<PreviewSegment> segments = _mode == _Mode.block || _timed.isEmpty
        ? [
            (
              resourceIds: [?_resourceId],
              start: _start,
              end: _mode == _Mode.block ? _blockEnd : _rangeEnd,
            ),
          ]
        : [
            for (final l in _timed)
              (resourceIds: _sent(l), start: l.start!, end: l.end!),
          ];
    final key = segments.join('|');
    if (key == _lastReported) return;
    _lastReported = key;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.onRangeChanged?.call(segments),
    );
  }

  Map<int, AgendaResource> _shownResources = const {};

  /// What [l] needs, by the server's rule: its pool grouped by type, one
  /// resource of each type (a massage = a therapist + a room). No pool = one
  /// person, from any active staff; a business with no staff = nothing.
  List<ResourceNeed> _needs(BasketLine l) {
    final pool = ref.read(servicePoolsProvider).valueOrNull?[l.productId];
    final all = _shownResources.values.where((r) => r.isActive);
    if (pool == null || pool.isEmpty) {
      final staff = all.where((r) => r.isStaff).toList();
      return staff.isEmpty ? const [] : [(type: 'STAFF', options: staff)];
    }
    final byType = <String, List<AgendaResource>>{};
    for (final r in all) {
      if (pool.contains(r.id)) byType.putIfAbsent(r.type, () => []).add(r);
    }
    final types = byType.keys.toList()
      ..sort((a, b) => resourceTypeRank(a).compareTo(resourceTypeRank(b)));
    return [for (final t in types) (type: t, options: byType[t]!)];
  }

  /// The pick for [type] on [l], if it is one the service may take.
  int? _pickFor(BasketLine l, ResourceNeed need) => l.resourceIds
      .where((id) => need.options.any((r) => r.id == id))
      .firstOrNull;

  /// Picks [id] for [type] on [l] (null = leave it to the server).
  void _setPick(BasketLine l, String type, int? id) {
    setState(() {
      l.resourceIds.removeWhere(
        (x) => (_shownResources[x]?.type ?? type) == type,
      );
      if (id != null) l.resourceIds.add(id);
    });
    _changed();
  }

  /// What goes to the server for [l]: one valid pick per needed type.
  List<int> _sent(BasketLine l) => [
    for (final need in _needs(l)) ?_pickFor(l, need),
  ];

  Map<int, AgendaResource> _resources(AgendaDay? day) {
    final list = (day?.resources.isNotEmpty ?? false)
        ? day!.resources
        : [
            for (final r
                in ref.watch(resourcesProvider).valueOrNull ??
                    const <Resource>[])
              AgendaResource(
                id: r.id,
                name: r.name,
                type: r.type,
                color: r.color,
                sortOrder: r.sortOrder,
                capacity: r.capacity,
              ),
          ];
    return {for (final r in list) r.id: r};
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final online = ref.watch(canReserveProvider);
    final day = ref
        .watch(agendaDayProvider(dayStartOf(_rangeStart)))
        .valueOrNull;
    final resources = _resources(day);
    _shownResources = resources;
    ref.watch(servicePoolsProvider);
    final overlaps = day == null
        ? const <_Overlap>[]
        : _overlaps(day, resources);
    final overlapping = overlaps.isNotEmpty;
    _reportRange();

    final locale = Localizations.localeOf(context).toLanguageTag();
    final dayLabel = DateFormat('EEEE d MMMM', locale).format(_rangeStart);
    final canSave =
        online &&
        !_saving &&
        (_mode == _Mode.block
            ? _resourceId != null && _blockEnd.isAfter(_start)
            : (_timed.isNotEmpty && _hasCustomer));

    final title = _isEdit
        ? 'edit_reservation'
        : (_mode == _Mode.block ? 'res_add_block' : 'new_reservation');

    // Everything about this booking, top to bottom in the order staff fill
    // it in: who, when, what. Stacked in one column, [catalog] comes right
    // under the services it adds to.
    List<Widget> basket({Widget? catalog}) => [
      _label(theme, l10n.translate('customer')),
      _customerSection(theme, l10n),
      const SizedBox(height: 20),
      _label(theme, l10n.translate('res_when')),
      _whenCard(theme, day),
      const SizedBox(height: 20),
      _label(theme, l10n.translate('res_services')),
      if (_timed.isEmpty)
        _emptyBasket(theme, l10n)
      else
        _servicesList(theme, l10n, resources, day),
      if (catalog != null) ...[const SizedBox(height: 12), catalog],
      if (_retail.isNotEmpty) ...[
        const SizedBox(height: 12),
        _label(theme, l10n.translate('res_products')),
        for (final l in _retail) _retailRow(theme, l),
      ],
      const SizedBox(height: 8),
      if (overlapping)
        _overlapBox(theme, l10n, overlaps, resources)
      else
        _availabilityLine(theme, l10n),
      _nextFree(theme, l10n),
      const SizedBox(height: 16),
      TextField(
        controller: _note,
        maxLines: 2,
        decoration: InputDecoration(
          labelText: l10n.translate('res_note'),
          prefixIcon: const Icon(Icons.sticky_note_2_outlined),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      if (!_isEdit)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _confirmed && !overlapping,
          title: Text(l10n.translate('res_confirmed_now')),
          subtitle: overlapping
              ? Text(l10n.translate('res_overlap_unconfirmed'))
              : null,
          onChanged: overlapping ? null : (v) => setState(() => _confirmed = v),
        ),
    ];

    return Column(
      children: [
        SidePanelHeader(
          title: l10n.translate(title),
          subtitle: dayLabel.isEmpty
              ? dayLabel
              : dayLabel[0].toUpperCase() + dayLabel.substring(1),
        ),
        if (!_isEdit && _lines.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<_Mode>(
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(Size(0, 46)),
                ),
                segments: [
                  ButtonSegment(
                    value: _Mode.appointment,
                    icon: const Icon(Icons.event_available_rounded, size: 18),
                    label: Text(l10n.translate('res_appointment')),
                  ),
                  ButtonSegment(
                    value: _Mode.block,
                    icon: const Icon(Icons.block_rounded, size: 18),
                    label: Text(l10n.translate('res_add_block')),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (s) => setState(() => _mode = s.first),
              ),
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: _mode == _Mode.block
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                  children: _blockFields(theme, l10n, resources, day),
                )
              : LayoutBuilder(
                  builder: (context, box) {
                    // Wide: what is booked on one side, what can be added
                    // on the other, both always in reach.
                    if (box.maxWidth >= 760) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: math.min(460, box.maxWidth * 0.5),
                            child: ListView(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                16,
                                20,
                                20,
                              ),
                              children: basket(),
                            ),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(
                            child: Container(
                              color: cs.surfaceContainerLowest,
                              child: _catalog(theme, l10n, scrolls: true),
                            ),
                          ),
                        ],
                      );
                    }
                    return ListView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                      children: basket(
                        catalog: _catalog(theme, l10n, scrolls: false),
                      ),
                    );
                  },
                ),
        ),
        if (!online)
          Container(
            width: double.infinity,
            color: cs.errorContainer,
            padding: const EdgeInsets.all(10),
            child: Text(
              l10n.translate('reconnect_to_book'),
              style: TextStyle(color: cs.onErrorContainer),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(top: BorderSide(color: cs.outlineVariant)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Row(
            children: [
              if (_mode == _Mode.appointment) ...[
                Expanded(child: _totals(theme, l10n)),
                const SizedBox(width: 16),
              ],
              Expanded(
                flex: _mode == _Mode.appointment ? 2 : 1,
                child: SizedBox(
                  height: 56,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      textStyle: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      backgroundColor: overlapping ? cs.tertiary : null,
                      foregroundColor: overlapping ? cs.onTertiary : null,
                    ),
                    onPressed: canSave ? () => _save(overlapping) : null,
                    child: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            _mode == _Mode.block
                                ? l10n.translate('res_add_block')
                                : '${l10n.translate(_isEdit ? 'save' : (overlapping ? 'res_create_pending' : 'res_create'))}'
                                      ' · ${hmRange(_rangeStart, _rangeEnd)}',
                            overflow: TextOverflow.ellipsis,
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

  Widget _label(ThemeData theme, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text.toUpperCase(),
      style: theme.textTheme.labelMedium?.copyWith(
        letterSpacing: 0.8,
        fontWeight: FontWeight.w700,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
  );

  InputDecoration _fieldDecoration(String label, IconData icon) =>
      InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        filled: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      );

  /// Name and phone, typed straight in. Known customers matching what is
  /// typed appear underneath; one tap fills both fields.
  Widget _customerSection(ThemeData theme, AppLocalizations l10n) {
    final cs = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                onChanged: _customerTyped,
                decoration: _fieldDecoration(
                  l10n.translate('res_customer_name'),
                  Icons.person_outline_rounded,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                onChanged: _customerTyped,
                decoration: _fieldDecoration(
                  l10n.translate('phone'),
                  Icons.phone_outlined,
                ),
              ),
            ),
          ],
        ),
        if (_localCustomerId != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(Icons.verified_rounded, size: 16, color: cs.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.translate('res_customer_known'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _clearCustomer,
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: Text(l10n.translate('clear')),
                ),
              ],
            ),
          )
        else if (_matches.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 6),
            decoration: BoxDecoration(
              border: Border.all(color: cs.outlineVariant),
              borderRadius: BorderRadius.circular(12),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final c in _matches)
                  InkWell(
                    onTap: () => _pickCustomer(c),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 56),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 17,
                            backgroundColor: cs.secondaryContainer,
                            child: Text(
                              c.displayInitial,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: cs.onSecondaryContainer,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              c.displayLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (c.phone != null && c.displayLabel != c.phone)
                            Text(
                              c.phone!,
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          const SizedBox(width: 8),
                          Icon(
                            Icons.north_west_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// The booking's time, big: tap it for the time grid, or nudge it a step
  /// either way.
  Widget _whenCard(ThemeData theme, AgendaDay? day) {
    final cs = theme.colorScheme;
    final step = Duration(minutes: widget.stepMinutes);
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          _nudge(
            cs,
            Icons.remove_rounded,
            () => _moveAllTo(_rangeStart.subtract(step)),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () async {
                final t = await _pickTime(_rangeStart, day);
                if (t != null) _moveAllTo(t);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 20,
                      color: cs.onPrimaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        hmRange(_rangeStart, _rangeEnd),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _nudge(
            cs,
            Icons.add_rounded,
            () => _moveAllTo(_rangeStart.add(step)),
          ),
        ],
      ),
    );
  }

  Widget _nudge(ColorScheme cs, IconData icon, VoidCallback onTap) => SizedBox(
    width: 52,
    height: 52,
    child: IconButton.filled(
      style: IconButton.styleFrom(
        backgroundColor: cs.surface,
        foregroundColor: cs.onSurface,
      ),
      onPressed: onTap,
      icon: Icon(icon),
    ),
  );

  Widget _emptyBasket(ThemeData theme, AppLocalizations l10n) {
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      decoration: BoxDecoration(
        border: Border.all(color: cs.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.touch_app_outlined, color: cs.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              l10n.translate('res_tap_to_add'),
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  /// The booked services: drag the handle to change their order, swipe one
  /// away to remove it.
  Widget _servicesList(
    ThemeData theme,
    AppLocalizations l10n,
    Map<int, AgendaResource> resources,
    AgendaDay? day,
  ) {
    final timed = _timed;
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: timed.length,
      onReorder: _reorder,
      proxyDecorator: (child, _, __) => Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(14),
        child: child,
      ),
      itemBuilder: (context, i) => Dismissible(
        key: ObjectKey(timed[i]),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => _removeLine(timed[i]),
        background: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsetsDirectional.only(end: 20),
          alignment: AlignmentDirectional.centerEnd,
          decoration: BoxDecoration(
            color: theme.colorScheme.error,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Icons.delete_outline_rounded,
            color: theme.colorScheme.onError,
          ),
        ),
        child: _serviceRow(theme, l10n, timed[i], i, resources, day),
      ),
    );
  }

  Widget _serviceRow(
    ThemeData theme,
    AppLocalizations l10n,
    BasketLine l,
    int index,
    Map<int, AgendaResource> resources,
    AgendaDay? day,
  ) {
    final cs = theme.colorScheme;
    final money = ref.watch(currencyFormatterProvider);
    final needs = _needs(l);
    // Coloured by its first pick (the person when there is one).
    final res = _sent(l).map((id) => resources[id]).nonNulls.firstOrNull;
    final color = res == null
        ? cs.outline
        : resourceColor(res.color, res.id, cs);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 8),
      decoration: BoxDecoration(
        color: res == null ? cs.surfaceContainerHigh : resourceTint(res, cs),
        borderRadius: BorderRadius.circular(14),
        border: BorderDirectional(start: BorderSide(color: color, width: 4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${l.length.inMinutes} min · ${money.format(l.price)}',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // This service's own time; set by hand it stops following.
              Material(
                color: cs.surface,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () async {
                    final t = await _pickTime(l.start!, day);
                    if (t == null) return;
                    final len = l.length;
                    setState(() {
                      l
                        ..start = t
                        ..end = t.add(len)
                        ..pinned = true;
                      _relayout();
                    });
                    _changed();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    child: Text(
                      hmRange(l.start!, l.end!),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: l10n.translate('delete'),
                onPressed: () => _removeLine(l),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
          // One row per kind of resource the service needs: who does it,
          // in which room, on which chair. "Any" leaves it to the server.
          // Wrapped, not a sideways strip: a mouse cannot drag a strip, so
          // whoever sat past its edge could never be picked.
          if (needs.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12, top: 2),
              child: Text(
                l10n.translate('res_no_resource_needed'),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ),
          for (final need in needs)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 84,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 9),
                      child: Text(
                        resourceTypeLabel(need.type, l10n),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _staffChip(
                          cs,
                          label: l10n.translate(
                            need.type == 'STAFF' ? 'res_staff_any' : 'any',
                          ),
                          avatar: const Icon(Icons.shuffle_rounded, size: 16),
                          selected: _pickFor(l, need) == null,
                          onTap: () => _setPick(l, need.type, null),
                        ),
                        for (final r in need.options)
                          _staffChip(
                            cs,
                            label: r.name,
                            avatar: ResourceAvatar(resource: r, radius: 11),
                            selected: _pickFor(l, need) == r.id,
                            onTap: () => _setPick(l, need.type, r.id),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _staffChip(
    ColorScheme cs, {
    required String label,
    required Widget avatar,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: EdgeInsets.zero,
      child: ChoiceChip(
        showCheckmark: false,
        selected: selected,
        avatar: avatar,
        label: Text(label),
        labelStyle: TextStyle(
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? cs.onPrimary : cs.onSurface,
        ),
        selectedColor: cs.primary,
        backgroundColor: cs.surface,
        side: BorderSide(color: selected ? cs.primary : cs.outlineVariant),
        onSelected: (_) => onTap(),
      ),
    );
  }

  Widget _retailRow(ThemeData theme, BasketLine l) {
    final money = ref.watch(currencyFormatterProvider);
    final cs = theme.colorScheme;
    return Dismissible(
      key: ObjectKey(l),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => _removeLine(l),
      background: Container(
        margin: const EdgeInsets.only(bottom: 8),
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsetsDirectional.only(end: 20),
        decoration: BoxDecoration(
          color: cs.error,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(Icons.delete_outline_rounded, color: cs.onError),
      ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 6),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              Icons.shopping_bag_outlined,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l.name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            IconButton.filledTonal(
              onPressed: l.quantity > 1
                  ? () => setState(() => l.quantity -= 1)
                  : null,
              icon: const Icon(Icons.remove_rounded, size: 18),
            ),
            SizedBox(
              width: 28,
              child: Text(
                l.quantity.toStringAsFixed(0),
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            IconButton.filledTonal(
              onPressed: () => setState(() => l.quantity += 1),
              icon: const Icon(Icons.add_rounded, size: 18),
            ),
            SizedBox(
              width: 80,
              child: Text(money.format(l.price), textAlign: TextAlign.end),
            ),
            IconButton(
              onPressed: () => _removeLine(l),
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Widget _totals(ThemeData theme, AppLocalizations l10n) {
    // Say why Book is greyed out rather than leave staff guessing.
    if (_timed.isEmpty) {
      return Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.translate('res_tap_to_add'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      );
    }
    final money = ref.watch(currencyFormatterProvider);
    final minutes = _rangeEnd.difference(_rangeStart).inMinutes;
    final total = _lines.fold<double>(0, (s, l) => s + l.price);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          money.format(total),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        Text(
          '$minutes min',
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
        if (!_hasCustomer)
          Text(
            l10n.translate('res_need_customer'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: theme.colorScheme.error),
          ),
      ],
    );
  }

  Widget _overlapBox(
    ThemeData theme,
    AppLocalizations l10n,
    List<_Overlap> overlaps,
    Map<int, AgendaResource> resources,
  ) {
    final cs = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.tertiaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.layers_rounded,
                size: 18,
                color: cs.onTertiaryContainer,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.translate('res_overlap_title'),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: cs.onTertiaryContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final o in overlaps.take(4))
            Text(
              '${hmRange(o.item.startAt, o.item.endAt)} · '
              '${o.other.customerLabel.isEmpty ? o.other.code : o.other.customerLabel}'
              ' · ${resources[o.resourceId]?.name ?? ''}'
              ' (${reservationStatusLabel(o.other.status, l10n)})',
              style: TextStyle(fontSize: 12, color: cs.onTertiaryContainer),
            ),
          const SizedBox(height: 4),
          Text(
            l10n.translate('res_overlap_hint'),
            style: TextStyle(fontSize: 12, color: cs.onTertiaryContainer),
          ),
        ],
      ),
    );
  }

  Widget _timeChip(DateTime t, List<SlotItem> items) => ActionChip(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
    label: Text(
      hm(t),
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
    ),
    onPressed: () => _moveAllTo(t, fromSlot: items),
  );

  Widget _availabilityLine(ThemeData theme, AppLocalizations l10n) {
    final cs = theme.colorScheme;
    if (!_simpleChain || !ref.watch(canReserveProvider)) {
      return const SizedBox.shrink();
    }
    if (_checking) return const LinearProgressIndicator(minHeight: 2);
    if (_slot != null) {
      return Row(
        children: [
          Icon(Icons.check_circle_rounded, size: 18, color: cs.primary),
          const SizedBox(width: 6),
          Text(
            l10n.translate('res_slot_free'),
            style: TextStyle(color: cs.primary, fontWeight: FontWeight.w600),
          ),
        ],
      );
    }
    if (_nearby.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n
              .translate('res_slot_not_free')
              .replaceAll('{time}', hm(_rangeStart)),
          style: TextStyle(color: cs.error),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final s in _nearby) _timeChip(s.startAt, s.items)],
        ),
      ],
    );
  }

  Widget _nextFree(ThemeData theme, AppLocalizations l10n) {
    if (_timed.isEmpty || !ref.watch(canReserveProvider)) {
      return const SizedBox.shrink();
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    final byDay = <DateTime, List<AvailabilitySlot>>{};
    for (final s in _next ?? const <AvailabilitySlot>[]) {
      byDay.putIfAbsent(dayStartOf(s.startAt), () => []).add(s);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: _searchingNext ? null : _findNext,
          icon: _searchingNext
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.event_repeat_rounded, size: 18),
          label: Text(l10n.translate('res_next_free')),
        ),
        if (_next != null && _next!.isEmpty)
          Text(
            l10n.translate('res_no_slots'),
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
        for (final e in byDay.entries.take(5))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 74,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      DateFormat('EEE d', locale).format(e.key),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in e.value.take(8))
                        _timeChip(s.startAt, s.items),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // ── Catalogue ───────────────────────────────────────────────────────────

  void _addService(Product s) {
    // A new service goes to the person (and room) of the one before it.
    final picks = _timed.lastOrNull?.resourceIds ?? [?_resourceId];
    setState(() {
      _lines.add(BasketLine.service(s, resourceIds: picks));
      _relayout();
    });
    _changed();
  }

  void _addRetail(Product p) {
    final same = _retail.where((l) => l.productId == p.id).firstOrNull;
    setState(() {
      if (same != null) {
        same.quantity += 1;
      } else {
        _lines.add(BasketLine.retail(p));
      }
    });
  }

  /// Services (or retail products) as tiles to tap: filter by category,
  /// search when the list is long. [scrolls] = the grid fills and scrolls
  /// its own pane; otherwise it sits in the panel's list.
  Widget _catalog(
    ThemeData theme,
    AppLocalizations l10n, {
    required bool scrolls,
  }) {
    final cs = theme.colorScheme;
    final q = _catalogQuery.text.trim().toLowerCase();
    final List<Product> items;
    var categoryBar = const <MapEntry<int, String>>[];
    var noServices = false;
    if (_showRetail) {
      items =
          ref.watch(retailProductSearchProvider(q)).valueOrNull ??
          const <Product>[];
    } else {
      final services =
          ref.watch(bookableServicesProvider).valueOrNull ?? const <Product>[];
      noServices = services.isEmpty;
      final names =
          ref.watch(serviceCategoryNamesProvider).valueOrNull ?? const {};
      final used = <int, String>{
        for (final s in services)
          if (s.categoryId != null && names[s.categoryId] != null)
            s.categoryId!: names[s.categoryId]!,
      };
      if (used.length > 1) {
        categoryBar = used.entries.toList()
          ..sort((a, b) => a.value.compareTo(b.value));
      }
      items = [
        for (final s in services)
          if ((q.isEmpty || s.name.toLowerCase().contains(q)) &&
              (_category == null || s.categoryId == _category))
            s,
      ];
    }

    final kind = SegmentedButton<bool>(
      showSelectedIcon: false,
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(0, 46)),
      ),
      segments: [
        ButtonSegment(
          value: false,
          icon: const Icon(Icons.content_cut_rounded, size: 16),
          label: Text(l10n.translate('res_services')),
        ),
        ButtonSegment(
          value: true,
          icon: const Icon(Icons.shopping_bag_outlined, size: 16),
          label: Text(l10n.translate('res_products')),
        ),
      ],
      selected: {_showRetail},
      onSelectionChanged: (s) => setState(() => _showRetail = s.first),
    );
    final search = TextField(
      controller: _catalogQuery,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        isDense: true,
        hintText: l10n.translate('search'),
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: q.isEmpty
            ? null
            : IconButton(
                onPressed: () => setState(() => _catalogQuery.clear()),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
        filled: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Side by side when there is room; a narrow pane stacks them so
        // neither label wraps.
        LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 480
              ? Row(
                  children: [
                    Expanded(child: kind),
                    const SizedBox(width: 10),
                    Expanded(child: search),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [kind, const SizedBox(height: 10), search],
                ),
        ),
        if (categoryBar.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _categoryChip(cs, l10n.translate('res_all'), null),
                for (final c in categoryBar) _categoryChip(cs, c.value, c.key),
              ],
            ),
          ),
      ],
    );

    final counts = <int, double>{};
    for (final l in _lines) {
      counts[l.productId] = (counts[l.productId] ?? 0) + l.quantity;
    }
    final money = ref.watch(currencyFormatterProvider);
    Widget tile(Product p) => _CatalogTile(
      name: p.name,
      detail: _showRetail ? null : '${p.planDurationMinutes} min',
      price: money.format(p.finalPrice),
      count: counts[p.id]?.round() ?? 0,
      onTap: () => _showRetail ? _addRetail(p) : _addService(p),
    );

    final empty = Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(
        l10n.translate(
          noServices ? 'no_bookable_services' : 'res_nothing_found',
        ),
        textAlign: TextAlign.center,
        style: TextStyle(color: cs.onSurfaceVariant),
      ),
    );
    const grid = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 210,
      mainAxisExtent: 100,
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
    );

    if (!scrolls) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: 12),
          if (items.isEmpty)
            empty
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: grid,
              itemCount: items.length,
              itemBuilder: (_, i) => tile(items[i]),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: header,
        ),
        Expanded(
          child: items.isEmpty
              ? Align(alignment: Alignment.topCenter, child: empty)
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  gridDelegate: grid,
                  itemCount: items.length,
                  itemBuilder: (_, i) => tile(items[i]),
                ),
        ),
      ],
    );
  }

  Widget _categoryChip(ColorScheme cs, String label, int? id) => Padding(
    padding: EdgeInsets.zero,
    child: ChoiceChip(
      showCheckmark: false,
      selected: _category == id,
      label: Text(label),
      labelStyle: TextStyle(
        fontWeight: FontWeight.w600,
        color: _category == id ? cs.onSecondaryContainer : cs.onSurface,
      ),
      selectedColor: cs.secondaryContainer,
      onSelected: (_) => setState(() => _category = id),
    ),
  );

  List<Widget> _blockFields(
    ThemeData theme,
    AppLocalizations l10n,
    Map<int, AgendaResource> resources,
    AgendaDay? day,
  ) {
    final cs = theme.colorScheme;
    final step = Duration(minutes: widget.stepMinutes);
    return [
      _label(theme, l10n.translate('res_when')),
      Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  final t = await _pickTime(_start, day);
                  if (t == null) return;
                  final len = _blockEnd.difference(_start);
                  setState(() {
                    _start = t;
                    _blockEnd = t.add(len);
                  });
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    hmRange(_start, _blockEnd),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
            _nudge(
              cs,
              Icons.remove_rounded,
              _blockEnd.subtract(step).isAfter(_start)
                  ? () => setState(() => _blockEnd = _blockEnd.subtract(step))
                  : () {},
            ),
            const SizedBox(width: 6),
            _nudge(
              cs,
              Icons.add_rounded,
              () => setState(() => _blockEnd = _blockEnd.add(step)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 20),
      _label(theme, l10n.translate('res_team')),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final r in resources.values)
            _staffChip(
              cs,
              label: r.name,
              avatar: ResourceAvatar(resource: r, radius: 11),
              selected: _resourceId == r.id,
              onTap: () => setState(() => _resourceId = r.id),
            ),
        ],
      ),
      const SizedBox(height: 20),
      _label(theme, l10n.translate('res_block_kind')),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final k in const ['BREAK', 'ABSENCE', 'BLOCK'])
            ChoiceChip(
              selected: _blockKind == k,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              label: Text(l10n.translate('res_block_${k.toLowerCase()}')),
              onSelected: (_) => setState(() => _blockKind = k),
            ),
        ],
      ),
      const SizedBox(height: 20),
      TextField(
        controller: _blockTitle,
        decoration: InputDecoration(
          labelText: l10n.translate('res_block_title'),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    ];
  }
}

/// One service or product to add: big enough to hit with a thumb, with a
/// count once it is in the booking.
class _CatalogTile extends StatelessWidget {
  final String name;
  final String? detail;
  final String price;
  final int count;
  final VoidCallback onTap;
  const _CatalogTile({
    required this.name,
    this.detail,
    required this.price,
    required this.count,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final picked = count > 0;
    return Material(
      color: picked ? cs.primaryContainer : cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: picked ? cs.primary : cs.outlineVariant,
          width: picked ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsetsDirectional.only(end: picked ? 22 : 0),
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: picked ? cs.onPrimaryContainer : cs.onSurface,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      if (detail != null) ...[
                        Icon(
                          Icons.schedule_rounded,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          detail!,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      // A long price shrinks rather than spill out of a
                      // narrow tile.
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              price,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: picked
                                    ? cs.onPrimaryContainer
                                    : cs.primary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (picked)
              PositionedDirectional(
                top: 8,
                end: 8,
                child: CircleAvatar(
                  radius: 11,
                  backgroundColor: cs.primary,
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: cs.onPrimary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Initials on the resource's colour: the face of a column.
class ResourceAvatar extends StatelessWidget {
  final AgendaResource resource;
  final double radius;
  const ResourceAvatar({super.key, required this.resource, this.radius = 18});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = resourceColor(resource.color, resource.id, cs);
    final onColor =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : Colors.black87;
    final parts = resource.name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    final initials = parts.isEmpty
        ? '?'
        : (parts.length == 1
                  ? parts.first.substring(0, math.min(2, parts.first.length))
                  : '${parts[0][0]}${parts[1][0]}')
              .toUpperCase();
    return CircleAvatar(
      radius: radius,
      backgroundColor: color,
      child: resource.isStaff
          ? Text(
              initials,
              style: TextStyle(
                color: onColor,
                fontSize: radius * 0.75,
                fontWeight: FontWeight.w700,
              ),
            )
          : Icon(resourceTypeIcon(resource.type), size: radius, color: onColor),
    );
  }
}

/// Another booking on one of this basket's resources at the same time.
typedef _Overlap = ({int resourceId, Reservation other, ReservationItem item});
