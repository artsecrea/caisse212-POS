import 'dart:io';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/utils/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_thermal_printer/utils/printer.dart';
import 'package:caisse212/presentation/widgets/printer_diagnostics_tab.dart';
import 'package:caisse212/services/diagnostics_service.dart';
import 'package:caisse212/services/printing_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final width in [420.0, 1280.0]) {
    testWidgets('the tab lays out at ${width.toInt()} px', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final service = PrintingService();
      await service.saveConfig(
          prefs,
          const PrinterConfig(
            receiptPrinterAddress: '127.0.0.1:1',
            receiptPrinterName: 'Comptoir',
            receiptConnectionType: ConnectionType.NETWORK,
            kdsPrinterAddress: 'POS-80 USB',
            kdsPrinterName: 'POS-80 USB',
            kdsConnectionType: ConnectionType.USB,
          ));
      addTearDown(() => service.saveConfig(prefs, const PrinterConfig()));

      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(db),
          printingServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: [Locale('fr')],
          locale: Locale('fr'),
          home: Scaffold(
            body: SingleChildScrollView(child: PrinterDiagnosticsTab()),
          ),
        ),
      ));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Imprimante ticket'), findsWidgets);
      expect(find.text('Imprimante cuisine'), findsWidgets);
      expect(find.text('Tout vérifier'), findsOneWidget);
      // One main action and the test page per card; the rest is in its menu.
      expect(find.text('Diagnostiquer'), findsNWidgets(2));
      expect(find.text('Ping'), findsNothing);
      expect(find.byIcon(Icons.more_horiz), findsNWidgets(2));
      await tester.tap(find.byIcon(Icons.more_horiz).first);
      await tester.pump();
      expect(find.text('Ping'), findsOneWidget); // network card's menu
      expect(tester.takeException(), isNull);
      await tester.tapAt(Offset.zero);
      await tester.pump();

      // Unmount so the auto-refresh timer is cancelled, then let the probes'
      // own connect / ping timeouts run out.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });
  }

  const pool = [
    NamedPrinter(
        id: 'a',
        label: 'Grill',
        address: '192.168.1.50:9100',
        name: 'Grill',
        connectionType: ConnectionType.NETWORK),
    NamedPrinter(
        id: 'b',
        label: 'Bar',
        address: '192.168.1.60:9100',
        name: 'Bar',
        connectionType: ConnectionType.NETWORK),
  ];

  List<PrinterDiagTarget> build(PrinterConfig c,
          [Map<int, List<String>> assignments = const {}]) =>
      buildPrinterTargets(c, pool, assignments,
          receiptLabel: 'Receipt', kitchenLabel: 'Kitchen');

  group('buildPrinterTargets', () {
    test('one row per physical printer, carrying every role', () {
      final t = build(
        const PrinterConfig(
          receiptPrinterAddress: '192.168.1.50:9100',
          receiptPrinterName: 'R',
          receiptConnectionType: ConnectionType.NETWORK,
          kdsPrinterAddress: '192.168.1.50:9100',
          kdsPrinterName: 'K',
          kdsConnectionType: ConnectionType.NETWORK,
        ),
        {
          1: ['a'],
          2: ['a', 'b'],
        },
      );
      expect(t, hasLength(2));
      final first = t.firstWhere((x) => x.host == '192.168.1.50');
      expect(first.label, 'Receipt');
      expect(first.purposes,
          {PrinterPurpose.receipt, PrinterPurpose.kds});
      expect(first.pooled?.id, 'a');
      expect(first.stationIds, [1, 2]);
      final bar = t.firstWhere((x) => x.host == '192.168.1.60');
      expect(bar.purposes, isEmpty);
      expect(bar.stationIds, [2]);
    });

    test('kitchen printer is left out while kitchen printing is off', () {
      final t = build(const PrinterConfig(
        kdsEnabled: false,
        kdsPrinterAddress: '10.0.0.9',
        kdsConnectionType: ConnectionType.NETWORK,
      ));
      expect(t.any((x) => x.purposes.contains(PrinterPurpose.kds)), isFalse);
    });

    test('a USB printer is keyed by its name when it has no address', () {
      final t = buildPrinterTargets(
        const PrinterConfig(
          receiptPrinterName: 'POS-80',
          receiptConnectionType: ConnectionType.USB,
        ),
        const [],
        const {},
        receiptLabel: 'Receipt',
        kitchenLabel: 'Kitchen',
      );
      expect(t.single.address, 'POS-80');
    });

    test('port defaults to 9100', () {
      final t = PrinterDiagTarget(
          label: 'x', address: '10.0.0.5', type: ConnectionType.NETWORK);
      expect(t.port, 9100);
      expect(t.host, '10.0.0.5');
    });
  });

  group('printerHealth', () {
    final at = DateTime(2026, 12, 14);
    final netT = PrinterDiagTarget(
        label: 'Comptoir', address: '192.168.1.50:9100', type: ConnectionType.NETWORK);
    final usbT = PrinterDiagTarget(
        label: 'Cuisine', address: 'POS-80', type: ConnectionType.USB);
    PrinterDiagResult net(NetworkPrinterStatus n, {PingStats? ping}) =>
        PrinterDiagResult(network: n, ping: ping, at: at);
    const answered = PingStats(sent: 2, times: [2, 3]);
    const silent = PingStats(sent: 2, times: []);

    test('network', () {
      expect(printerHealth(netT, null), PrinterHealth.unknown);
      expect(
          printerHealth(netT, net(const NetworkPrinterStatus(reachable: true, latencyMs: 3))),
          PrinterHealth.ok);
      expect(
          printerHealth(
              netT, net(const NetworkPrinterStatus(reachable: false, latencyMs: null))),
          PrinterHealth.error);
      expect(
          printerHealth(
              netT,
              net(const NetworkPrinterStatus(
                  reachable: true,
                  latencyMs: 3,
                  statusKnown: true,
                  paperKnown: true,
                  paperLow: true))),
          PrinterHealth.warning);
      expect(
          printerHealth(
              netT,
              net(const NetworkPrinterStatus(
                  reachable: true, latencyMs: 3, statusKnown: true, paperOut: true))),
          PrinterHealth.error);
      expect(
          printerHealth(
              netT,
              net(const NetworkPrinterStatus(
                  reachable: true, latencyMs: 3, statusKnown: true, coverOpen: true))),
          PrinterHealth.error);
    });

    test('ping and port are reported separately', () {
      // Answers ping, refuses the print port: still will not print.
      var checks = printerChecks(
          netT,
          net(const NetworkPrinterStatus(reachable: false, latencyMs: null),
              ping: answered));
      expect(checks.map((c) => c.id), ['ping', 'port']);
      expect(checks[0].state, CheckState.pass);
      expect(checks[1].state, CheckState.fail);
      expect(checks[1].fix, 'pd_fix_port_closed');
      expect(healthOf(checks), PrinterHealth.error);

      // Ignores ping but the port answers: prints fine.
      checks = printerChecks(
          netT,
          net(const NetworkPrinterStatus(reachable: true, latencyMs: 4),
              ping: silent));
      expect(checks.first.state, CheckState.info);
      expect(healthOf(checks), PrinterHealth.ok);

      // Nothing at all.
      checks = printerChecks(
          netT,
          net(const NetworkPrinterStatus(reachable: false, latencyMs: null),
              ping: silent));
      expect(checks.every((c) => c.state == CheckState.fail), isTrue);
      expect(checks.last.fix, 'pd_fix_no_reply');

      // Lossy line.
      checks = printerChecks(
          netT,
          net(const NetworkPrinterStatus(reachable: true, latencyMs: 4),
              ping: const PingStats(sent: 4, times: [3, 4])));
      expect(checks.first.state, CheckState.warn);
      expect(checks.first.args['loss'], '50');
    });

    test('usb', () {
      const fine = OsPrinter(
          name: 'POS-80', port: 'USB001', jobs: 0, statusFlags: 0, driver: '');
      const stuck = OsPrinter(
          name: 'POS-80', port: 'USB001', jobs: 5, statusFlags: 0, driver: '');
      expect(
          printerHealth(usbT, PrinterDiagResult(queue: fine, queuesKnown: true, at: at)),
          PrinterHealth.ok);
      expect(
          printerHealth(usbT, PrinterDiagResult(queue: stuck, queuesKnown: true, at: at)),
          PrinterHealth.warning);
      expect(printerHealth(usbT, PrinterDiagResult(queuesKnown: true, at: at)),
          PrinterHealth.error);
      expect(
          printerChecks(usbT, PrinterDiagResult(queuesKnown: true, at: at)).last.fix,
          'pd_fix_queue_missing');
      // No spooler to ask: unknown, never a false alarm and never a false OK.
      expect(printerHealth(usbT, PrinterDiagResult(at: at)), PrinterHealth.unknown);
    });

    test('an unplugged USB printer is not OK even though Windows says Normal', () {
      // Seen on a real till: PrinterStatus 0 (Normal), 65 jobs queued, the
      // printer unplugged. Only WorkOffline and the USB port said so.
      const unplugged = OsPrinter(
          name: 'POS-80',
          port: 'USB002',
          jobs: 65,
          statusFlags: 0,
          driver: '',
          workOffline: true,
          usbPresent: false);
      final r = PrinterDiagResult(
          queue: unplugged, queuesKnown: true, spoolerRunning: true, at: at);
      final checks = printerChecks(usbT, r);
      expect(printerHealth(usbT, r), PrinterHealth.error);
      expect(checks.firstWhere((c) => c.id == 'usb').state, CheckState.fail);
      expect(checks.firstWhere((c) => c.id == 'jobs').state, CheckState.warn);
      // Not reported twice as "offline" on top of "unplugged".
      expect(unplugged.problems, ['diag_usb_unplugged']);

      // Offline by Windows alone (no USB port information).
      const offline = OsPrinter(
          name: 'POS-80', port: 'ESDPRT001', jobs: 0, statusFlags: 0, driver: '',
          workOffline: true);
      expect(offline.problems, ['diag_printer_offline']);
    });

    test('a Windows queue on a TCP/IP port is pinged and probed too', () {
      const tcp = OsPrinter(
          name: 'POS-80',
          port: 'IP_192.168.1.70',
          jobs: 0,
          statusFlags: 0,
          driver: '',
          hostAddress: '192.168.1.70',
          hostPort: 9100);
      final r = PrinterDiagResult(
          queue: tcp,
          queuesKnown: true,
          ping: silent,
          network: const NetworkPrinterStatus(reachable: false, latencyMs: null),
          at: at);
      final checks = printerChecks(usbT, r);
      expect(checks.map((c) => c.id), containsAll(['queue', 'windows', 'ping', 'port']));
      expect(printerHealth(usbT, r), PrinterHealth.error);
    });
  });

  group('ESC/POS status', () {
    test('status bytes are recognised', () {
      expect(DiagnosticsService.isEscPosStatusByte(0x12), isTrue);
      expect(DiagnosticsService.isEscPosStatusByte(0x1A), isTrue);
      expect(DiagnosticsService.isEscPosStatusByte(0x00), isFalse);
      expect(DiagnosticsService.isEscPosStatusByte(0xFF), isFalse);
    });

    test('decodes every DLE EOT answer', () {
      final ok = DiagnosticsService.networkStatusFromEscPos(
          5, {1: 0x12, 2: 0x12, 3: 0x12, 4: 0x12});
      expect(ok.statusKnown && ok.paperKnown, isTrue);
      expect(ok.blocking, isFalse);
      expect(networkPrinterProblems(ok), isEmpty);

      final bad = DiagnosticsService.networkStatusFromEscPos(
          5, {1: 0x1A, 2: 0x16, 3: 0x1A, 4: 0x72});
      expect(bad.offline, isTrue);
      expect(bad.coverOpen, isTrue);
      expect(bad.cutterError, isTrue);
      expect(bad.paperOut, isTrue);
      expect(networkPrinterProblems(bad),
          ['diag_door_open', 'diag_paper_out', 'diag_cutter_error']);

      final low = DiagnosticsService.networkStatusFromEscPos(5, {1: 0x12, 4: 0x1E});
      expect(low.paperLow, isTrue);
      expect(low.paperOut, isFalse);

      final silentPrinter = DiagnosticsService.networkStatusFromEscPos(5, {});
      expect(silentPrinter.reachable, isTrue);
      expect(silentPrinter.statusKnown, isFalse);
    });

    Future<ServerSocket> fakePrinter(Map<int, int> answers) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((client) {
        final buf = <int>[];
        client.listen((data) {
          buf.addAll(data);
          while (buf.length >= 3) {
            final n = buf[2];
            buf.removeRange(0, 3);
            final a = answers[n];
            if (a != null) client.add([a]);
          }
        }, onError: (_) {}, cancelOnError: true);
      });
      return server;
    }

    test('probe asks one question at a time over a real socket', () async {
      final server = await fakePrinter({1: 0x12, 2: 0x16, 3: 0x12, 4: 0x12});
      addTearDown(server.close);
      final s = await DiagnosticsService.probeNetworkPrinter('127.0.0.1:${server.port}');
      expect(s.reachable, isTrue);
      expect(s.statusKnown, isTrue);
      expect(s.coverOpen, isTrue);
      expect(s.paperOut, isFalse);
    });

    test('a printer that ignores the query is reachable with no status', () async {
      final server = await fakePrinter({});
      addTearDown(server.close);
      final s = await DiagnosticsService.probeNetworkPrinter('127.0.0.1:${server.port}');
      expect(s.reachable, isTrue);
      expect(s.statusKnown, isFalse);
    });

    test('a closed port is unreachable', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final s = await DiagnosticsService.probeNetworkPrinter('127.0.0.1:$port');
      expect(s.reachable, isFalse);
    });

    test('ping loss is counted', () {
      const p = PingStats(sent: 4, times: [1, 3]);
      expect(p.received, 2);
      expect(p.lossPercent, 50);
      expect(p.avgMs, 2);
      expect(const PingStats(sent: 3, times: []).answered, isFalse);
    });
  });
}
