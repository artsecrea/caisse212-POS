import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_thermal_printer/utils/printer.dart';

import '../../providers/database_providers.dart';
import '../../providers/device_providers.dart';
import '../../services/diagnostics_service.dart';
import '../../services/printing_service.dart';
import '../../utils/app_localizations.dart';
import '../../utils/snackbar_helper.dart';
import '../super_admin/diagnostics_controller.dart' show stuckJobs;
import '../../platform/app_platform.dart';

enum PrinterHealth { ok, warning, error, unknown }

/// One printer the till prints to, with every job it does. The receipt
/// printer, the kitchen printer and pool printers can share an address; they
/// are one physical printer and get one row.
class PrinterDiagTarget {
  final String label;
  final String address;
  final ConnectionType type;
  final Set<PrinterPurpose> purposes;
  final NamedPrinter? pooled;
  final List<int> stationIds;

  PrinterDiagTarget({
    required this.label,
    required this.address,
    required this.type,
    Set<PrinterPurpose>? purposes,
    this.pooled,
    List<int>? stationIds,
  })  : purposes = purposes ?? {},
        stationIds = stationIds ?? [];

  String get key => '${type.name}|${address.trim().toLowerCase()}';
  String get host => address.split(':').first.trim();
  int get port {
    final parts = address.split(':');
    return parts.length > 1
        ? int.tryParse(parts[1]) ?? DiagnosticsService.printerPort
        : DiagnosticsService.printerPort;
  }
}

/// What one check of a printer found. For a USB target printing through a
/// Windows Standard TCP/IP port, [network] and [ping] are about the IP behind
/// that port.
class PrinterDiagResult {
  final NetworkPrinterStatus? network;
  final PingStats? ping;

  /// The OS queue of a USB printer; [queuesKnown] false when the OS was not
  /// asked (no spooler on this platform).
  final OsPrinter? queue;
  final bool queuesKnown;
  final bool? spoolerRunning;
  final DateTime at;

  const PrinterDiagResult({
    this.network,
    this.ping,
    this.queue,
    this.queuesKnown = false,
    this.spoolerRunning,
    required this.at,
  });

  PrinterDiagResult copyWith({
    NetworkPrinterStatus? network,
    PingStats? ping,
    OsPrinter? queue,
    bool? queuesKnown,
    bool? spoolerRunning,
  }) =>
      PrinterDiagResult(
        network: network ?? this.network,
        ping: ping ?? this.ping,
        queue: queue ?? this.queue,
        queuesKnown: queuesKnown ?? this.queuesKnown,
        spoolerRunning: spoolerRunning ?? this.spoolerRunning,
        at: DateTime.now(),
      );
}

enum CheckState { pass, info, warn, fail }

/// One line of a printer's diagnostic: a title, what was found and, when
/// something is wrong, what to do. Texts are localization keys; [args] fill
/// their `{placeholders}`.
class DiagCheck {
  final String id;
  final String title;
  final CheckState state;
  final List<String> value;
  final Map<String, String> args;
  final String? fix;

  const DiagCheck(this.id, this.title, this.state, this.value,
      {this.args = const {}, this.fix});
}

/// The OS queue a USB target prints to, by address or pool printer name.
OsPrinter? queueFor(PrinterDiagTarget t, PrinterQueues q) {
  final keys = {
    t.address.trim().toLowerCase(),
    if (t.pooled != null) t.pooled!.name.trim().toLowerCase(),
  };
  return q.printers
      .where((p) => keys.contains(p.name.trim().toLowerCase()))
      .firstOrNull;
}

/// Ping, print port and ESC/POS status checks of one IP printer.
List<DiagCheck> networkChecks(NetworkPrinterStatus? n, PingStats? ping, int port) {
  final out = <DiagCheck>[];
  final reachable = n?.reachable ?? false;
  if (ping != null) {
    if (ping.answered) {
      final lossy = ping.lossPercent > 0;
      out.add(DiagCheck('ping', 'pd_ping', lossy ? CheckState.warn : CheckState.pass,
          [lossy ? 'pd_ping_loss' : 'pd_ping_ok'],
          args: {
            'ms': ping.avgMs!.toStringAsFixed(0),
            'loss': '${ping.lossPercent}',
          },
          fix: lossy ? 'pd_fix_ping_loss' : null));
    } else if (reachable) {
      // Plenty of printers ignore ICMP; the port answering is what counts.
      out.add(const DiagCheck('ping', 'pd_ping', CheckState.info, ['pd_ping_blocked'],
          fix: 'pd_fix_ping_blocked'));
    } else {
      out.add(const DiagCheck('ping', 'pd_ping', CheckState.fail, ['pd_ping_none'],
          fix: 'pd_fix_no_reply'));
    }
  }
  if (n == null) return out;
  if (!reachable) {
    out.add(DiagCheck('port', 'pd_port', CheckState.fail, const ['pd_port_closed'],
        args: {'port': '$port'},
        fix: (ping?.answered ?? false) ? 'pd_fix_port_closed' : 'pd_fix_no_reply'));
    return out;
  }
  out.add(DiagCheck('port', 'pd_port', CheckState.pass, const ['pd_port_open'],
      args: {'port': '$port', 'ms': '${n.latencyMs ?? 0}'}));
  if (!n.statusKnown) {
    out.add(const DiagCheck('printer', 'pd_printer', CheckState.info, ['pd_not_reported'],
        fix: 'pd_fix_not_reported'));
    return out;
  }
  out.add(n.offline
      ? const DiagCheck('printer', 'pd_printer', CheckState.fail, ['pd_printer_offline'],
          fix: 'pd_fix_offline')
      : const DiagCheck('printer', 'pd_printer', CheckState.pass, ['pd_printer_online']));
  out.add(n.coverOpen
      ? const DiagCheck('cover', 'pd_cover', CheckState.fail, ['pd_cover_open'],
          fix: 'pd_fix_cover')
      : const DiagCheck('cover', 'pd_cover', CheckState.pass, ['pd_cover_closed']));
  if (n.paperOut) {
    out.add(const DiagCheck('paper', 'pd_paper', CheckState.fail, ['pd_paper_out'],
        fix: 'pd_fix_paper_out'));
  } else if (!n.paperKnown && !n.paperLow) {
    out.add(const DiagCheck('paper', 'pd_paper', CheckState.info, ['pd_not_reported']));
  } else if (n.paperLow) {
    out.add(const DiagCheck('paper', 'pd_paper', CheckState.warn, ['pd_paper_low'],
        fix: 'pd_fix_paper_low'));
  } else {
    out.add(const DiagCheck('paper', 'pd_paper', CheckState.pass, ['pd_paper_ok']));
  }
  final errors = [
    if (n.cutterError) 'pd_errors_cutter',
    if (n.unrecoverableError) 'pd_errors_fatal',
    if (n.overheated) 'pd_errors_heat',
    if (n.hasError && !n.cutterError && !n.unrecoverableError && !n.overheated)
      'pd_errors_generic',
  ];
  out.add(errors.isEmpty
      ? const DiagCheck('errors', 'pd_errors', CheckState.pass, ['pd_errors_none'])
      : DiagCheck('errors', 'pd_errors', CheckState.fail, errors, fix: 'pd_fix_errors'));
  return out;
}

