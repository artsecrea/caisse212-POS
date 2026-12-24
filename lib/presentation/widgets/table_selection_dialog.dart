import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../data/database/app_database.dart' as db;
import '../../providers/database_providers.dart';
import '../../providers/order_provider.dart';
import '../../providers/settings_provider.dart';
import '../../utils/app_localizations.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/snackbar_helper.dart';
import 'call_waiter_dialog.dart';
import 'floor_plan_view.dart';
import 'keypad_field.dart';

/// How the picker shows the floor.
enum TablePickerView { grid, list, plan }

/// The table picker: the whole screen, because it IS the floor.
///
/// One bar says where you are and what the floor holds; one toolbar narrows
/// it down (area, search, free/occupied, waiter) and switches between grid,
/// list and the back office's drawn plan. Everything below is the tables.
class TableSelectionDialog extends ConsumerStatefulWidget {
  const TableSelectionDialog({Key? key}) : super(key: key);

  @override
  ConsumerState<TableSelectionDialog> createState() =>
      _TableSelectionDialogState();
}

class _TableSelectionDialogState extends ConsumerState<TableSelectionDialog> {
  @override
  void initState() {
    super.initState();
    // Repair the floor before showing it.
    //
    // Occupancy is a pointer that whichever path finished the order is meant
    // to clear, and a path that forgot leaves a table showing occupied with
    // nobody at it — which the cashier can only fix by knowing that a manual
    // clear exists. Recomputing it here means the picker is right whatever
    // happened before it opened. Unawaited: the list is a stream, so a release
    // simply arrives as an update rather than holding the dialog closed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(orderRepositoryProvider)
          .reconcileTableOccupancy(
            freeOnPayment:
                ref.read(settingsProvider).autoClearTableAfterPaying,
          )
          .catchError((Object e) {
        // Never block the picker on a repair: an unrepaired floor is still a
        // usable one.
        debugPrint('Table occupancy sweep failed: $e');
        return 0;
      });
    });
  }

  /// Remembered for the rest of the run: a floor that works from its plan
  /// opens on it.
  static TablePickerView _lastView = TablePickerView.grid;
  TablePickerView _view = _lastView;

  String _searchQuery = '';
  String _filterOption = 'all'; // all, withOrder, withoutOrder
  int? _selectedAreaId; // null means "All Areas"
  int? _selectedWaiterId; // null means "All waiters"

  /// Armed by the Transfer button, and only then does tapping a table move the
  /// order instead of opening it.
  ///
  /// Deliberately a mode rather than a prompt: asking "transfer or switch?" on
  /// every tap put a question in front of the cashier they had not asked, on
  /// the most-used action in the app. Moving a bill between tables is rare and
  /// deliberate, so it gets a button, and the rest of the time a tap is just a
  /// tap.
  bool _transferMode = false;

  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _setView(TablePickerView v) => setState(() => _view = _lastView = v);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final currentOrder = ref.watch(orderProvider);
    final hasTable = currentOrder.tableId != null;
    final isSavedOrder = currentOrder.orderId != null;
    final areas = ref.watch(areasProvider).valueOrNull ?? const <db.Area>[];
    final tables =
        ref.watch(areaTablesProvider).valueOrNull ?? const <db.AreaTable>[];
    final plans = ref.watch(floorPlansProvider).valueOrNull ?? const [];
    final waiterByOrder =
        ref.watch(orderWaiterIdsProvider).valueOrNull ?? const <int, int>{};

    // The plan needs a backend that serves plans; without one the choice is
    // not offered, and a remembered "plan" falls back to the grid.
    final view = _view == TablePickerView.plan && plans.isEmpty
        ? TablePickerView.grid
        : _view;

    bool matches(db.AreaTable t) => tableMatchesFilters(
          t,
          searchQuery: _searchQuery,
          filterOption: _filterOption,
          selectedWaiterId: _selectedWaiterId,
          waiterByOrder: waiterByOrder,
        );

    // Counts for the status filter: the tables of the chosen area (all of
    // them while searching, like the grid).
    final inScope = [
      for (final t in tables)
        if (_searchQuery.isNotEmpty ||
            _selectedAreaId == null ||
            t.areaId == _selectedAreaId)
          t
    ];
    final occupiedCount = inScope.where((t) => t.orderId != null).length;

    return Dialog.fullscreen(
      backgroundColor: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Top bar: where you are, what the floor holds, what you can do.
          Material(
            color: scheme.surfaceContainer,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                      tooltip: l10n.translate('close'),
                      iconSize: 28,
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _transferMode ? Icons.swap_horiz : Icons.table_restaurant,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        _transferMode
                            ? l10n.translate('transfer_order')
                            : l10n.translate('select_table'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (hasTable) ...[
                      const SizedBox(width: 12),
                      _Pill(
                        icon: Icons.place_outlined,
                        label:
                            '${l10n.translate('current')}: ${currentOrder.tableName ?? ''}',
                        color: scheme.primary,
                      ),
                    ],
                    const SizedBox(width: 16),
                    const Expanded(child: _FloorTotalsBar()),
                    const SizedBox(width: 12),
                    // Only offered when there is something to move: a saved
                    // order that is currently sitting on a table.
                    if (hasTable && isSavedOrder)
                      _transferMode
                          ? FilledButton.icon(
                              onPressed: () =>
                                  setState(() => _transferMode = false),
                              icon: const Icon(Icons.close, size: 18),
                              label: Text(l10n.translate('cancel')),
                            )
                          : OutlinedButton.icon(
                              onPressed: () =>
                                  setState(() => _transferMode = true),
                              icon: const Icon(Icons.swap_horiz, size: 18),
                              label: Text(l10n.translate('transfer')),
                            ),
                    // Unselect — only for a table picked on an order that is
                    // not saved yet.
                    if (hasTable && !isSavedOrder)
                      FilledButton.tonalIcon(
                        onPressed: () => Navigator.of(context)
                            .pop({'action': 'unselect'}),
                        icon: const Icon(Icons.clear, size: 18),
                        label: Text(l10n.translate('unselect_table')),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (_transferMode)
            Container(
              color: AppTheme.tintFill(context, Colors.blue),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline,
                      size: 18, color: AppTheme.tintOn(context, Colors.blue)),
                  const SizedBox(width: 8),
                  Text(
                    l10n.translate('transfer_pick_free_table'),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppTheme.tintOn(context, Colors.blue),
                    ),
                  ),
                ],
              ),
            ),

          // ── Toolbar: narrow the floor down, pick how to see it. One row on
          // a wide screen; on a till-sized one the areas and the view switch
          // share the first row and the filters get the second.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: LayoutBuilder(builder: (context, constraints) {
              final wide = constraints.maxWidth >= 1500;
              // The plan picks its own floor / area (a plan is one area).
              final areaTabs = view != TablePickerView.plan
                  ? _AreaTabs(
                      areas: areas,
                      tables: tables,
                      selected: _selectedAreaId,
                      onSelect: (id) => setState(() => _selectedAreaId = id),
                    )
                  : const SizedBox.shrink();
              // Table names are numbers on almost every floor, so the search
              // gets the anchored digit pad rather than nothing at all on a
              // touch-only till.
              final search = KeypadField(
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: l10n.translate('search_tables'),
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () => setState(() {
                            _searchController.clear();
                            _searchQuery = '';
                          }),
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: AppTheme.brMd,
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
                onChanged: (value) => setState(() {
                  _searchQuery = value.toLowerCase();
                  // When searching, show all areas
                  if (_searchQuery.isNotEmpty) _selectedAreaId = null;
                }),
              );
              final status = SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 'all',
                    label: Text('${l10n.translate('all')} ${inScope.length}'),
                  ),
                  ButtonSegment(
                    value: 'withOrder',
                    icon: const Icon(Icons.circle,
                        size: 10, color: Colors.orange),
                    label:
                        Text('${l10n.translate('occupied')} $occupiedCount'),
                  ),
                  ButtonSegment(
                    value: 'withoutOrder',
                    icon:
                        const Icon(Icons.circle, size: 10, color: Colors.green),
                    label: Text(
                        '${l10n.translate('free')} ${inScope.length - occupiedCount}'),
                  ),
                ],
                selected: {_filterOption},
                onSelectionChanged: (v) =>
                    setState(() => _filterOption = v.first),
              );
              // Who is on the floor. Only the waiters actually holding a
              // table are listed: a roster of everyone who has ever worked
              // here is a scrolling list of dead ends.
              final waiter = Consumer(builder: (context, ref, _) {
                final waiters = ref.watch(waitersProvider).valueOrNull ?? [];
                final onFloor = waiterByOrder.values.toSet();
                final shown =
                    waiters.where((w) => onFloor.contains(w.id)).toList();
                if (shown.isEmpty) return const SizedBox.shrink();
                // A waiter who leaves the floor while their filter is active
                // would otherwise leave the dropdown on a value it no longer
                // offers, which throws.
                final value = shown.any((w) => w.id == _selectedWaiterId)
                    ? _selectedWaiterId
                    : null;
                return Padding(
                  padding: const EdgeInsetsDirectional.only(start: 12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: AppTheme.brMd,
                    ),
                    child: DropdownButton<int?>(
                      value: value,
                      icon: const Icon(Icons.person_outline),
                      underline: const SizedBox.shrink(),
                      items: [
                        DropdownMenuItem<int?>(
                          value: null,
                          child: Text(l10n.translate('all_waiters')),
                        ),
                        for (final w in shown)
                          DropdownMenuItem<int?>(
                            value: w.id,
                            child: Text(
                                '${w.firstName} ${w.lastName ?? ''}'.trim()),
                          ),
                      ],
                      onChanged: (v) => setState(() => _selectedWaiterId = v),
                    ),
                  ),
                );
              });
              final viewSwitch = SegmentedButton<TablePickerView>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: TablePickerView.grid,
                    icon: const Icon(Icons.grid_view),
                    tooltip: l10n.translate('switch_to_grid_view'),
                  ),
                  ButtonSegment(
                    value: TablePickerView.list,
                    icon: const Icon(Icons.view_list),
                    tooltip: l10n.translate('switch_to_list_view'),
                  ),
                  if (plans.isNotEmpty)
                    ButtonSegment(
                      value: TablePickerView.plan,
                      icon: const Icon(Icons.map_outlined),
                      label: Text(l10n.translate('floor_plan')),
                    ),
                ],
                selected: {view},
                onSelectionChanged: (v) => _setView(v.first),
              );
              // The filters never push the row wider than the screen: they
              // shrink to fit instead.
              Widget fit(Widget w) => FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: w,
                  );

              if (wide) {
                return Row(children: [
                  Expanded(child: areaTabs),
                  const SizedBox(width: 12),
                  SizedBox(width: 220, child: search),
                  const SizedBox(width: 12),
                  status,
                  waiter,
                  const SizedBox(width: 12),
                  viewSwitch,
                ]);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(child: areaTabs),
                    const SizedBox(width: 12),
                    fit(viewSwitch),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: search),
                    const SizedBox(width: 12),
                    Flexible(
                      flex: 2,
                      child: fit(Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [status, waiter],
                      )),
                    ),
                  ]),
                ],
              );
            }),
          ),

          // ── The floor itself: everything that is left.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: view == TablePickerView.plan
                  ? FloorPlanView(
                      initialAreaId: _selectedAreaId,
                      onAreaChanged: (id) => _selectedAreaId = id,
                      matches: matches,
                      onSelect: (t) => _handleTableSelection(context, ref, t,
                          transferMode: _transferMode),
                    )
                  : _AvailableTablesTab(
                      isGridView: view == TablePickerView.grid,
                      searchQuery: _searchQuery,
                      filterOption: _filterOption,
                      selectedAreaId: _selectedAreaId,
                      selectedWaiterId: _selectedWaiterId,
                      transferMode: _transferMode,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A small rounded label with an icon, tinted with [color].
class _Pill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _Pill({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Text(label,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: color)),
        ],
      ),
    );
  }
}

