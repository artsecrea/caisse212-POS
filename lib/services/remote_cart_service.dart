import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../domain/models/order_models.dart';
import '../providers/database_providers.dart';
import '../providers/order_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/staff_id_provider.dart' show effectiveUserProvider;
import '../utils/app_localizations.dart';
import '../utils/currency_formatter.dart';
import '../utils/order_validation.dart';
import '../utils/snackbar_helper.dart';
import 'activity_log_service.dart';
import 'cart_lock.dart';
import 'line_price_override.dart';
import 'remote_cart_snapshot.dart';
import 'remote_line_builder.dart';
import 'remote_screen.dart';

/// What the order screen does for a remote `validate_order`: exactly what its
/// Validate button does, without asking anything. Returns null when the order
/// was saved, else the refusal. Registered by MainScreen while it is up.
typedef RemoteValidate = Future<RemoteCartError?> Function();

final remoteValidateHandlerProvider =
    StateProvider<RemoteValidate?>((ref) => null);

/// The owner's remote cart panel, till side (docs/CART_PROTECTION_CONTRACT.md).
///
/// * `cart_watch` opens a watch window; while it lasts, every change to what
///   the till shows is pushed to `PUT /pos/remote-cart`, debounced, one
///   request at a time, always the latest state.
/// * `cart_action` changes the cart on screen through the cashier's own code
///   paths, and answers with the cart as it is afterwards.
///
/// Only the cart on the order screen, only while a cashier is signed in.
class RemoteCartService {
  RemoteCartService(
    this._ref, {
    RemoteScreen Function()? screen,
    bool Function()? lineEditorOpen,
    Future<bool?> Function(Map<String, dynamic> body)? push,
    DateTime Function()? now,
  })  : _screenOverride = screen,
        _overlayOverride = lineEditorOpen,
        _pushOverride = push,
        _now = now ?? DateTime.now,
        // Seconds since the epoch: a restarted till starts above what it
        // sent before, unless it changed more than once a second (bms accepts
        // a lower number after 10 s anyway).
        _revision = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final Ref _ref;
  final RemoteScreen Function()? _screenOverride;
  final bool Function()? _overlayOverride;
  final Future<bool?> Function(Map<String, dynamic>)? _pushOverride;
  final DateTime Function() _now;

  int _revision;
  String? _lastKey;

  DateTime? _watchUntil;
  Timer? _debounce;
  bool _inFlight = false;
  bool _dirty = false;
  Future<void> _actions = Future.value();

  static const debounce = Duration(milliseconds: 300);
  static const _maxBody = 512 * 1024;

  RemoteScreen get screen =>
      _screenOverride?.call() ??
      RemoteScreenObserver.instance
          .screen(signedIn: _ref.read(currentUserProvider) != null);

  /// Only the order panel's line editors block the phone; any other dialog
  /// on the till (order type, reference, address…) does not.
  bool get _lineEditorOpen =>
      _overlayOverride?.call() ?? RemoteScreenObserver.instance.lineEditorOpen;

  bool get watching {
    final until = _watchUntil;
    return until != null && _now().isBefore(until);
  }

  // ── snapshot ────────────────────────────────────────────────────────────

  /// The current state, with a revision raised whenever anything in it moved.
  Map<String, dynamic> snapshot() {
    final scr = screen;
    final who = scr == RemoteScreen.login ? null : _ref.read(effectiveUserProvider);
    final showsCart = scr == RemoteScreen.order || scr == RemoteScreen.payment;
    final body = remoteCartBody(
      revision: 0,
      screen: scr,
      cashier: who == null ? null : (id: who.id, name: who.effectiveDisplayName),
      cart: showsCart ? _ref.read(orderProvider) : null,
      currency: _ref.read(settingsProvider).currency,
    );
    final key = jsonEncode(body);
    if (key != _lastKey) {
      _lastKey = key;
      _revision++;
    }
    return {...body, 'revision': _revision};
  }

  int get revision {
    snapshot();
    return _revision;
  }

  // ── watch + push ────────────────────────────────────────────────────────