/// Everything known about [t] from [r], in the order a technician would
/// look: the computer side first, then the cable, then the printer itself.
List<DiagCheck> printerChecks(PrinterDiagTarget t, PrinterDiagResult? r) {
  if (r == null) return const [];
  if (t.type == ConnectionType.NETWORK) {
    return networkChecks(r.network, r.ping, t.port);
  }
  if (t.type != ConnectionType.USB || !r.queuesKnown) {
    return const [
      DiagCheck('connection', 'pd_connection', CheckState.info, ['pd_conn_unknown'])
    ];
  }
  final out = <DiagCheck>[];
  if (r.spoolerRunning != null) {
    out.add(r.spoolerRunning!
        ? const DiagCheck('spooler', 'pd_spooler', CheckState.pass, ['pd_spooler_running'])
        : const DiagCheck('spooler', 'pd_spooler', CheckState.fail, ['pd_spooler_stopped'],
            fix: 'pd_fix_spooler'));
  }
  final q = r.queue;
  if (q == null) {
    out.add(const DiagCheck('queue', 'pd_queue', CheckState.fail, ['pd_queue_missing'],
        fix: 'pd_fix_queue_missing'));
    return out;
  }
  out.add(DiagCheck('queue', 'pd_queue', CheckState.pass, const ['pd_queue_found'],
      args: {'name': q.name, 'port': q.port}));
  if (q.usbPresent != null) {
    out.add(q.usbPresent!
        ? const DiagCheck('usb', 'pd_usb', CheckState.pass, ['pd_usb_present'])
        : const DiagCheck('usb', 'pd_usb', CheckState.fail, ['pd_usb_absent'],
            fix: 'pd_fix_usb'));
  }
  final winProblems = q.problems.where((k) => k != 'diag_usb_unplugged').toList();
  if (winProblems.isNotEmpty) {
    out.add(DiagCheck('windows', 'pd_windows', CheckState.fail, winProblems,
        fix: 'pd_fix_windows'));
  } else if (q.usbPresent != false) {
    out.add(const DiagCheck('windows', 'pd_windows', CheckState.pass, ['pd_windows_ready']));
  }
  out.add(DiagCheck('jobs', 'pd_jobs',
      q.jobs >= stuckJobs ? CheckState.warn : CheckState.pass, const ['pd_jobs_count'],
      args: {'count': '${q.jobs}'}, fix: q.jobs >= stuckJobs ? 'pd_fix_jobs' : null));
  if (q.isTcpPort) {
    out.addAll(networkChecks(
        r.network, r.ping, q.hostPort == 0 ? DiagnosticsService.printerPort : q.hostPort));
  }
  return out;
}

/// Worst of the checks. A printer is OK only when something was actually
/// verified and nothing failed: "could not tell" is never shown as OK.
PrinterHealth healthOf(List<DiagCheck> checks) {
  if (checks.any((c) => c.state == CheckState.fail)) return PrinterHealth.error;
  if (checks.any((c) => c.state == CheckState.warn)) return PrinterHealth.warning;
  if (checks.any((c) => c.state == CheckState.pass)) return PrinterHealth.ok;
  return PrinterHealth.unknown;
}

PrinterHealth printerHealth(PrinterDiagTarget t, PrinterDiagResult? r) =>
    healthOf(printerChecks(t, r));

