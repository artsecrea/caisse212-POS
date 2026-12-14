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
