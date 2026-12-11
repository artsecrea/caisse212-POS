import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/services/barcode_scanner_service.dart';

void main() {
  final service = BarcodeScannerService();
  late List<String> scans;
  late TextEditingController field;
  var clock = Duration.zero;

  setUp(() {
    service.initialize(FocusNode());
    scans = [];
    field = TextEditingController();
    clock = const Duration(seconds: 100);
  });

  /// Types [text] key by key, [gap] apart, the way the field would receive
  /// it when the service leaves the key alone. Returns the results.
  List<KeyEventResult> type(String text, Duration gap) {
    final out = <KeyEventResult>[];
    for (final ch in text.split('')) {
      clock += gap;
      final r = service.handleKeyEvent(
          KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.keyA,
            logicalKey: LogicalKeyboardKey.keyA,
            character: ch,
            timeStamp: clock,
          ),
          field: field);
      if (r == KeyEventResult.ignored) field.text += ch;
      out.add(r);
    }
    return out;
  }

  KeyEventResult enter(Duration gap) {
    clock += gap;
    return service.handleKeyEvent(
        KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.enter,
          logicalKey: LogicalKeyboardKey.enter,
          timeStamp: clock,
        ),
        field: field);
  }

  test('a person typing in a field: every key reaches it, nothing scanned',
      () async {
    final sub = service.barcodeStream.listen(scans.add);
    addTearDown(sub.cancel);
    final results = type('pizza', const Duration(milliseconds: 150));
    expect(results.every((r) => r == KeyEventResult.ignored), isTrue);
    expect(enter(const Duration(milliseconds: 200)), KeyEventResult.ignored);
    await Future<void>.delayed(Duration.zero);
    expect(field.text, 'pizza');
    expect(scans, isEmpty);
  });

  test('a scan into the field is caught and taken back out of it', () async {
    final sub = service.barcodeStream.listen(scans.add);
    addTearDown(sub.cancel);
    type('piz', const Duration(milliseconds: 150));
    clock += const Duration(milliseconds: 500); // the scan starts later
    type('6111234567890', const Duration(milliseconds: 8));
    expect(enter(const Duration(milliseconds: 8)), KeyEventResult.handled);
    await Future<void>.delayed(Duration.zero);
    expect(scans, ['6111234567890']);
    expect(field.text, 'piz', reason: 'what the person typed stays');
  });

  test('a fast pair of keys then Enter is still a person', () async {
    final sub = service.barcodeStream.listen(scans.add);
    addTearDown(sub.cancel);
    type('ok', const Duration(milliseconds: 10));
    expect(enter(const Duration(milliseconds: 10)), KeyEventResult.ignored);
    await Future<void>.delayed(Duration.zero);
    expect(scans, isEmpty);
  });

  testWidgets('the focused text field is found from the focus', (t) async {
    final controller = TextEditingController();
    final node = FocusNode();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: TextField(controller: controller, focusNode: node)),
    ));
    node.requestFocus();
    await t.pump();
    final found = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>()
        ?.widget
        .controller;
    expect(found, same(controller));
  });
}