/// Builds the rows from the printing configuration: receipt, kitchen, then
/// the pool, merged by address.
List<PrinterDiagTarget> buildPrinterTargets(
  PrinterConfig c,
  List<NamedPrinter> pool,
  Map<int, List<String>> assignments, {
  required String receiptLabel,
  required String kitchenLabel,
}) {
  final byKey = <String, PrinterDiagTarget>{};
  PrinterDiagTarget? add(
      String label, String? address, String? name, ConnectionType? type) {
    final addr = (address ?? '').trim().isNotEmpty
        ? address!.trim()
        : (name ?? '').trim();
    if (addr.isEmpty || type == null) return null;
    final t = PrinterDiagTarget(label: label, address: addr, type: type);
    return byKey.putIfAbsent(t.key, () => t);
  }

  add(receiptLabel, c.receiptPrinterAddress, c.receiptPrinterName,
          c.receiptConnectionType)
      ?.purposes
      .add(PrinterPurpose.receipt);
  if (c.kdsEnabled) {
    add(kitchenLabel, c.kdsPrinterAddress, c.kdsPrinterName,
            c.kdsConnectionType)
        ?.purposes
        .add(PrinterPurpose.kds);
  }
  for (final p in pool) {
    final existing = add(p.label.isNotEmpty ? p.label : p.name, p.address,
        p.name, p.connectionType);
    if (existing == null) continue;
    final stations = [
      for (final e in assignments.entries)
        if (e.value.contains(p.id)) e.key
    ];
    final merged = PrinterDiagTarget(
      label: existing.label,
      address: existing.address,
      type: existing.type,
      purposes: existing.purposes,
      pooled: existing.pooled ?? p,
      stationIds: [...existing.stationIds, ...stations],
    );
    byKey[existing.key] = merged;
  }
  return byKey.values.toList();
}

/// Runs the checks of one printer. [onStep] names the step starting (a
/// localization key) and [onProgress] gets the result so far, so a window can
/// show each answer as it arrives.
Future<PrinterDiagResult> probePrinter(
  PrinterDiagTarget t, {
  PrinterQueues? queues,
  int pings = 1,
  void Function(String step)? onStep,
  void Function(PrinterDiagResult partial)? onProgress,
}) async {
  var r = PrinterDiagResult(at: DateTime.now());
  void emit(PrinterDiagResult next) {
    r = next;
    onProgress?.call(r);
  }

  String? host;
  var port = t.port;
  if (t.type == ConnectionType.NETWORK) {
    host = t.host;
  } else if (t.type == ConnectionType.USB &&
      (AppPlatform.isWindows || AppPlatform.isLinux)) {
    onStep?.call('pd_step_queues');
    final q = queues ?? await DiagnosticsService.printerQueues();
    final oq = queueFor(t, q);
    emit(PrinterDiagResult(
        queue: oq,
        queuesKnown: true,
        spoolerRunning: q.spoolerRunning,
        at: DateTime.now()));
    if (oq != null && oq.isTcpPort) {
      host = oq.hostAddress;
      port = oq.hostPort == 0 ? DiagnosticsService.printerPort : oq.hostPort;
    }
  } else {
    emit(PrinterDiagResult(at: DateTime.now()));
    return r;
  }
  if (host == null || host.isEmpty) return r;

  // Side by side: ping and the port probe do not wait for each other, so a
  // check costs the slower of the two instead of their sum.
  onStep?.call('pd_step_ping');
  var pingDone = false, portDone = false;
  await Future.wait([
    DiagnosticsService.pingStats(host, count: pings).then((ping) {
      pingDone = true;
      emit(r.copyWith(ping: ping));
      if (!portDone) onStep?.call('pd_step_port');
    }),
    // A LAN printer answers in milliseconds; 2 s is already generous.
    DiagnosticsService.probeNetworkPrinter('$host:$port',
            connectTimeout: const Duration(seconds: 2))
        .then((n) {
      portDone = true;
      emit(r.copyWith(network: n));
      if (!pingDone) onStep?.call('pd_step_ping');
    }),
  ]);
  return r;
}

Color healthColor(PrinterHealth h, ColorScheme cs) => switch (h) {
      PrinterHealth.ok => Colors.green.shade600,
      PrinterHealth.warning => Colors.orange.shade700,
      PrinterHealth.error => cs.error,
      PrinterHealth.unknown => cs.outline,
    };

IconData healthIcon(PrinterHealth h) => switch (h) {
      PrinterHealth.ok => Icons.check_circle,
      PrinterHealth.warning => Icons.warning_amber_rounded,
      PrinterHealth.error => Icons.error,
      PrinterHealth.unknown => Icons.help_outline,
    };

Color checkColor(CheckState s, ColorScheme cs) => switch (s) {
      CheckState.pass => Colors.green.shade600,
      CheckState.info => cs.onSurfaceVariant,
      CheckState.warn => Colors.orange.shade700,
      CheckState.fail => cs.error,
    };

IconData checkIcon(CheckState s) => switch (s) {
      CheckState.pass => Icons.check_circle,
      CheckState.info => Icons.info_outline,
      CheckState.warn => Icons.warning_amber_rounded,
      CheckState.fail => Icons.cancel,
    };

String _fill(String text, Map<String, String> args) {
  var out = text;
  args.forEach((k, v) => out = out.replaceAll('{$k}', v));
  return out;
}

String checkValue(AppLocalizations l, DiagCheck c) =>
    c.value.map((k) => _fill(l.translate(k), c.args)).join(', ');

String _hms(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}'
    ':${t.second.toString().padLeft(2, '0')}';

String _connectionLine(PrinterDiagTarget t) => '${t.type.name} · ${t.address}';

IconData _connectionIcon(ConnectionType t) => switch (t) {
      ConnectionType.NETWORK => Icons.lan_outlined,
      ConnectionType.USB => Icons.usb,
      _ => Icons.bluetooth,
    };

