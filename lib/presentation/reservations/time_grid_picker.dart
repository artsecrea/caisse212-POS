import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../utils/app_localizations.dart';
import 'reservation_actions.dart';

/// A time picker made for fingers: every bookable time of the day as a big
/// button, one row per hour, opened on the current choice. Replaces the
/// clock dial, which is built for a phone held in one hand.
Future<DateTime?> showTimeGridPicker(
  BuildContext context, {
  required DateTime initial,
  int stepMinutes = 15,
  int firstHour = 7,
  int lastHour = 22,
  String? title,
}) {
  return showDialog<DateTime>(
    context: context,
    builder: (_) => _TimeGridDialog(
      initial: initial,
      step: stepMinutes <= 0 || stepMinutes > 60 ? 15 : stepMinutes,
      firstHour: math.min(firstHour, initial.hour),
      lastHour: math.max(lastHour, initial.hour + 1).clamp(1, 24),
      title: title,
    ),
  );
}

class _TimeGridDialog extends StatefulWidget {
  final DateTime initial;
  final int step;
  final int firstHour;
  final int lastHour;
  final String? title;
  const _TimeGridDialog({
    required this.initial,
    required this.step,
    required this.firstHour,
    required this.lastHour,
    this.title,
  });

  @override
  State<_TimeGridDialog> createState() => _TimeGridDialogState();
}

class _TimeGridDialogState extends State<_TimeGridDialog> {
  static const double _rowHeight = 60;
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: math.max(
      0,
      (widget.initial.hour - widget.firstHour - 1) * _rowHeight,
    ),
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final day = DateTime(
      widget.initial.year,
      widget.initial.month,
      widget.initial.day,
    );
    final minutes = [for (var m = 0; m < 60; m += widget.step) m];
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(24, 18, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title ?? l10n.translate('res_pick_slot'),
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                itemExtent: _rowHeight,
                itemCount: widget.lastHour - widget.firstHour,
                itemBuilder: (context, i) {
                  final h = widget.firstHour + i;
                  return Row(
                    children: [
                      SizedBox(
                        width: 44,
                        child: Text(
                          h.toString().padLeft(2, '0'),
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      for (final m in minutes)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: _TimeButton(
                              time: day.add(Duration(hours: h, minutes: m)),
                              selected:
                                  widget.initial.hour == h &&
                                  widget.initial.minute == m,
                              // Fine steps (5 min) show only the minutes.
                              compact: minutes.length > 6,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TimeButton extends StatelessWidget {
  final DateTime time;
  final bool selected;
  final bool compact;
  const _TimeButton({
    required this.time,
    required this.selected,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected ? cs.primary : cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => Navigator.pop(context, time),
        child: Center(
          child: Text(
            compact ? ':${time.minute.toString().padLeft(2, '0')}' : hm(time),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: selected ? cs.onPrimary : cs.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}
