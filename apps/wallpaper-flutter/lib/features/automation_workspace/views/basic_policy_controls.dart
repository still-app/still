import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/rotation_rule.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_form_action.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';

/// Quick edits address the same default policy used by the full rule editor.
class BasicPolicyControls extends StatefulWidget {
  const BasicPolicyControls({
    super.key,
    required this.controller,
    required this.view,
    required this.onCommand,
  });

  final AutomationWorkspaceController controller;
  final AutomationWorkspaceView view;
  final void Function(Future<Object?> Function()) onCommand;

  @override
  State<BasicPolicyControls> createState() => _BasicPolicyControlsState();
}

class _BasicPolicyControlsState extends State<BasicPolicyControls> {
  final _amount = TextEditingController();
  _IntervalUnit _unit = _IntervalUnit.seconds;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _readInterval();
  }

  @override
  void didUpdateWidget(covariant BasicPolicyControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view.interval != oldWidget.view.interval) _readInterval();
  }

  void _readInterval() {
    final seconds = widget.view.interval.inSeconds;
    _unit = seconds % 3600 == 0
        ? _IntervalUnit.hours
        : seconds % 60 == 0
        ? _IntervalUnit.minutes
        : _IntervalUnit.seconds;
    _amount.text = (seconds ~/ _unit.multiplier).toString();
    _invalid = false;
  }

  void _apply() {
    final seconds = (int.tryParse(_amount.text) ?? 0) * _unit.multiplier;
    if (seconds < 5) {
      setState(() => _invalid = true);
      return;
    }
    setState(() => _invalid = false);
    widget.onCommand(
      () => widget.controller.setInterval(Duration(seconds: seconds)),
    );
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view, l10n = context.l10n;
    final editable =
        view.available && view.accepting && !view.busy && !view.applying;
    final policy = view.defaultPolicy!;
    final hasInterval = policy.triggers.any(
      (trigger) => trigger.kind == RotationTriggerKind.interval,
    );
    const presets = [
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(minutes: 1),
      Duration(minutes: 5),
    ];
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    final presetLabelWidth = presets
        .map((duration) {
          final painter = TextPainter(
            text: TextSpan(
              text: formatDuration(l10n, duration),
              style: labelStyle,
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final width = painter.width.ceilToDouble();
          painter.dispose();
          return width;
        })
        .reduce((a, b) => a > b ? a : b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasInterval) ...[
          Text(
            l10n.changeInterval,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final duration in presets)
                ChoiceChip(
                  key: ValueKey('rotation-preset-${duration.inSeconds}'),
                  avatar: const SizedBox.square(dimension: 20),
                  avatarBorder: const StillSelectionMarkBorder(),
                  label: SizedBox(
                    width: presetLabelWidth,
                    child: Text(
                      formatDuration(l10n, duration),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  selected: view.interval == duration,
                  onSelected: editable
                      ? (_) => widget.onCommand(
                          () => widget.controller.setInterval(duration),
                        )
                      : null,
                ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              SizedBox(
                width: 144,
                child: TextField(
                  key: const ValueKey('custom-rotation-interval'),
                  controller: _amount,
                  enabled: editable,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l10n.customTime,
                    errorText: _invalid ? l10n.rotationMinimumInterval : null,
                  ),
                  onChanged: (_) {
                    if (_invalid) setState(() => _invalid = false);
                  },
                  onSubmitted: editable ? (_) => _apply() : null,
                ),
              ),
              SizedBox(
                width: 144,
                child: DropdownButtonFormField<_IntervalUnit>(
                  key: ValueKey(_unit),
                  initialValue: _unit,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(labelText: l10n.unit),
                  items: [
                    for (final unit in _IntervalUnit.values)
                      DropdownMenuItem(
                        value: unit,
                        child: Text(switch (unit) {
                          _IntervalUnit.seconds => l10n.secondsUnit,
                          _IntervalUnit.minutes => l10n.minutesUnit,
                          _IntervalUnit.hours => l10n.hoursUnit,
                        }),
                      ),
                  ],
                  onChanged: editable
                      ? (value) {
                          if (value != null) setState(() => _unit = value);
                        }
                      : null,
                ),
              ),
              StillFormAction(
                child: FilledButton(
                  key: const ValueKey('apply-custom-rotation'),
                  onPressed: editable ? _apply : null,
                  child: Text(l10n.apply),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            l10n.currentInterval(formatDuration(l10n, view.interval)),
            key: const ValueKey('rotation-interval-status'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
        ],
        StillGlassSwitchListTile(
          key: const ValueKey('rotation-favorites-only'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.favoritesOnly),
          subtitle: Text(
            view.sourcesEditable
                ? l10n.favoritesPoolHint
                : l10n.customPolicySources,
          ),
          value: view.favoritesOnly,
          onChanged: editable && view.sourcesEditable
              ? (value) => widget.onCommand(
                  () => widget.controller.setFavoritesOnly(value),
                )
              : null,
        ),
        StillGlassSwitchListTile(
          key: const ValueKey('rotation-shuffle'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.shuffle),
          value: view.shuffle,
          onChanged: editable
              ? (value) =>
                    widget.onCommand(() => widget.controller.setShuffle(value))
              : null,
        ),
        if (view.shuffle && !view.favoritesOnly) ...[
          const SizedBox(height: 12),
          Text(
            '${l10n.favoriteRotationWeight}  ${l10n.favoriteRotationWeightValue(view.favoriteWeight)}',
            key: const ValueKey('rotation-favorite-weight-label'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            l10n.favoriteRotationWeightHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final weight in const [1, 2, 3, 5, 10])
                ChoiceChip(
                  key: ValueKey('rotation-favorite-weight-$weight'),
                  avatar: const SizedBox.square(dimension: 20),
                  avatarBorder: const StillSelectionMarkBorder(),
                  label: Text(l10n.favoriteRotationWeightValue(weight)),
                  selected: view.favoriteWeight == weight,
                  onSelected: editable
                      ? (_) => widget.onCommand(
                          () => widget.controller.setFavoriteWeight(weight),
                        )
                      : null,
                ),
            ],
          ),
        ],
      ],
    );
  }
}

enum _IntervalUnit {
  seconds(1),
  minutes(60),
  hours(3600);

  const _IntervalUnit(this.multiplier);
  final int multiplier;
}