/// Plain-text report of one printer, for pasting into a support chat.
String printerReport(AppLocalizations l, PrinterDiagTarget t, List<DiagCheck> checks,
    {DateTime? at}) {
  final b = StringBuffer()
    ..writeln('${t.label} — ${_connectionLine(t)}')
    ..writeln(l
        .translate('prt_diag_checked_at')
        .replaceAll('{time}', _hms(at ?? DateTime.now())));
  for (final c in checks) {
    final mark = switch (c.state) {
      CheckState.pass => '[OK]',
      CheckState.info => '[i]',
      CheckState.warn => '[!]',
      CheckState.fail => '[X]',
    };
    b.writeln('$mark ${l.translate(c.title)}: ${checkValue(l, c)}');
    if (c.fix != null && c.state != CheckState.pass) {
      b.writeln('    -> ${_fill(l.translate(c.fix!), c.args)}');
    }
  }
  return b.toString();
}

/// "Diagnostic" tab of the printer settings: is every printer the till uses
/// answering, and does a test page come out.
class PrinterDiagnosticsTab extends ConsumerStatefulWidget {
  const PrinterDiagnosticsTab({super.key});

  @override
  ConsumerState<PrinterDiagnosticsTab> createState() =>
      _PrinterDiagnosticsTabState();
}

class _PrinterDiagnosticsTabState extends ConsumerState<PrinterDiagnosticsTab> {
  static const _autoEvery = Duration(seconds: 20);
  static const _buttonSize = Size(0, 52);

  final Map<String, PrinterDiagResult> _results = {};
  final Set<String> _busy = {};
  final Set<String> _printing = {};
  PrinterQueues? _queues;

  /// The OS queue list is folded away until asked for.
  bool _queuesOpen = false;
  bool _running = false;
  bool _auto = true;
  DateTime? _checkedAt;
  Timer? _timer;
  final List<StreamSubscription> _subs = [];

  PrinterConfig _config = const PrinterConfig();
  PrintAlert? _alert;
  int _queueDepth = 0;

  bool get _hasSpooler => AppPlatform.isWindows || AppPlatform.isLinux;

  @override
  void initState() {
    super.initState();
    final service = ref.read(printingServiceProvider);
    _config = service.config;
    _alert = service.printAlert;
    _queueDepth = service.printQueueDepth;
    _subs.add(service.configStream.listen((c) {
      if (mounted) setState(() => _config = c);
    }));
    _subs.add(service.printAlertStream.listen((a) {
      if (mounted) setState(() => _alert = a);
    }));
    _subs.add(service.printQueueDepthStream.listen((d) {
      if (mounted) setState(() => _queueDepth = d);
    }));
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkAll());
    _armTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _armTimer() {
    _timer?.cancel();
    if (!_auto) return;
    _timer = Timer.periodic(_autoEvery, (_) => _checkAll(auto: true));
  }

  List<PrinterDiagTarget> _targets() {
    final l = AppLocalizations.of(context)!;
    final service = ref.read(printingServiceProvider);
    return buildPrinterTargets(
      _config,
      service.printerPool,
      service.stationAssignments,
      receiptLabel: l.translate('diag_receipt_printer'),
      kitchenLabel: l.translate('diag_kitchen_printer'),
    );
  }

