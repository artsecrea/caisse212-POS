import 'dart:async';

import 'package:flutter_thermal_printer/utils/printer.dart';

export 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
export 'package:flutter_thermal_printer/network/network_printer.dart';
export 'package:flutter_thermal_printer/utils/ble_config.dart';
export 'package:universal_ble/universal_ble.dart';

/// Browser stand-in for the package's printer manager: a browser can reach no
/// USB, Bluetooth or raw-socket printer, so scans find nothing and every
/// connect fails. The web demo shows tickets on screen instead.
class FlutterThermalPrinter {
  FlutterThermalPrinter._();
  static final FlutterThermalPrinter instance = FlutterThermalPrinter._();

  final _devices = StreamController<List<Printer>>.broadcast();

  Stream<List<Printer>> get devicesStream => _devices.stream;

  Future<bool> connect(Printer device,
          {Duration? connectionStabilizationDelay}) async =>
      false;

  Future<void> disconnect(Printer device) async {}

  Future<void> printData(Printer device, List<int> bytes,
      {bool longData = false, int? chunkSize}) async {}

  Future<void> getPrinters({
    Duration refreshDuration = const Duration(seconds: 2),
    List<ConnectionType> connectionTypes = const [
      ConnectionType.USB,
      ConnectionType.BLE,
    ],
    bool androidUsesFineLocation = false,
  }) async {
    _devices.add(const []);
  }

  Future<void> stopScan() async {}
}