/// The areas as tabs, each with how many of its tables are taken.
class _AreaTabs extends StatelessWidget {
  final List<db.Area> areas;
  final List<db.AreaTable> tables;
  final int? selected;
  final ValueChanged<int?> onSelect;

  const _AreaTabs({
    required this.areas,
    required this.tables,
    required this.selected,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (areas.isEmpty) return const SizedBox.shrink();

    Widget tab(int? id, String name, Iterable<db.AreaTable> own) {
      final busy = own.where((t) => t.orderId != null).length;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text('$name  $busy/${own.length}'),
          selected: selected == id,
          showCheckmark: false,
          labelStyle: TextStyle(
            fontWeight: selected == id ? FontWeight.w800 : FontWeight.w500,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          onSelected: (_) => onSelect(id),
        ),
      );
    }

    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          tab(null, l10n.translate('all'), tables),
          for (final a in areas)
            tab(a.id, a.name, tables.where((t) => t.areaId == a.id)),
        ],
      ),
    );
  }
}

/// The picker's search / status / waiter filters, minus the area: the grid
/// hides what fails them, the plan dims it.
bool tableMatchesFilters(
  db.AreaTable table, {
  required String searchQuery,
  required String filterOption,
  required int? selectedWaiterId,
  required Map<int, int> waiterByOrder,
}) {
  if (searchQuery.isNotEmpty &&
      !table.name.toLowerCase().contains(searchQuery)) {
    return false;
  }
  final hasOrder = table.orderId != null;
  if (filterOption == 'withOrder' && !hasOrder) return false;
  if (filterOption == 'withoutOrder' && hasOrder) return false;
  // An empty table has no waiter, so it cannot match a named one.
  if (selectedWaiterId != null) {
    final orderId = table.orderId;
    if (orderId == null) return false;
    if (waiterByOrder[orderId] != selectedWaiterId) return false;
  }
  return true;
}