  /// Checks every printer. The automatic round stands aside while tickets
  /// are going out: most network printers take one connection at a time, and
  /// a probe holding it would push a real ticket into its retries.
  Future<void> _checkAll({bool auto = false}) async {
    if (_running || !mounted) return;
    if (auto && _queueDepth > 0) return;
    final targets = _targets();
    final needQueues = _hasSpooler &&
        (!auto || targets.any((t) => t.type == ConnectionType.USB));
    setState(() => _running = true);
    try {
      // Read once, shared by every USB printer; network printers do not wait
      // for it. Each card fills in as soon as its own answer arrives.
      final queuesF = needQueues
          ? DiagnosticsService.printerQueues()
          : Future<PrinterQueues?>.value(null);
      await Future.wait([
        queuesF.then((q) {
          if (q != null && mounted) setState(() => _queues = q);
        }),
        for (final t in targets)
          (t.type == ConnectionType.USB
                  ? queuesF.then((q) => probePrinter(t, queues: q))
                  : probePrinter(t))
              .then((r) {
            if (mounted) setState(() => _results[t.key] = r);
          }),
      ]);
      if (mounted) setState(() => _checkedAt = DateTime.now());
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _checkOne(PrinterDiagTarget t) async {
    if (_busy.contains(t.key)) return;
    setState(() => _busy.add(t.key));
    try {
      final r = await probePrinter(t, pings: 2);
      if (!mounted) return;
      setState(() => _results[t.key] = r);
    } finally {
      if (mounted) setState(() => _busy.remove(t.key));
    }
  }

  Future<bool> _sendTestPage(PrinterDiagTarget t) async {
    final service = ref.read(printingServiceProvider);
    try {
      if (t.purposes.contains(PrinterPurpose.receipt)) {
        return await service.printTestPage(PrinterPurpose.receipt);
      } else if (t.purposes.contains(PrinterPurpose.kds)) {
        return await service.printTestPage(PrinterPurpose.kds);
      } else if (t.pooled != null) {
        return await service.testPoolPrinter(t.pooled!);
      }
    } catch (_) {}
    return false;
  }

  Future<void> _testPrint(PrinterDiagTarget t) async {
    if (_printing.contains(t.key)) return;
    final l = AppLocalizations.of(context)!;
    setState(() => _printing.add(t.key));
    final ok = await _sendTestPage(t);
    if (mounted) setState(() => _printing.remove(t.key));
    SnackBarHelper.showToast(
        '${t.label}: ${l.translate(ok ? 'diag_test_print_sent' : 'diag_test_print_failed')}',
        kind: ok ? ToastKind.success : ToastKind.error);
    // A test page that did not come out is the moment to know why.
    if (!ok && mounted) _checkOne(t);
  }

  Future<void> _printAddress(PrinterDiagTarget t) async {
    final l = AppLocalizations.of(context)!;
    final ok = await DiagnosticsService.printAddressLabel(
        t.host, t.port, [t.label, 'Port ${t.port}']);
    SnackBarHelper.showToast(
        l.translate(ok ? 'diag_test_print_sent' : 'diag_test_print_failed'),
        kind: ok ? ToastKind.success : ToastKind.error);
  }

  Future<void> _spoolerFix(Future<void> Function() run) async {
    final l = AppLocalizations.of(context)!;
    try {
      await run();
      SnackBarHelper.showToast(l.translate('success'), kind: ToastKind.success);
    } catch (e) {
      SnackBarHelper.showToast('$e', kind: ToastKind.error);
    }
    if (mounted) _checkAll();
  }

  Future<void> _openDiagnosis(PrinterDiagTarget t) async {
    final result = await showDialog<PrinterDiagResult>(
      context: context,
      builder: (_) => PrinterDiagnosisDialog(
        target: t,
        onTestPrint: () => _sendTestPage(t),
        onClearQueues: _hasSpooler ? DiagnosticsService.clearPrintQueues : null,
        onRestartSpooler: _hasSpooler ? DiagnosticsService.restartSpooler : null,
      ),
    );
    if (result != null && mounted) setState(() => _results[t.key] = result);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final targets = _targets();
    final healths = {
      for (final t in targets) t.key: printerHealth(t, _results[t.key])
    };
    final bad = healths.values
        .where((h) => h == PrinterHealth.error || h == PrinterHealth.warning)
        .length;
    final unverified = _checkedAt == null
        ? 0
        : healths.values.where((h) => h == PrinterHealth.unknown).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _summaryCard(l, cs, targets.length, bad, unverified),
        if (!_config.printingEnabled)
          _banner(cs, Icons.print_disabled, cs.error,
              l.translate('prt_diag_printing_off')),
        if (_alert != null) _alertBanner(l, cs, _alert!),
        if (_queueDepth > 0)
          _banner(cs, Icons.hourglass_top, cs.primary,
              l.translate('prt_diag_queue').replaceAll('{count}', '$_queueDepth')),
        if (_queues?.spoolerRunning == false)
          _banner(
            cs,
            Icons.report_gmailerrorred,
            cs.error,
            '${l.translate('diag_issue_spooler')} — ${l.translate('diag_issue_spooler_hint')}',
            action: TextButton(
              onPressed: () => _spoolerFix(DiagnosticsService.restartSpooler),
              child: Text(l.translate('diag_restart_spooler')),
            ),
          ),
        const SizedBox(height: 16),
        if (targets.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Column(children: [
                Icon(Icons.print_disabled, size: 56, color: cs.onSurfaceVariant),
                const SizedBox(height: 12),
                Text(l.translate('prt_diag_no_printers'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, color: cs.onSurfaceVariant)),
              ]),
            ),
          )
        else
          // Two columns on a desktop screen, one on a narrow till.
          LayoutBuilder(builder: (context, box) {
            const gap = 16.0;
            final cols = box.maxWidth >= 980 ? 2 : 1;
            final w = (box.maxWidth - gap * (cols - 1)) / cols;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final t in targets)
                  SizedBox(width: w, child: _printerCard(l, cs, t, healths[t.key]!)),
              ],
            );
          }),
        if (_queues != null) _systemQueues(l, cs, targets),
      ],
    );
  }

  Widget _summaryCard(
      AppLocalizations l, ColorScheme cs, int total, int bad, int unverified) {
    final checked = _checkedAt != null;
    final PrinterHealth h = !checked || total == 0
        ? PrinterHealth.unknown
        : bad > 0
            ? PrinterHealth.error
            : unverified > 0
                ? PrinterHealth.warning
                : PrinterHealth.ok;
    final title = !checked
        ? l.translate('prt_diag_never_checked')
        : bad > 0
            ? l.translate('prt_diag_some_bad').replaceAll('{count}', '$bad')
            : unverified > 0
                ? l.translate('pd_summary_unverified').replaceAll('{count}', '$unverified')
                : l.translate('pd_all_ok');
    final color = healthColor(h, cs);
    final status = Row(children: [
      Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          shape: BoxShape.circle,
        ),
        child: _running
            ? const Padding(
                padding: EdgeInsets.all(14),
                child: CircularProgressIndicator(strokeWidth: 3))
            : Icon(healthIcon(h), size: 34, color: color),
      ),
      const SizedBox(width: 16),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(
            checked
                ? '${l.translate('prt_diag_checked_at').replaceAll('{time}', _hms(_checkedAt!))}'
                    '  ·  ${l.translate('pd_summary_count').replaceAll('{count}', '$total')}'
                : l.translate('prt_diag_hint'),
            style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant),
          ),
        ]),
      ),
    ]);
    final actions = Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            setState(() => _auto = !_auto);
            _armTimer();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(l.translate('prt_diag_auto'),
                  style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
              const SizedBox(width: 8),
              Switch(
                value: _auto,
                onChanged: (v) {
                  setState(() => _auto = v);
                  _armTimer();
                },
              ),
            ]),
          ),
        ),
        FilledButton.icon(
          onPressed: _running ? null : () => _checkAll(),
          style: FilledButton.styleFrom(
              minimumSize: const Size(0, 56),
              padding: const EdgeInsets.symmetric(horizontal: 24),
              textStyle: Theme.of(context)
                  .textTheme
                  .labelLarge
                  ?.copyWith(fontSize: 16, fontWeight: FontWeight.w600)),
          icon: const Icon(Icons.refresh),
          label: Text(l.translate('prt_diag_check_all')),
        ),
      ],
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        // Side by side on a desktop, stacked on a phone.
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth >= 720
              ? Row(children: [
                  Expanded(child: status),
                  const SizedBox(width: 16),
                  actions,
                ])
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [status, const SizedBox(height: 12), actions],
                ),
        ),
      ),
    );
  }

  Widget _banner(ColorScheme cs, IconData icon, Color color, String text,
      {Widget? action}) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 15))),
          if (action != null) action,
        ]),
      ),
    );
  }

  Widget _alertBanner(AppLocalizations l, ColorScheme cs, PrintAlert a) {
    return _banner(
      cs,
      Icons.print_disabled,
      cs.error,
      '${l.translate('prt_diag_last_failure')} (${_hms(a.at)}) — ${a.reason}'
      '${a.count > 1 ? '  ·  ${l.translate('prt_diag_failure_count').replaceAll('{count}', '${a.count}')}' : ''}',
      action: TextButton(
        onPressed: () => ref.read(printingServiceProvider).clearPrintAlert(),
        child: Text(l.translate('prt_diag_dismiss')),
      ),
    );
  }

  Widget _checkPill(AppLocalizations l, ColorScheme cs, DiagCheck c) {
    final color = checkColor(c.state, cs);
    return Tooltip(
      message: c.fix == null || c.state == CheckState.pass
          ? ''
          : _fill(l.translate(c.fix!), c.args),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(checkIcon(c.state), size: 17, color: color),
          const SizedBox(width: 6),
          Text('${l.translate(c.title)}: ',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          Flexible(
            child: Text(checkValue(l, c),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: color)),
          ),
        ]),
      ),
    );
  }

  Widget _printerCard(AppLocalizations l, ColorScheme cs, PrinterDiagTarget t,
      PrinterHealth h) {
    final r = _results[t.key];
    final checks = printerChecks(t, r);
    final color = healthColor(h, cs);
    final stations = ref.watch(stationListProvider).valueOrNull ?? const [];
    final stationNames = [
      for (final id in t.stationIds)
        for (final s in stations)
          if (s.id == id) s.name
    ];
    // A chip that repeats the card's own title is noise.
    final roles = <String>[
      if (t.purposes.contains(PrinterPurpose.receipt) &&
          t.label != l.translate('diag_receipt_printer'))
        l.translate('diag_receipt_printer'),
      if (t.purposes.contains(PrinterPurpose.kds) &&
          t.label != l.translate('diag_kitchen_printer'))
        l.translate('diag_kitchen_printer'),
      if (stationNames.isNotEmpty)
        l.translate('prt_diag_stations').replaceAll('{list}', stationNames.join(', ')),
      if (t.purposes.isEmpty && stationNames.isEmpty && t.pooled != null)
        l.translate('printer_pool'),
    ];
    final busy = _busy.contains(t.key) || (_running && r == null);
    final printing = _printing.contains(t.key);
    final isNet = t.type == ConnectionType.NETWORK;
    final reachable = r?.network?.reachable ?? false;
    // The card shows only what is wrong; every check, passed or not, is in
    // the Diagnose window.
    final problems =
        checks.where((c) => c.state != CheckState.pass).toList();
    final firstFix = checks
        .where((c) => c.fix != null && (c.state == CheckState.fail || c.state == CheckState.warn))
        .firstOrNull;
    final verdict = switch (h) {
      PrinterHealth.ok => l.translate('pd_verdict_ok'),
      PrinterHealth.warning => l.translate('pd_verdict_warn'),
      PrinterHealth.error => l.translate('pd_verdict_error'),
      PrinterHealth.unknown => r == null
          ? l.translate(busy ? 'prt_diag_checking' : 'prt_diag_never_checked')
          : l.translate('pd_verdict_unknown'),
    };

    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
            color: h == PrinterHealth.unknown
                ? cs.outlineVariant
                : color.withValues(alpha: 0.6),
            width: h == PrinterHealth.unknown ? 1 : 2),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: busy
                    ? const Padding(
                        padding: EdgeInsets.all(13),
                        child: CircularProgressIndicator(strokeWidth: 2.5))
                    : Icon(healthIcon(h), size: 30, color: color),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.label,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 2),
                    Text(verdict,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: h == PrinterHealth.unknown
                                ? cs.onSurfaceVariant
                                : color)),
                    const SizedBox(height: 6),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_connectionIcon(t.type), size: 16, color: cs.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Flexible(
                        child: SelectableText(
                          _connectionLine(t),
                          style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                        ),
                      ),
                    ]),
                    if (roles.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 6, runSpacing: 4, children: [
                        for (final role in roles)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: cs.secondaryContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(role,
                                style: TextStyle(
                                    fontSize: 12, color: cs.onSecondaryContainer)),
                          ),
                      ]),
                    ],
                  ],
                ),
              ),
            ]),
            if (problems.isNotEmpty) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [for (final c in problems) _checkPill(l, cs, c)],
              ),
            ],
            if (firstFix != null) ...[
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.lightbulb_outline, size: 18, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_fill(l.translate(firstFix.fix!), firstFix.args),
                      style: const TextStyle(fontSize: 14, height: 1.3)),
                ),
              ]),
            ],
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilledButton.icon(
                onPressed: () => _openDiagnosis(t),
                style: FilledButton.styleFrom(
                    minimumSize: _buttonSize,
                    padding: const EdgeInsets.symmetric(horizontal: 18)),
                icon: const Icon(Icons.troubleshoot),
                label: Text(l.translate('pd_diagnose')),
              ),
              FilledButton.tonalIcon(
                onPressed: printing ? null : () => _testPrint(t),
                style: FilledButton.styleFrom(
                    minimumSize: _buttonSize,
                    padding: const EdgeInsets.symmetric(horizontal: 16)),
                icon: printing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.print),
                label: Text(l.translate('diag_test_print')),
              ),
              MenuAnchor(
                  builder: (context, menu, _) => IconButton.outlined(
                    constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    icon: const Icon(Icons.more_horiz),
                  ),
                  menuChildren: [
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.network_check),
                      style: MenuItemButton.styleFrom(minimumSize: const Size(220, 52)),
                      onPressed: busy ? null : () => _checkOne(t),
                      child: Text(l.translate(isNet ? 'prt_diag_ping' : 'prt_diag_check')),
                    ),
                    if (isNet) MenuItemButton(
                      leadingIcon: const Icon(Icons.receipt_long),
                      style: MenuItemButton.styleFrom(minimumSize: const Size(220, 52)),
                      onPressed: reachable ? () => _printAddress(t) : null,
                      child: Text(l.translate('diag_print_address')),
                    ),
                    if (isNet) MenuItemButton(
                      leadingIcon: const Icon(Icons.open_in_browser),
                      style: MenuItemButton.styleFrom(minimumSize: const Size(220, 52)),
                      onPressed: () => DiagnosticsService.openUrl('http://${t.host}/'),
                      child: Text(l.translate('diag_open_web')),
                    ),
                  ],
                ),
            ]),
          ],
        ),
      ),
    );
  }

  /// The OS queues the till does not print to by name: a USB printer set up
  /// under the wrong name shows up here, and so do stuck jobs.
  Widget _systemQueues(
      AppLocalizations l, ColorScheme cs, List<PrinterDiagTarget> targets) {
    final q = _queues!;
    final list = q.printers.where((p) => !p.isVirtual).toList();
    if (list.isEmpty) return const SizedBox.shrink();
    final used = {
      for (final t in targets) ...[
        t.address.trim().toLowerCase(),
        if (t.pooled != null) t.pooled!.name.trim().toLowerCase(),
      ]
    };
    final bad = list
        .where((p) => p.problems.isNotEmpty || p.jobs >= stuckJobs)
        .length;
    return Card(
      margin: const EdgeInsets.only(top: 20),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _queuesOpen = !_queuesOpen),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Icon(Icons.print_outlined, color: cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                        '${l.translate('prt_diag_system_queues')} (${list.length})',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                  ),
                  if (bad > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                          l.translate('pd_queues_problems')
                              .replaceAll('{count}', '$bad'),
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: cs.error)),
                    ),
                  Icon(_queuesOpen ? Icons.expand_less : Icons.expand_more),
                ]),
              ),
            ),
            if (_queuesOpen) ...[
            Text(l.translate('prt_diag_system_queues_hint'),
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            for (final p in list) _queueRow(l, cs, p, used.contains(p.name.trim().toLowerCase())),
            if (_hasSpooler) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: _buttonSize),
                  onPressed: () => _spoolerFix(DiagnosticsService.clearPrintQueues),
                  icon: const Icon(Icons.clear_all),
                  label: Text(l.translate('diag_clear_queues')),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: _buttonSize),
                  onPressed: () => _spoolerFix(DiagnosticsService.restartSpooler),
                  icon: const Icon(Icons.restart_alt),
                  label: Text(l.translate('diag_restart_spooler')),
                ),
              ]),
            ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _queueRow(AppLocalizations l, ColorScheme cs, OsPrinter p, bool used) {
    final problems = p.problems;
    final stuck = p.jobs >= stuckJobs;
    final state = problems.isNotEmpty
        ? CheckState.fail
        : stuck
            ? CheckState.warn
            : CheckState.pass;
    final color = checkColor(state, cs);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: used ? cs.primaryContainer.withValues(alpha: 0.25) : cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Icon(checkIcon(state), color: color),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name,
                style: TextStyle(
                    fontSize: 15, fontWeight: used ? FontWeight.bold : FontWeight.w500)),
            Text(
              [
                if (p.isTcpPort) '${p.hostAddress}:${p.hostPort}' else if (p.port.isNotEmpty) p.port,
                if (p.driver.isNotEmpty) p.driver,
                if (problems.isNotEmpty) problems.map(l.translate).join(', '),
              ].join('  ·  '),
              style: TextStyle(fontSize: 13, color: problems.isEmpty ? cs.onSurfaceVariant : cs.error),
            ),
          ]),
        ),
        const SizedBox(width: 12),
        Text(
          l.translate('diag_jobs').replaceAll('{count}', '${p.jobs}'),
          style: TextStyle(
              color: stuck ? cs.error : cs.onSurfaceVariant,
              fontWeight: stuck ? FontWeight.w600 : null),
        ),
      ]),
    );
  }
}

