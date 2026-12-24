import 'dart:async';

import 'package:flutter/material.dart';

import '../services/printing_service.dart';
import '../utils/app_localizations.dart';
import '../utils/escpos_text.dart';

/// The web demo's printer: each job the till would send to a printer is read
/// back to text ([escPosToText], the same decoder report exports use) and
/// shown on a paper-like card. Jobs that arrive together (a receipt and its
/// kitchen ticket) open in one dialog.
class DemoTicketPreview {
  DemoTicketPreview._(this._navigatorKey);

  static DemoTicketPreview? _instance;

  final GlobalKey<NavigatorState> _navigatorKey;
  final _pending = <(PrinterPurpose, String)>[];
  Timer? _flush;
  bool _showing = false;

  /// Routes every print job of [PrintingService] to the screen.
  static void install(GlobalKey<NavigatorState> navigatorKey) {
    final preview = _instance ??= DemoTicketPreview._(navigatorKey);
    PrintingService().screenSink = preview._add;
  }

  void _add(PrinterPurpose purpose, List<int> bytes) {
    // Empty sends are reachability probes, not tickets.
    if (bytes.isEmpty) return;
    final text = escPosToText(bytes).trimRight();
    if (text.trim().isEmpty) return;
    _pending.add((purpose, text));
    _flush?.cancel();
    _flush = Timer(const Duration(milliseconds: 500), _show);
  }

  Future<void> _show() async {
    final ctx = _navigatorKey.currentContext;
    if (ctx == null || _pending.isEmpty) return;
    if (_showing) {
      // A dialog is up: show the new jobs once it closes.
      _flush = Timer(const Duration(milliseconds: 500), _show);
      return;
    }
    final jobs = List.of(_pending);
    _pending.clear();
    _showing = true;
    try {
      await showDialog<void>(
        context: ctx,
        builder: (_) => _TicketDialog(jobs: jobs),
      );
    } finally {
      _showing = false;
    }
  }
}

class _TicketDialog extends StatelessWidget {
  const _TicketDialog({required this.jobs});

  final List<(PrinterPurpose, String)> jobs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        // Sized to the tickets, not the screen: one 48-column roll is about
        // 420 px wide.
        constraints: BoxConstraints(
          maxHeight: size.height * 0.85,
          maxWidth: jobs.length * (_Paper.width + 12) + 40,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.receipt_long, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(l10n.translate('web_demo_ticket_title'),
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(l10n.translate('web_demo_printer_note'),
                  style: TextStyle(
                      fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (purpose, text) in jobs)
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: _Paper(purpose: purpose, text: text),
                        ),
                    ],
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.translate('close')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Paper extends StatelessWidget {
  const _Paper({required this.purpose, required this.text});

  static const double width = 420;

  final PrinterPurpose purpose;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final label = purpose == PrinterPurpose.receipt
        ? l10n.translate('receipt_printer')
        : l10n.translate('kds_printer');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant)),
        const SizedBox(height: 6),
        Flexible(
          child: Container(
            width: width,
            color: scheme.surfaceContainerLowest,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: SingleChildScrollView(
              child: SelectableText(
                text,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.25,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