class _AvailableTablesTab extends ConsumerWidget {
  final bool isGridView;
  final String searchQuery;
  final String filterOption;
  final int? selectedAreaId;
  final int? selectedWaiterId;
  final bool transferMode;

  const _AvailableTablesTab({
    required this.isGridView,
    required this.searchQuery,
    required this.filterOption,
    required this.selectedAreaId,
    required this.selectedWaiterId,
    required this.transferMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tablesAsync = ref.watch(areaTablesProvider);
    final waiterByOrder =
        ref.watch(orderWaiterIdsProvider).valueOrNull ?? const <int, int>{};
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return tablesAsync.when(
      data: (tables) {
        final filteredTables = [
          for (final t in tables)
            // Area filter only when not searching: a search spans the floor.
            if ((searchQuery.isNotEmpty ||
                    selectedAreaId == null ||
                    t.areaId == selectedAreaId) &&
                tableMatchesFilters(
                  t,
                  searchQuery: searchQuery,
                  filterOption: filterOption,
                  selectedWaiterId: selectedWaiterId,
                  waiterByOrder: waiterByOrder,
                ))
              t
        ];

        if (filteredTables.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.search_off, size: 64, color: scheme.outline),
                const SizedBox(height: 16),
                Text(
                  searchQuery.isNotEmpty
                      ? l10n.translate('no_tables_match_search')
                      : l10n.translate('no_tables_available'),
                  style:
                      TextStyle(fontSize: 16, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          );
        }

        if (isGridView) {
          return GridView.builder(
            padding: const EdgeInsets.all(2),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 210,
              childAspectRatio: 1.2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: filteredTables.length,
            itemBuilder: (context, index) => _TableCard(
              table: filteredTables[index],
              transferMode: transferMode,
            ),
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.all(2),
          itemCount: filteredTables.length,
          itemBuilder: (context, index) => _TableListItem(
            table: filteredTables[index],
            transferMode: transferMode,
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) => Center(
        child: Text(
          '${l10n.translate('error_loading_tables')}: $error',
          style: TextStyle(color: scheme.error),
        ),
      ),
    );
  }
}

/// The name of the waiter on [table], or null when nobody is.
///
/// Read through the order rather than the table: `area_tables` only holds an
/// order id, and the waiter belongs to the order. Shared by the card and the
/// list row so the two views can never disagree about who is on a table.
String? _waiterNameForTable(WidgetRef ref, db.AreaTable table) {
  final orderId = table.orderId;
  if (orderId == null) return null;
  final waiterId = ref.watch(orderWaiterIdsProvider).valueOrNull?[orderId];
  if (waiterId == null) return null;
  final waiters = ref.watch(waitersProvider).valueOrNull;
  if (waiters == null) return null;
  for (final w in waiters) {
    if (w.id == waiterId) {
      final name = '${w.firstName} ${w.lastName ?? ''}'.trim();
      return name.isEmpty ? null : name;
    }
  }
  return null;
}

/// A table in the grid: its name big enough to read from across the counter,
/// free (green) or taken (orange), and on a taken one what is still owed and
/// who is serving it. The table the open order sits on is ringed.
class _TableCard extends ConsumerWidget {
  final db.AreaTable table;
  final bool transferMode;

  const _TableCard({required this.table, required this.transferMode});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasOrder = table.orderId != null;
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final currency = ref.watch(currencyFormatterProvider);
    final due =
        ref.watch(unpaidTablesProvider).valueOrNull?.byTableId[table.id];
    final current =
        ref.watch(orderProvider.select((o) => o.tableId)) == table.id;
    final waiterName = _waiterNameForTable(ref, table);
    final MaterialColor hue = hasOrder ? Colors.orange : Colors.green;
    final ink = AppTheme.tintOn(context, hue);
    // In transfer mode only a free table can take the order.
    final dimmed = transferMode && hasOrder;

    return Opacity(
      opacity: dimmed ? 0.45 : 1,
      child: Material(
        color: AppTheme.tintFill(context, hue),
        shape: RoundedRectangleBorder(
          borderRadius: AppTheme.brMd,
          side: BorderSide(
            color: current ? scheme.primary : AppTheme.tintBorder(context, hue),
            width: current ? 3 : 1.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _handleTableSelection(context, ref, table,
              transferMode: transferMode),
          onLongPress: hasOrder
              ? () => _handleTableLongPress(context, ref, table)
              : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        table.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    Icon(Icons.person_outline, size: 16, color: ink),
                    Text('${table.capacity}',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: ink)),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Icon(Icons.circle, size: 9, color: hue),
                    const SizedBox(width: 5),
                    Text(
                      hasOrder
                          ? l10n.translate('occupied')
                          : l10n.translate('free'),
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ink),
                    ),
                  ],
                ),
                const Spacer(),
                if (due != null) ...[
                  // What is still owed, in the card's own colour so it reads
                  // at a glance from across the counter.
                  Text(
                    currency.format(due.due),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: ink,
                    ),
                  ),
                  // Only worth the line when something HAS been collected —
                  // otherwise every occupied table would carry a redundant
                  // "paid 0".
                  if (due.paid > 0.005)
                    Text(
                      '${l10n.translate('paid')} ${currency.format(due.paid)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.tintOn(context, Colors.green),
                      ),
                    ),
                ] else if (hasOrder)
                  Text(
                    l10n.translate('has_active_order'),
                    style: TextStyle(fontSize: 12, color: ink),
                  ),
                if (waiterName != null)
                  Row(
                    children: [
                      Icon(Icons.badge_outlined, size: 13, color: ink),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          waiterName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: ink),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A table in the list view: one row, same facts as the grid card.
class _TableListItem extends ConsumerWidget {
  final db.AreaTable table;
  final bool transferMode;

  const _TableListItem({required this.table, required this.transferMode});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasOrder = table.orderId != null;
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final currency = ref.watch(currencyFormatterProvider);
    final due =
        ref.watch(unpaidTablesProvider).valueOrNull?.byTableId[table.id];
    final current =
        ref.watch(orderProvider.select((o) => o.tableId)) == table.id;
    final MaterialColor hue = hasOrder ? Colors.orange : Colors.green;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: AppTheme.brMd,
        side: BorderSide(
          color: current ? scheme.primary : AppTheme.tintBorder(context, hue),
          width: current ? 2.5 : 1,
        ),
      ),
      child: ListTile(
        onTap: () => _handleTableSelection(context, ref, table,
            transferMode: transferMode),
        onLongPress: hasOrder
            ? () => _handleTableLongPress(context, ref, table)
            : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: CircleAvatar(
          backgroundColor: AppTheme.tintFill(context, hue),
          child: Icon(Icons.table_restaurant,
              color: AppTheme.tintOn(context, hue)),
        ),
        title: Text(
          table.name,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        subtitle: Text(
          [
            due == null
                ? '${l10n.translate('capacity')}: ${table.capacity} • ${hasOrder ? l10n.translate('has_active_order') : l10n.translate('available')}'
                : '${due.order.code} • '
                    '${l10n.translate('paid')} ${currency.format(due.paid)} • '
                    '${l10n.translate('remaining')} ${currency.format(due.due)}',
            // Same lookup the grid card uses, so the two views agree.
            if (_waiterNameForTable(ref, table) case final w?)
              '${l10n.translate('waiter')}: $w',
          ].join(' • '),
          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: AppTheme.tintFill(context, hue),
            border: Border.all(color: AppTheme.tintBorder(context, hue)),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            hasOrder ? l10n.translate('occupied') : l10n.translate('free'),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.tintOn(context, hue),
            ),
          ),
        ),
      ),
    );
  }
}