/// The full diagnostic of one printer, run step by step in front of the
/// user: every check with what it found and what to do about it.
class PrinterDiagnosisDialog extends StatefulWidget {
  final PrinterDiagTarget target;
  final Future<bool> Function() onTestPrint;
  final Future<void> Function()? onClearQueues;
  final Future<void> Function()? onRestartSpooler;

  const PrinterDiagnosisDialog({
    super.key,
    required this.target,
    required this.onTestPrint,
    this.onClearQueues,
    this.onRestartSpooler,
  });

  @override
  State<PrinterDiagnosisDialog> createState() => _PrinterDiagnosisDialogState();
}

class _PrinterDiagnosisDialogState extends State<PrinterDiagnosisDialog> {
  PrinterDiagResult? _result;
  String? _step;
  bool _running = false;
  bool? _testOk;
  bool _testing = false;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final run = ++_run;
    setState(() {
      _running = true;
      _result = null;
      _testOk = null;
    });
    try {
      final r = await probePrinter(
        widget.target,
        pings: 2,
        onStep: (s) {
          if (mounted && run == _run) setState(() => _step = s);
        },
        onProgress: (p) {
          if (mounted && run == _run) setState(() => _result = p);
        },
      );
      if (mounted && run == _run) setState(() => _result = r);
    } finally {
      if (mounted && run == _run) {
        setState(() {
          _running = false;
          _step = null;
        });
      }
    }
  }

  Future<void> _test() async {
    setState(() => _testing = true);
    final ok = await widget.onTestPrint();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testOk = ok;
    });
  }

  Future<void> _fix(Future<void> Function() run) async {
    final l = AppLocalizations.of(context)!;
    try {
      await run();
      SnackBarHelper.showToast(l.translate('success'), kind: ToastKind.success);
    } catch (e) {
      SnackBarHelper.showToast('$e', kind: ToastKind.error);
    }
    if (mounted) _start();
  }

  List<DiagCheck> get _checks => [
        ...printerChecks(widget.target, _result),
        if (_testOk != null)
          DiagCheck('test', 'pd_test_page', _testOk! ? CheckState.pass : CheckState.fail,
              [_testOk! ? 'pd_test_sent' : 'pd_test_failed'],
              fix: _testOk! ? null : 'pd_fix_test_failed'),
      ];

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final t = widget.target;
    final checks = _checks;
    final h = healthOf(checks);
    final problems = checks
        .where((c) => c.state == CheckState.fail || c.state == CheckState.warn)
        .length;
    final color = healthColor(_running ? PrinterHealth.unknown : h, cs);
    final title = _running
        ? l.translate('prt_diag_checking')
        : switch (h) {
            PrinterHealth.ok => l.translate('pd_done_ok'),
            PrinterHealth.unknown => l.translate('pd_verdict_unknown'),
            _ => l.translate('pd_done_bad').replaceAll('{count}', '$problems'),
          };
    final usbQueue = t.type == ConnectionType.USB && _result?.queuesKnown == true;
    final isNet = t.type == ConnectionType.NETWORK;

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 20),
              color: color.withValues(alpha: 0.08),
              child: Row(children: [
                SizedBox(
                  width: 52,
                  height: 52,
                  child: _running
                      ? const Padding(
                          padding: EdgeInsets.all(10),
                          child: CircularProgressIndicator(strokeWidth: 3))
                      : Icon(healthIcon(h), size: 44, color: color),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${l.translate('pd_full_diag')} — ${t.label}',
                        style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(title,
                        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 2),
                    Text(_connectionLine(t),
                        style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                  ]),
                ),
                IconButton(
                  iconSize: 28,
                  constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
                  onPressed: () => Navigator.of(context).pop(_result),
                  icon: const Icon(Icons.close),
                ),
              ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                children: [
                  for (final c in checks) _checkRow(l, cs, c),
                  if (_running && _step != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                      child: Row(children: [
                        const SizedBox(
                            width: 26,
                            height: 26,
                            child: CircularProgressIndicator(strokeWidth: 2.5)),
                        const SizedBox(width: 16),
                        Text(l.translate(_step!),
                            style: TextStyle(fontSize: 16, color: cs.onSurfaceVariant)),
                      ]),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  if (usbQueue && widget.onClearQueues != null)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                      onPressed: _running ? null : () => _fix(widget.onClearQueues!),
                      icon: const Icon(Icons.clear_all),
                      label: Text(l.translate('diag_clear_queues')),
                    ),
                  if (usbQueue && widget.onRestartSpooler != null)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                      onPressed: _running ? null : () => _fix(widget.onRestartSpooler!),
                      icon: const Icon(Icons.restart_alt),
                      label: Text(l.translate('diag_restart_spooler')),
                    ),
                  if (isNet)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                      onPressed: () => DiagnosticsService.openUrl('http://${t.host}/'),
                      icon: const Icon(Icons.open_in_browser),
                      label: Text(l.translate('diag_open_web')),
                    ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                    onPressed: _running
                        ? null
                        : () {
                            Clipboard.setData(ClipboardData(
                                text: printerReport(l, t, checks, at: _result?.at)));
                            SnackBarHelper.showToast(l.translate('pd_report_copied'),
                                kind: ToastKind.success);
                          },
                    icon: const Icon(Icons.copy),
                    label: Text(l.translate('pd_copy_report')),
                  ),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                    onPressed: _testing || _running ? null : _test,
                    icon: _testing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.print),
                    label: Text(l.translate('diag_test_print')),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                    onPressed: _running ? null : _start,
                    icon: const Icon(Icons.replay),
                    label: Text(l.translate('pd_run_again')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _checkRow(AppLocalizations l, ColorScheme cs, DiagCheck c) {
    final color = checkColor(c.state, cs);
    final showFix =
        c.fix != null && c.state != CheckState.pass;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: c.state == CheckState.pass || c.state == CheckState.info
                ? cs.outlineVariant
                : color.withValues(alpha: 0.5)),
        color: c.state == CheckState.fail || c.state == CheckState.warn
            ? color.withValues(alpha: 0.06)
            : null,
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(checkIcon(c.state), size: 28, color: color),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.translate(c.title),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(width: 16),
              Expanded(
                child: Text(checkValue(l, c),
                    textAlign: TextAlign.end,
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600, color: color)),
              ),
            ]),
            if (showFix) ...[
              const SizedBox(height: 6),
              Text(_fill(l.translate(c.fix!), c.args),
                  style: TextStyle(fontSize: 14, height: 1.35, color: cs.onSurface)),
            ],
          ]),
        ),
      ]),
    );
  }
}
