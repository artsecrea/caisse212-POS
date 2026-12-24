import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// The print spooler and its queues, read straight from Windows: the printer
/// list from winspool and the port details from the registry. Takes
/// milliseconds; the PowerShell script it replaces (Get-CimInstance,
/// Get-PrinterPort, Get-Printer) took 4 to 15 seconds before the first ping
/// could even start.
///
/// Returns plain maps so it can run on a background isolate; the keys match
/// the old script's JSON, so [DiagnosticsService] parses both the same way.
/// Throws when Windows refuses, so the caller can fall back to the script.
Map<String, Object?> readWindowsPrinterQueues() {
  final spooler = _spoolerState();
  final tcp = <String, (String, int)>{};
  final usb = _usbPortsLinked();
  final printers = <Map<String, Object?>>[];

  if (spooler != false) {
    using((arena) {
      const flags = PRINTER_ENUM_LOCAL | PRINTER_ENUM_CONNECTIONS;
      final needed = arena<Uint32>();
      final count = arena<Uint32>();
      EnumPrinters(flags, nullptr, 2, nullptr, 0, needed, count);
      if (needed.value == 0) return;
      final buffer = arena<Uint8>(needed.value);
      if (EnumPrinters(flags, nullptr, 2, buffer, needed.value, needed, count) ==
          0) {
        throw WindowsException(GetLastError());
      }
      final info = buffer.cast<PRINTER_INFO_2>();
      for (var i = 0; i < count.value; i++) {
        final p = info[i];
        final port = _str(p.pPortName);
        final host = tcp.putIfAbsent(port, () => _tcpPort(port));
        printers.add({
          'name': _str(p.pPrinterName),
          'status': p.Status,
          'port': port,
          'jobs': p.cJobs,
          'driver': _str(p.pDriverName),
          'workOffline': p.Attributes & _printerAttributeWorkOffline != 0,
          'host': host.$1,
          'hostPort': host.$2,
          'usbPresent': usb[port],
        });
      }
    });
  }

  return {
    'spooler': switch (spooler) {
      true => 'Running',
      false => 'Stopped',
      null => '',
    },
    'printers': printers,
  };
}

const _printerAttributeWorkOffline = 0x400;
const _keyRead = 0x20019;
const _tcpPorts =
    r'SYSTEM\CurrentControlSet\Control\Print\Monitors\Standard TCP/IP Port\Ports';
const _usbPrintClass = r'SYSTEM\CurrentControlSet\Control\DeviceClasses'
    r'\{28d78fad-5a12-11d1-ae5b-0000f803a8c2}';

String _str(Pointer<Utf16> p) => p == nullptr ? '' : p.toDartString();

/// True running, false installed but stopped, null when it cannot be asked.
bool? _spoolerState() {
  final scm = OpenSCManager(nullptr, nullptr, SC_MANAGER_CONNECT);
  if (scm == 0) return null;
  try {
    return using((arena) {
      final svc =
          OpenService(scm, 'Spooler'.toNativeUtf16(allocator: arena), SERVICE_QUERY_STATUS);
      if (svc == 0) return null;
      try {
        final status = arena<SERVICE_STATUS>();
        if (QueryServiceStatus(svc, status) == 0) return null;
        return status.ref.dwCurrentState == SERVICE_RUNNING;
      } finally {
        CloseServiceHandle(svc);
      }
    });
  } finally {
    CloseServiceHandle(scm);
  }
}

/// IP (or host name) and port behind a Standard TCP/IP port; empty when the
/// port is anything else (USB, WSD, file…).
(String, int) _tcpPort(String port) {
  if (port.isEmpty || port.contains(',')) return ('', 0);
  final key = '$_tcpPorts\\$port';
  final host = _regString(key, 'HostName');
  final ip = host.isNotEmpty ? host : _regString(key, 'IPAddress');
  if (ip.isEmpty) return ('', 0);
  return (ip, _regDword(key, 'PortNumber') ?? 0);
}

/// USBnnn port → whether its device is plugged in and on (`Control\Linked`).
/// Windows keeps an unplugged USB printer's queue at status Normal, so this is
/// the only honest answer.
Map<String, bool> _usbPortsLinked() {
  final out = <String, bool>{};
  for (final sub in _subKeys(_usbPrintClass)) {
    final base = '$_usbPrintClass\\$sub\\#';
    final name = _regString('$base\\Device Parameters', 'Base Name');
    final number = _regDword('$base\\Device Parameters', 'Port Number');
    if (name.isEmpty || number == null) continue;
    out['$name${number.toString().padLeft(3, '0')}'] =
        _regDword('$base\\Control', 'Linked') == 1;
  }
  return out;
}

List<String> _subKeys(String path) => using((arena) {
      final hKey = arena<IntPtr>();
      if (RegOpenKeyEx(HKEY_LOCAL_MACHINE, path.toNativeUtf16(allocator: arena), 0,
              _keyRead, hKey) !=
          ERROR_SUCCESS) {
        return const <String>[];
      }
      final names = <String>[];
      try {
        const max = 512;
        final name = arena<Uint16>(max).cast<Utf16>();
        final len = arena<Uint32>();
        for (var i = 0;; i++) {
          len.value = max;
          final r = RegEnumKeyEx(
              hKey.value, i, name, len, nullptr, nullptr, nullptr, nullptr);
          if (r != ERROR_SUCCESS) break;
          names.add(name.toDartString(length: len.value));
        }
      } finally {
        RegCloseKey(hKey.value);
      }
      return names;
    });

String _regString(String path, String value) => using((arena) {
      final sub = path.toNativeUtf16(allocator: arena);
      final val = value.toNativeUtf16(allocator: arena);
      final size = arena<Uint32>();
      if (RegGetValue(HKEY_LOCAL_MACHINE, sub, val, RRF_RT_REG_SZ, nullptr,
                  nullptr, size) !=
              ERROR_SUCCESS ||
          size.value < 2) {
        return '';
      }
      final data = arena<Uint8>(size.value);
      if (RegGetValue(HKEY_LOCAL_MACHINE, sub, val, RRF_RT_REG_SZ, nullptr, data,
              size) !=
          ERROR_SUCCESS) {
        return '';
      }
      return data.cast<Utf16>().toDartString().trim();
    });

int? _regDword(String path, String value) => using((arena) {
      final data = arena<Uint32>();
      final size = arena<Uint32>()..value = 4;
      final r = RegGetValue(
          HKEY_LOCAL_MACHINE,
          path.toNativeUtf16(allocator: arena),
          value.toNativeUtf16(allocator: arena),
          RRF_RT_REG_DWORD,
          nullptr,
          data,
          size);
      return r == ERROR_SUCCESS ? data.value : null;
    });