// Helper functions
Future<void> _handleTableSelection(
    BuildContext context, WidgetRef ref, db.AreaTable table,
    {bool transferMode = false}) async {
  // Load existing order for this table if any
  final orderRepo = ref.read(orderRepositoryProvider);
  final existingOrder = await orderRepo.getOrderByTable(table.id);
  // Everything below touches the dialog's context, and the lookup above is an
  // await: the picker can be gone by the time it returns.
  if (!context.mounted) return;

  // Transfer was armed explicitly, so a tap MOVES the bill rather than
  // opening the table. Refused onto an occupied one: the repository would
  // refuse it anyway, and saying so here costs the cashier nothing.
  if (transferMode) {
    final currentOrder = ref.read(orderProvider);
    final l10n = AppLocalizations.of(context)!;
    if (table.id == currentOrder.tableId) {
      SnackBarHelper.showToast(l10n.translate('already_on_this_table'), kind: ToastKind.warning);
      return;
    }
    if (existingOrder != null) {
      SnackBarHelper.showToast(l10n.translate('table_has_active_order'), kind: ToastKind.warning);
      return;
    }
    Navigator.of(context).pop({
      'id': table.id,
      'name': table.name,
      'action': 'transfer',
      'oldTableId': currentOrder.tableId,
    });
    return;
  }

  // Picking a table just goes to that table. There is no transfer prompt and
  // no "transfer or switch?" question: moving an order between tables is its
  // own deliberate action, not something to be asked about every time somebody
  // taps the floor plan. Whether the cashier's current cart survives is
  // decided downstream, and only genuinely unsaved work stops them.
  if (context.mounted) {
    Navigator.of(context).pop({
      'id': table.id,
      'name': table.name,
      'existingOrder': existingOrder,
    });
  }
}

