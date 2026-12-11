// filepath: /home/artecrea/StudioProjects/posecrea/lib/services/barcode_scanner_service.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Service to handle barcode scanner input from USB/Wireless barcode scanners
/// These scanners act as keyboard input devices
class BarcodeScannerService {
  static final BarcodeScannerService _instance = BarcodeScannerService._internal();
  factory BarcodeScannerService() => _instance;
  BarcodeScannerService._internal();

  final _barcodeController = StreamController<String>.broadcast();
  Stream<String> get barcodeStream => _barcodeController.stream;

  final StringBuffer _buffer = StringBuffer();
  Timer? _debounceTimer;
  final Duration _scanTimeout = const Duration(milliseconds: 100);

  bool _isEnabled = false;
  FocusNode? _focusNode;

  /// Initialize the barcode scanner listener
  void initialize(FocusNode focusNode) {
    _focusNode = focusNode;
    _isEnabled = true;
    debugPrint('BarcodeScannerService: Initialized');
  }

  /// Gap under which two keys are a scanner's, not a person's. Scanners and
  /// badge readers type a character every few milliseconds; a fast typist
  /// still needs 60 ms or more.
  static const Duration scannerKeyGap = Duration(milliseconds: 40);

  /// Shortest burst taken for a scan while a text field has the cursor.
  static const int minFieldScanLength = 4;

  /// The fast burst typed into a focused text field so far, and when its last
  /// key came.
  final StringBuffer _fieldBurst = StringBuffer();
  Duration? _fieldBurstLastKey;

  /// Handle raw keyboard events.
  ///
  /// [field] is the controller of the text field holding the cursor, if any.
  /// Then the keys are left to the field — a handled key never reaches it on
  /// desktop, which is how the product search stopped taking a physical
  /// keyboard. A scan is still caught: a burst of at least
  /// [minFieldScanLength] keys, each within [scannerKeyGap] of the previous
  /// one, ending in Enter. It is emitted as a barcode and taken back out of
  /// the field.
  KeyEventResult handleKeyEvent(KeyEvent event, {TextEditingController? field}) {
    if (!_isEnabled) return KeyEventResult.ignored;
    if (field != null) return _handleFieldKey(event, field);

    if (event is KeyDownEvent) {
      final character = event.character;

      // Enter key indicates end of barcode scan
      if (event.logicalKey == LogicalKeyboardKey.enter) {
        _processScan();
        return KeyEventResult.handled;
      }

      // Add character to buffer
      if (character != null && character.isNotEmpty) {
        _buffer.write(character);

        // Reset debounce timer
        _debounceTimer?.cancel();
        _debounceTimer = Timer(_scanTimeout, _processScan);

        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleFieldKey(KeyEvent event, TextEditingController field) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final last = _fieldBurstLastKey;
    final fast = last != null && event.timeStamp - last <= scannerKeyGap;
    _fieldBurstLastKey = event.timeStamp;

    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final burst = _fieldBurst.toString();
      _fieldBurst.clear();
      _fieldBurstLastKey = null;
      if (!fast || burst.length < minFieldScanLength) {
        return KeyEventResult.ignored; // a person pressing Enter
      }
      // The burst landed in the field as it was typed: take it back out.
      final text = field.text;
      if (text.endsWith(burst)) {
        final rest = text.substring(0, text.length - burst.length);
        field.value = TextEditingValue(
          text: rest,
          selection: TextSelection.collapsed(offset: rest.length),
        );
      }
      final code = burst.trim();
      if (code.isNotEmpty) {
        debugPrint('BarcodeScannerService: Scanned into a field: $code');
        _barcodeController.add(code);
      }
      return KeyEventResult.handled; // the field doesn't submit the scan
    }

    final character = event.character;
    if (character == null || character.isEmpty) return KeyEventResult.ignored;
    // A slow key starts a new burst: the person typed it, a scan may follow.
    if (!fast) _fieldBurst.clear();
    _fieldBurst.write(character);
    return KeyEventResult.ignored;
  }

  /// Process the scanned barcode
  void _processScan() {
    _debounceTimer?.cancel();

    if (_buffer.isNotEmpty) {
      final barcode = _buffer.toString().trim();
      _buffer.clear();

      if (barcode.isNotEmpty) {
        debugPrint('BarcodeScannerService: Scanned barcode: $barcode');
        _barcodeController.add(barcode);
      }
    }
  }

  /// Enable barcode scanning
  void enable() {
    _isEnabled = true;
    _focusNode?.requestFocus();
    debugPrint('BarcodeScannerService: Enabled');
  }

  /// Disable barcode scanning
  void disable() {
    _isEnabled = false;
    _buffer.clear();
    _debounceTimer?.cancel();
    debugPrint('BarcodeScannerService: Disabled');
  }

  /// Dispose resources
  void dispose() {
    _debounceTimer?.cancel();
    _barcodeController.close();
    _buffer.clear();
  }
}

