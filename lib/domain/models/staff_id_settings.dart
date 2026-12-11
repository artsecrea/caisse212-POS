import '../../services/permission_service.dart';

/// Staff PIN / RFID badge options (docs/STAFF_ID_CONTRACT.md), per terminal.
///
/// Modelled on what Square, Toast and Lightspeed offer: a personal passcode or
/// card per person, the till locking after a timeout or after each sale, and a
/// card-only option so a code cannot be passed around.
class StaffIdSettings {
  /// The login screen takes a PIN or a badge instead of user + password.
  final bool pinLogin;

  /// "Identify to work": once the till is open, whoever uses it identifies
  /// with their PIN or badge, the till locks on its own, and the person who
  /// identified is the one whose permissions apply. Waiters can take orders on
  /// the till this way, without the waiter app.
  final bool lockMode;

  /// Lock after this long without a touch or a key. 0 = never.
  final int idleLockSeconds;

  /// Lock as soon as an order is sent, saved or paid — the next order starts
  /// with the next person's badge.
  final bool lockAfterOrder;

  /// Only a badge opens the till; the PIN keypad is hidden.
  final bool badgeOnly;

  /// A waiter's orders are put in their name (the order's waiter).
  final bool assignWaiter;

  /// Admin and manager approval prompts also take a PIN or a badge.
  final bool approvalsAcceptPin;

  /// What a waiter with no linked user may do. A waiter linked to a user
  /// works with that user's permissions instead.
  final List<String> waiterDefaultPermissions;

  const StaffIdSettings({
    this.pinLogin = false,
    this.lockMode = false,
    this.idleLockSeconds = 60,
    this.lockAfterOrder = true,
    this.badgeOnly = false,
    this.assignWaiter = true,
    this.approvalsAcceptPin = true,
    this.waiterDefaultPermissions = defaultWaiterPermissions,
  });

  /// Take orders and send them, nothing that moves money or removes food.
  static const List<String> defaultWaiterPermissions = [
    Permissions.ordersCreate,
    Permissions.ordersView,
    Permissions.ordersUpdate,
    Permissions.ordersItemAdd,
    Permissions.tablesSet,
    Permissions.customerSet,
    Permissions.printing,
    Permissions.ticketsPrint,
  ];

  /// Whether anything here needs a PIN or a badge to be read.
  bool get anyEnabled => pinLogin || lockMode;

  StaffIdSettings copyWith({
    bool? pinLogin,
    bool? lockMode,
    int? idleLockSeconds,
    bool? lockAfterOrder,
    bool? badgeOnly,
    bool? assignWaiter,
    bool? approvalsAcceptPin,
    List<String>? waiterDefaultPermissions,
  }) =>
      StaffIdSettings(
        pinLogin: pinLogin ?? this.pinLogin,
        lockMode: lockMode ?? this.lockMode,
        idleLockSeconds: idleLockSeconds ?? this.idleLockSeconds,
        lockAfterOrder: lockAfterOrder ?? this.lockAfterOrder,
        badgeOnly: badgeOnly ?? this.badgeOnly,
        assignWaiter: assignWaiter ?? this.assignWaiter,
        approvalsAcceptPin: approvalsAcceptPin ?? this.approvalsAcceptPin,
        waiterDefaultPermissions:
            waiterDefaultPermissions ?? this.waiterDefaultPermissions,
      );

  Map<String, dynamic> toJson() => {
        'pinLogin': pinLogin,
        'lockMode': lockMode,
        'idleLockSeconds': idleLockSeconds,
        'lockAfterOrder': lockAfterOrder,
        'badgeOnly': badgeOnly,
        'assignWaiter': assignWaiter,
        'approvalsAcceptPin': approvalsAcceptPin,
        'waiterDefaultPermissions': waiterDefaultPermissions,
      };

  factory StaffIdSettings.fromJson(Map<String, dynamic> json) {
    const d = StaffIdSettings();
    final perms = json['waiterDefaultPermissions'];
    return StaffIdSettings(
      pinLogin: json['pinLogin'] as bool? ?? d.pinLogin,
      lockMode: json['lockMode'] as bool? ?? d.lockMode,
      idleLockSeconds:
          (json['idleLockSeconds'] as num?)?.toInt().clamp(0, 86400) ??
              d.idleLockSeconds,
      lockAfterOrder: json['lockAfterOrder'] as bool? ?? d.lockAfterOrder,
      badgeOnly: json['badgeOnly'] as bool? ?? d.badgeOnly,
      assignWaiter: json['assignWaiter'] as bool? ?? d.assignWaiter,
      approvalsAcceptPin:
          json['approvalsAcceptPin'] as bool? ?? d.approvalsAcceptPin,
      waiterDefaultPermissions: perms is List
          ? [for (final p in perms) p.toString()]
          : d.waiterDefaultPermissions,
    );
  }
}