/// The waiter on [table], read (not watched) for use inside a callback.
///
/// Goes through the order for the same reason [_waiterNameForTable] does:
/// `area_tables` holds only an order id, and the waiter belongs to the order.
({int id, String name})? _waiterOnTable(WidgetRef ref, db.AreaTable table) {
  final orderId = table.orderId;
  if (orderId == null) return null;
  final waiterId = ref.read(orderWaiterIdsProvider).valueOrNull?[orderId];
  if (waiterId == null) return null;
  final waiters = ref.read(waitersProvider).valueOrNull;
  if (waiters == null) return null;
  for (final w in waiters) {
    if (w.id != waiterId) continue;
    final name = '${w.firstName} ${w.lastName ?? ''}'.trim();
    return name.isEmpty ? null : (id: w.id, name: name);
  }
  return null;
}

/// Long-press on an occupied table.
///
/// Clearing the table is what this gesture has always done, and it stays the
/// only outcome unless calls are on AND somebody is actually assigned — a
/// chooser offering to call nobody would be a worse gesture than the one it
/// replaced.
Future<void> _handleTableLongPress(
    BuildContext context, WidgetRef ref, db.AreaTable table) async {
  final l10n = AppLocalizations.of(context)!;
  final waiter = ref.read(settingsProvider).waiterCallEnabled
      ? _waiterOnTable(ref, table)
      : null;

  if (waiter == null) {
    await _handleClearTable(context, ref, table);
    return;
  }

  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(table.name),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.of(ctx).pop('call'),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.campaign),
            title: Text(l10n.translate('call_waiter')),
            subtitle: Text(waiter.name),
          ),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.of(ctx).pop('clear'),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cleaning_services_outlined),
            title: Text(l10n.translate('clear_table')),
          ),
        ),
      ],
    ),
  );

  if (!context.mounted || choice == null) return;
  if (choice == 'call') {
    await showCallWaiterDialog(
      context,
      waiterId: waiter.id,
      waiterName: waiter.name,
      tableId: table.id,
      tableName: table.name,
    );
    return;
  }
  await _handleClearTable(context, ref, table);
}