  /// `{"type":"cart_watch","on":true,"ttlSeconds":120}` or `on:false`.
  void watch(Map<String, dynamic> command) {
    if (command['on'] == true) {
      final ttl = ((command['ttlSeconds'] as num?)?.toInt() ?? 120).clamp(5, 900);
      _watchUntil = _now().add(Duration(seconds: ttl));
      _debounce?.cancel();
      unawaited(_push());
    } else {
      _watchUntil = null;
      _debounce?.cancel();
    }
  }

  /// Something the till shows changed.
  void onChanged() {
    if (!watching) return;
    _debounce?.cancel();
    _debounce = Timer(debounce, () => unawaited(_push()));
  }

  Future<void> _push() async {
    if (!watching) return;
    if (_inFlight) {
      _dirty = true;
      return;
    }
    _inFlight = true;
    try {
      do {
        _dirty = false;
        final body = snapshot();
        if (jsonEncode(body).length > _maxBody) {
          Logger.instance.warning('Remote cart: snapshot over 512 KB, not sent');
          return;
        }
        final still = await (_pushOverride ??
            _ref.read(apiServiceProvider).putRemoteCart)(body);
        if (still == false) {
          _watchUntil = null;
          return;
        }
      } while (_dirty && watching);
    } catch (e) {
      Logger.instance.warning('Remote cart push failed: $e');
    } finally {
      _inFlight = false;
    }
  }

  // ── actions ─────────────────────────────────────────────────────────────

  /// Runs one `cart_action` and returns the whole reply body. Actions run one
  /// at a time, in arrival order.
  Future<Map<String, dynamic>> act(Map<String, dynamic> command) {
    final done = Completer<Map<String, dynamic>>();
    _actions = _actions.then((_) async => done.complete(await _actOne(command)));
    return done.future;
  }

  Future<Map<String, dynamic>> _actOne(Map<String, dynamic> c) async {
    final action = (c['action'] as String? ?? '').trim();
    final remoteUser = c['remoteUser'] is Map ? c['remoteUser'] as Map : const {};
    final who = (remoteUser['username'] as String?)?.trim();
    final byName = (who == null || who.isEmpty) ? 'remote' : who;
    try {
      await _apply(action, c, CartApproval(
        permission: 'remote',
        approverId: (remoteUser['id'] as num?)?.toInt(),
        approverName: byName,
        at: _now(),
      ));
      _announce(byName);
      _log(action, byName, 'ok');
      return {
        'ok': true,
        'data': {'snapshot': snapshot()},
      };
    } on RemoteCartError catch (e) {
      _log(action, byName, e.code);
      return {
        'ok': false,
        'error': e.message,
        'data': {
          'code': e.code,
          if (e.missing != null) 'missing': e.missing,
          'snapshot': snapshot(),
        },
      };
    } catch (e) {
      _log(action, byName, 'INVALID');
      return {
        'ok': false,
        'error': '$e',
        'data': {'code': 'INVALID', 'snapshot': snapshot()},
      };
    }
  }

