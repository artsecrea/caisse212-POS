import 'dart:async';

import 'package:flutter/widgets.dart';

/// What the till's screen shows, as the owner's remote cart panel reports it.
enum RemoteScreen {
  login('LOGIN'),
  order('ORDER'),
  payment('PAYMENT'),
  other('OTHER');

  const RemoteScreen(this.code);
  final String code;
}

/// Follows the app's navigation so the remote cart panel knows which screen
/// is up, and whether a dialog sits on top of the order screen.
///
/// Registered on the root MaterialApp. The payment screen opens as a dialog
/// with no route name, so it reports itself ([paymentOpened] /
/// [paymentClosed]) rather than being guessed from the stack.
class RemoteScreenObserver extends NavigatorObserver {
  RemoteScreenObserver._();

  static final instance = RemoteScreenObserver._();

  /// Bumped on every change; the remote cart service listens to it.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  final List<Route<dynamic>> _stack = [];
  int _paymentOpen = 0;

  static const _loginRoutes = {'/login', '/tenant', '/tenant_login'};
  static const orderRoute = '/main';

  void paymentOpened() {
    _paymentOpen++;
    _changed();
  }

  void paymentClosed() {
    if (_paymentOpen > 0) _paymentOpen--;
    _changed();
  }

  /// The name of the top full-screen route, null when it has none.
  String? get topPageName {
    for (final r in _stack.reversed) {
      if (r is PageRoute) return r.settings.name;
    }
    return null;
  }

  /// One of the order panel's line editors is open (edit, quantity, note,
  /// course or round menu). They address the line by its position, so a
  /// remote change meanwhile could make them write to the wrong line; every
  /// other dialog (order type, reference, address…) does not block the phone.
  bool get lineEditorOpen =>
      _stack.any((r) => r.settings.name == lineEditorRoute);

  static const lineEditorRoute = 'line-editor';

  RemoteScreen screen({required bool signedIn}) => resolveRemoteScreen(
        signedIn: signedIn,
        paymentOpen: _paymentOpen > 0,
        topPageName: topPageName,
      );

  void _changed() {
    // Navigator callbacks run mid-operation: tell listeners afterwards.
    scheduleMicrotask(() => changes.value++);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.add(route);
    _changed();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _changed();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    _changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final i = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (i >= 0 && newRoute != null) {
      _stack[i] = newRoute;
    } else {
      if (oldRoute != null) _stack.remove(oldRoute);
      if (newRoute != null) _stack.add(newRoute);
    }
    _changed();
  }
}

/// Given to every order-panel dialog or menu that edits one line by its
/// position — see [RemoteScreenObserver.lineEditorOpen].
const lineEditorRouteSettings =
    RouteSettings(name: RemoteScreenObserver.lineEditorRoute);

/// The rule, apart from the navigator so it can be tested: no one signed in
/// is the login screen; the payment screen wins over what it covers; the
/// order screen is `/main`; anything else is OTHER.
RemoteScreen resolveRemoteScreen({
  required bool signedIn,
  required bool paymentOpen,
  required String? topPageName,
}) {
  if (!signedIn ||
      RemoteScreenObserver._loginRoutes.contains(topPageName)) {
    return RemoteScreen.login;
  }
  if (paymentOpen) return RemoteScreen.payment;
  if (topPageName == RemoteScreenObserver.orderRoute) return RemoteScreen.order;
  return RemoteScreen.other;
}