Future<void> _handleClearTable(BuildContext context, WidgetRef ref, db.AreaTable table) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      final orderRepo = ref.read(orderRepositoryProvider);
      final order = await orderRepo.getOrderByTable(table.id);

      if (order == null || order.orderId == null) return;

      // Check if there are unpaid items
      final hasUnpaidItems = order.items.any((item) => item.ticketId == null);

      if (hasUnpaidItems) {
        // Show dialog with options to pay or clear
        final action = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l10n.translate('clear_table')),
            content: Text(
              '${table.name} ${l10n.translate('has_unpaid_items')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, 'cancel'),
                child: Text(l10n.translate('cancel')),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, 'clear'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                ),
                child: Text(l10n.translate('just_clear')),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, 'pay'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.green,
                  foregroundColor: Colors.white,
                ),
                child: Text(l10n.translate('pay_first')),
              ),
            ],
          ),
        );

        if (action == 'pay' && context.mounted) {
          // Navigate back with pay action
          Navigator.of(context).pop({
            'id': table.id,
            'name': table.name,
            'action': 'pay',
            'order': order,
          });
          return;
        } else if (action != 'clear') {
          return; // User cancelled
        }
      } else {
        // All items are paid, just confirm
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(l10n.translate('clear_table')),
            content: Text(
              '${l10n.translate('confirm_clear_table')} ${table.name}?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.translate('cancel')),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,
                ),
                child: Text(l10n.translate('clear')),
              ),
            ],
          ),
        );

        if (confirmed != true) return;
      }

      // Clear the table by setting orderId to null
      if (context.mounted) {
        await orderRepo.clearTableOrder(table.id);

        // Refresh the tables list
        ref.invalidate(areaTablesProvider);

        if (context.mounted) {
          SnackBarHelper.showToast('${table.name} ${l10n.translate('has_been_cleared')}', kind: ToastKind.success, duration: const Duration(seconds: 2));
        }
      }
    } catch (e) {
      if (context.mounted) {
        SnackBarHelper.showToast('${l10n.translate('error_clearing_table')}: $e', kind: ToastKind.error, duration: const Duration(seconds: 3));
      }
    }
  }