  Future<void> _apply(
      String action, Map<String, dynamic> c, CartApproval approval) async {
    if (_ref.read(currentUserProvider) == null) {
      throw const RemoteCartError('NO_CART', 'no cashier is signed in on the till');
    }
    final scr = screen;
    if (scr == RemoteScreen.payment) {
      throw const RemoteCartError('BUSY', 'the cashier is taking a payment');
    }
    if (scr != RemoteScreen.order) {
      throw const RemoteCartError('NO_CART', 'the order screen is not open on the till');
    }
    if (_lineEditorOpen) {
      throw const RemoteCartError('BUSY', 'the cashier is editing this order');
    }
    final expected = (c['expectedRevision'] as num?)?.toInt();
    if (expected != null && expected != revision) {
      throw const RemoteCartError('STALE', 'cart changed');
    }

    final notifier = _ref.read(orderProvider.notifier);
    final settings = _ref.read(settingsProvider);
    void run(void Function() change) => notifier.runRemote(approval, change);

    switch (action) {
      case 'add_item':
        final productId = _int(c, 'productId', required: true)!;
        final quantity = _positive(c, 'quantity', fallback: 1);
        final line = await loadRemoteLine(
          _ref.read(databaseProvider),
          productId: productId,
          variantId: _int(c, 'variantId'),
          quantity: quantity,
          note: c['note'] as String?,
          options: _options(c['options']),
          channel: notifier.salesChannel,
          zeroPriceRate: settings.zeroPriceTvaRate,
        );
        _stillOnOrderScreen();
        run(() => notifier.addItem(line));

      case 'set_quantity':
        final q = _positive(c, 'quantity');
        final (i, item) = _line(c, unpaid: true);
        if (item.isSerialLine && q != 1) {
          throw const RemoteCartError('INVALID', 'a serial line holds exactly one unit');
        }
        run(() => notifier.updateItemQuantity(i, q));

      case 'remove_line':
        final (i, _) = _line(c, unpaid: true);
        final order = _ref.read(orderProvider);
        if (order.isSaved() && order.items.length <= 1) {
          throw const RemoteCartError('INVALID',
              'this is the last line of a saved order: use cancel_order');
        }
        run(() => notifier.removeItem(i));

      case 'set_price':
        final price = _number(c, 'unitPrice', required: true)!;
        if (price < 0) {
          throw const RemoteCartError('INVALID', 'unitPrice must be 0 or more');
        }
        final (_, before) = _line(c, unpaid: true);
        final tva = await overrideUnitTva(
            _ref.read(databaseProvider), before, price,
            zeroPriceRate: settings.zeroPriceTvaRate);
        _stillOnOrderScreen();
        // Re-found after the catalogue read: the cashier may have moved it.
        final (i, item) = _line(c, unpaid: true);
        final updated = item.copyWith(unitPrice: price, tva: tva);
        if (updated.manualDiscount > price + updated.componentTotal + 0.0001) {
          throw const RemoteCartError(
              'INVALID', 'the line discount is larger than the new price');
        }
        run(() => notifier.updateItem(i, updated));
        if ((price - item.finalPrice).abs() > 0.0001) {
          final currency = settings.currency;
          unawaited(_ref.read(activityLogServiceProvider).logPriceChanged(
                item.displayName,
                CurrencyFormatter.formatWithCurrency(item.finalPrice, currency),
                CurrencyFormatter.formatWithCurrency(price, currency),
                orderCode: _ref.read(orderProvider).orderCode,
                userId: approval.approverId,
                username: approval.approverName,
              ));
        }

      case 'discount_line':
        final (i, item) = _line(c, unpaid: true);
        final base = item.finalPrice + item.componentTotal;
        final (pct, amount) = _percentOrAmount(c);
        final perUnit = pct != null
            ? base * pct / 100
            : (item.quantity <= 0 ? 0.0 : amount! / item.quantity);
        if (perUnit > base + 0.0001) {
          throw const RemoteCartError('INVALID', 'the discount is larger than the line');
        }
        run(() => notifier.updateItem(i, item.copyWith(manualDiscount: perUnit)));

      case 'discount_order':
        final order = _ref.read(orderProvider);
        if (order.items.isEmpty) {
          throw const RemoteCartError('INVALID', 'the cart is empty');
        }
        if (order.hasPaidItems) {
          throw const RemoteCartError('INVALID', 'part of the order is already paid');
        }
        final (pct, amount) = _percentOrAmount(c);
        final base = order.totalBeforeDiscount;
        if (pct == null && base <= 0) {
          throw const RemoteCartError('INVALID', 'nothing to discount');
        }
        final percent = pct ?? amount! / base * 100;
        if (percent > 100 + 0.0001) {
          throw const RemoteCartError('INVALID', 'the discount is larger than the order');
        }
        run(() => notifier.setDiscountPercentage(percent.clamp(0, 100).toDouble()));

      case 'set_note':
        final note = c['note'];
        if (note is! String) {
          throw const RemoteCartError('INVALID', 'note must be a string ("" clears it)');
        }
        if (c['lineUid'] == null) {
          notifier.setNote(note);
        } else {
          final (i, item) = _line(c, unpaid: true);
          run(() => notifier.updateItem(i, item.copyWith(note: note.trim())));
        }

      case 'clear_cart':
        run(notifier.discardCart);

      case 'cancel_order':
        final order = _ref.read(orderProvider);
        if (!order.isSaved() || order.orderId == null) {
          throw const RemoteCartError(
              'NO_SAVED_ORDER', 'the cart on screen is not a saved order');
        }
        await _ensureSessionOpen(order.orderId!);
        _stillOnOrderScreen();
        final reason = (c['reason'] as String?)?.trim();
        run(notifier.recordUnsavedDropped);
        final repo = _ref.read(orderRepositoryProvider);
        await repo.updateOrderStatus(
          order.orderId!,
          'CANCELED',
          cancellationReason: (reason == null || reason.isEmpty) ? null : reason,
          userId: _ref.read(currentUserProvider)?.id,
        );
        if (order.tableId != null) {
          await repo.setTableOrderId(order.tableId!, null);
        }
        notifier.clearOrder();

      case 'validate_order':
        final order = _ref.read(orderProvider);
        if (order.items.isEmpty) {
          throw const RemoteCartError('INVALID', 'the cart is empty');
        }
        if (_ref.read(currentSessionProvider) == null) {
          throw const RemoteCartError('INVALID', 'no open session on the till');
        }
        final violation = validateOrderRules(order, settings);
        if (violation != null) throw needsInputFor(violation.fix);
        final handler = _ref.read(remoteValidateHandlerProvider);
        if (handler == null) {
          throw const RemoteCartError('NO_CART', 'the order screen is not open on the till');
        }
        final refused = await handler();
        if (refused != null) throw refused;

      case 'set_table':
        final tableId = _int(c, 'tableId', required: true)!;
        final order = _ref.read(orderProvider);
        if (order.isSaved()) {
          throw const RemoteCartError('INVALID',
              'a saved order is moved to another table on the till');
        }
        final db = _ref.read(databaseProvider);
        final table = await (db.select(db.areaTables)
              ..where((t) => t.id.equals(tableId)))
            .getSingleOrNull();
        if (table == null) {
          throw RemoteCartError('INVALID', 'no table $tableId');
        }
        if (table.orderId != null) {
          throw RemoteCartError('INVALID', 'table ${table.name} already has an order');
        }
        _stillOnOrderScreen();
        notifier.updateTable(table.id, table.name);
        if (_ref.read(orderProvider).type != 'DINE_IN') {
          notifier.setOrderType('DINE_IN');
        }

      default:
        throw RemoteCartError('INVALID', 'unknown action "$action"');
    }
  }

