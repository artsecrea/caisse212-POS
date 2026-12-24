import 'app_settings.dart';
import 'order_models.dart';

/// "À suivre" rules: which lines wait for a Suite, which a kitchen send may
/// carry, and which a Réclame chases.
///
/// Kept apart from the printer and the KDS feed so the two read the same
/// answer, and so it can be tested without either.

/// Kitchen states that mean the line is finished (or gone): nothing left to
/// chase. PAID only appears on legacy / cloud-paid rows.
const _kitchenDone = {
  'READY',
  'COMPLETED',
  'DELIVERED',
  'SERVED',
  'CANCELED',
  'CANCELLED',
  'PAID',
};

/// Whether [item] is held back for a Suite. Mode off = nothing waits, even a
/// line marked while it was on — the same rule courses follow.
bool waitsForSuite(OrderItem item, AppSettings settings) =>
    settings.aSuivreEnabled && item.awaitingSuite;

/// Whether waiting lines are kept off the kitchen entirely until the Suite
/// (as opposed to sent at once, flagged "À SUIVRE").
bool holdsUntilSuite(AppSettings settings) =>
    settings.aSuivreEnabled && settings.aSuivreHoldUntilSuite;

/// The lines a normal kitchen send may carry. In hold mode the waiting ones
/// stay behind, unprinted, so the Suite prints them as new.
List<OrderItem> kitchenSendLines(List<OrderItem> items, AppSettings settings) {
  if (!holdsUntilSuite(settings)) return items;
  return [
    for (final i in items)
      if (!i.awaitingSuite) i
  ];
}

/// The lines a Réclame chases: saved, with the kitchen, not waiting for a
/// Suite, and not finished. Printed at their full quantity — the cook is
/// being asked about the dish, not about a delta.
List<OrderItem> reclameLines(List<OrderItem> items, AppSettings settings) => [
      for (final i in items)
        if (i.id != null &&
            !waitsForSuite(i, settings) &&
            !_kitchenDone.contains(i.state.toUpperCase()))
          i
    ];

// ── Numbered rounds ────────────────────────────────────────────────────────
//
// A table can hold more than one "à suivre": mains in round 1, desserts in
// round 2… Each Suite releases the lowest round still waiting. Rounds are
// opened by pulling the order panel down, up to [AppSettings.aSuivreMaxRounds].

/// The highest round any line of the order is in (0 = none).
int highestFollowRound(Iterable<OrderItem> items) =>
    items.fold(0, (m, i) => i.followRound > m ? i.followRound : m);

/// The round the next Suite releases: the lowest one with a SAVED line still
/// waiting. Null when nothing saved is waiting (an unsaved line has to reach
/// the database before a Suite can release it).
int? nextSuiteRound(Iterable<OrderItem> items) {
  int? next;
  for (final i in items) {
    if (i.id == null || !i.awaitingSuite) continue;
    if (next == null || i.followRound < next) next = i.followRound;
  }
  return next;
}

/// The round a pull on the panel opens: one past every round the order (or
/// the cashier, with [active]) already has. Null at [max].
int? nextFollowRoundToOpen(Iterable<OrderItem> items,
    {required int active, required int max}) {
  final top = highestFollowRound(items);
  final next = (active > top ? active : top) + 1;
  return next > max ? null : next;
}

/// Whether every line of [round] has been released by its Suite. An empty
/// round (just opened, nothing rung into it yet) is not released.
bool followRoundReleased(Iterable<OrderItem> items, int round) {
  var any = false;
  for (final i in items) {
    if (i.followRound != round) continue;
    any = true;
    if (i.followReleasedAt == null && i.ticketId == null) return false;
  }
  return any;
}

/// One row of the order panel in à-suivre mode.
sealed class FollowPanelRow {
  const FollowPanelRow();
}

/// The separator above a round's lines. Round 0 is "send now".
class FollowRoundHeader extends FollowPanelRow {
  final int round;
  final int lineCount;
  final bool released;
  final bool active;
  const FollowRoundHeader({
    required this.round,
    required this.lineCount,
    required this.released,
    required this.active,
  });
}

/// An order line; [index] is its REAL position in the order's items.
class FollowLineRow extends FollowPanelRow {
  final int index;
  const FollowLineRow(this.index);
}

/// The panel's rows grouped by round: the newest round on top (the pull that
/// opens a round happens at the top), "send now" at the bottom. Inside a
/// round, lines the kitchen has not had yet come first, then newest first —
/// the same order the panel uses without rounds.
///
/// [active] is always shown, even empty, so a round the cashier just pulled
/// open is visible before anything is rung into it. The "send now" header is
/// only drawn when there is another round to tell it apart from.
List<FollowPanelRow> followPanelRows(List<OrderItem> items,
    {required int active}) {
  final byRound = <int, List<int>>{};
  final unsent = <int, List<int>>{};
  for (var i = items.length - 1; i >= 0; i--) {
    final it = items[i];
    final hasUnsent =
        it.ticketId == null && it.quantity > it.kdsPrintedQuantity;
    (hasUnsent ? unsent : byRound)
        .putIfAbsent(it.followRound, () => [])
        .add(i);
  }
  final rounds = {...byRound.keys, ...unsent.keys, if (active > 0) active}
      .toList()
    ..sort((a, b) => b.compareTo(a));
  final showNowHeader = rounds.any((r) => r > 0);
  final rows = <FollowPanelRow>[];
  for (final r in rounds) {
    final lines = [...?unsent[r], ...?byRound[r]];
    if (r > 0 || showNowHeader) {
      rows.add(FollowRoundHeader(
        round: r,
        lineCount: lines.length,
        released: r > 0 && followRoundReleased(items, r),
        active: r == active,
      ));
    }
    rows.addAll(lines.map(FollowLineRow.new));
  }
  return rows;
}

/// The round a LAN client (waiter app) asked for on a line: `followRound`
/// when it sends one, else `toFollow: true` = round 1, else 0 (send now).
int followRoundFromWire(Map<String, dynamic> json) {
  final raw = json['followRound'];
  final n = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
  if (n != null && n > 0) return n > 9 ? 9 : n;
  return json['toFollow'] == true ? 1 : 0;
}