/// Paid against still-owed across every occupied table, in the top bar.
///
/// Its own widget so it rebuilds on the stream without dragging the whole
/// dialog with it, and so it can simply not be there while the first figures
/// are still being computed — a bar that flashes zeros and then corrects
/// itself is worse than one that arrives a frame late.
class _FloorTotalsBar extends ConsumerWidget {
  const _FloorTotalsBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final currency = ref.watch(currencyFormatterProvider);
    final summary = ref.watch(unpaidTablesProvider).valueOrNull;
    // Only what the tables are actually holding, so this bar is exactly the
    // sum of the amounts on the cards below it. A stray unpaid order still
    // pointing at a table it was cleared from belongs on the Z's unpaid sheet,
    // not in the floor's running total.
    final seated = summary?.seatedTables.toList() ?? const [];
    if (seated.isEmpty) {
      return const SizedBox.shrink();
    }
    final value = seated.fold(0.0, (s, e) => s + e.total);
    final paid = seated.fold(0.0, (s, e) => s + e.paid);
    final owed = seated.fold(0.0, (s, e) => s + e.due);
    final scheme = Theme.of(context).colorScheme;

    Widget figure(String label, String value, Color color) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              Text(
                value,
                style: TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w800, color: color),
              ),
            ],
          ),
        );

    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            figure(
              '${l10n.translate('occupied')} (${seated.length})',
              currency.format(value),
              scheme.onSurface,
            ),
            figure(l10n.translate('paid'), currency.format(paid),
                AppTheme.tintOn(context, Colors.green)),
            figure(l10n.translate('pending_payment'), currency.format(owed),
                AppTheme.tintOn(context, Colors.orange)),
          ],
        ),
      ),
    );
  }
}