  /// After an await: the cashier may have left the order screen or opened a
  /// dialog meanwhile.
  void _stillOnOrderScreen() {
    if (screen != RemoteScreen.order) {
      throw const RemoteCartError('NO_CART', 'the order screen is not open on the till');
    }
    if (_lineEditorOpen) {
      throw const RemoteCartError('BUSY', 'the cashier is editing this order');
    }
  }

  Future<void> _ensureSessionOpen(int orderId) async {
    final db = _ref.read(databaseProvider);
    final row = await (db.select(db.orders)..where((o) => o.id.equals(orderId)))
        .getSingleOrNull();
    final sessionId = row?.sessionId;
    if (sessionId == null) return;
    final session = await (db.select(db.cashSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingleOrNull();
    if (session?.status == 'ended') {
      throw const RemoteCartError('ORDER_LOCKED', "the order's session is closed");
    }
  }

  (int, OrderItem) _line(Map<String, dynamic> c, {bool unpaid = false}) {
    final uid = c['lineUid'];
    if (uid is! String || uid.isEmpty) {
      throw const RemoteCartError('INVALID', 'lineUid is required');
    }
    final items = _ref.read(orderProvider).items;
    final i = items.indexWhere((l) => l.remoteLineUid == uid);
    if (i < 0) throw const RemoteCartError('LINE_NOT_FOUND', 'line not found');
    if (unpaid && items[i].ticketId != null) {
      throw const RemoteCartError('INVALID', 'line already paid');
    }
    return (i, items[i]);
  }

  static (double?, double?) _percentOrAmount(Map<String, dynamic> c) {
    final pct = _number(c, 'percent');
    final amount = _number(c, 'amount');
    if ((pct == null) == (amount == null)) {
      throw const RemoteCartError('INVALID', 'send percent or amount, not both');
    }
    if (pct != null && (pct < 0 || pct > 100)) {
      throw const RemoteCartError('INVALID', 'percent must be 0 to 100');
    }
    if (amount != null && amount < 0) {
      throw const RemoteCartError('INVALID', 'amount must be 0 or more');
    }
    return (pct, amount);
  }

  static double? _number(Map<String, dynamic> c, String key,
      {bool required = false}) {
    final v = c[key];
    if (v == null) {
      if (required) throw RemoteCartError('INVALID', '$key is required');
      return null;
    }
    if (v is! num) throw RemoteCartError('INVALID', '$key must be a number');
    return v.toDouble();
  }

  static int? _int(Map<String, dynamic> c, String key, {bool required = false}) {
    final v = _number(c, key, required: required);
    if (v == null) return null;
    if (v != v.roundToDouble()) {
      throw RemoteCartError('INVALID', '$key must be a whole number');
    }
    return v.toInt();
  }

  static double _positive(Map<String, dynamic> c, String key, {double? fallback}) {
    final v = _number(c, key, required: fallback == null) ?? fallback!;
    if (v <= 0) throw RemoteCartError('INVALID', '$key must be more than 0');
    return v;
  }

  static List<({int componentId, int quantity})>? _options(Object? raw) {
    if (raw == null) return null;
    if (raw is! List) {
      throw const RemoteCartError('INVALID', 'options must be a list');
    }
    return [
      for (final o in raw)
        if (o is Map && o['componentId'] is num)
          (
            componentId: (o['componentId'] as num).toInt(),
            quantity: (o['quantity'] as num?)?.toInt() ?? 1,
          )
        else
          throw const RemoteCartError(
              'INVALID', 'each option is {"componentId": int, "quantity": int}'),
    ];
  }

  void _announce(String by) {
    try {
      final l10n = AppLocalizations(Locale(_ref.read(settingsProvider).language));
      SnackBarHelper.showToast(
        l10n.translate('cart_remote_changed').replaceAll('{0}', by),
        kind: ToastKind.info,
      );
    } catch (_) {}
  }

  void _log(String action, String by, String outcome) {
    unawaited(_ref
        .read(activityLogServiceProvider)
        .logPosCommand('remote:cart_action',
            details: 'action=$action by=$by $outcome')
        .catchError((Object _) {}));
  }
}

/// NEEDS_INPUT for an order rule the till would have asked the cashier about.
RemoteCartError needsInputFor(OrderRuleFix fix) => switch (fix) {
      OrderRuleFix.setTable =>
        const RemoteCartError('NEEDS_INPUT', 'a table is required', missing: 'TABLE'),
      OrderRuleFix.setWaiter =>
        const RemoteCartError('NEEDS_INPUT', 'a waiter is required', missing: 'WAITER'),
      OrderRuleFix.setCustomer => const RemoteCartError(
          'NEEDS_INPUT', 'a customer is required', missing: 'CUSTOMER'),
      OrderRuleFix.setDeliveryAddress => const RemoteCartError(
          'NEEDS_INPUT', 'a delivery address is required', missing: 'ADDRESS'),
    };

/// Started at the app root (main.dart): it has to see every change to the
/// cart, the screen and the cashier while a watch is open.
final remoteCartServiceProvider = Provider<RemoteCartService>((ref) {
  final service = RemoteCartService(ref);
  ref.listen<CurrentOrder>(orderProvider, (_, __) => service.onChanged());
  ref.listen(currentUserProvider, (_, __) => service.onChanged());
  ref.listen(effectiveUserProvider, (_, __) => service.onChanged());
  void onScreen() => service.onChanged();
  RemoteScreenObserver.instance.changes.addListener(onScreen);
  ref.onDispose(
      () => RemoteScreenObserver.instance.changes.removeListener(onScreen));
  return service;
});
