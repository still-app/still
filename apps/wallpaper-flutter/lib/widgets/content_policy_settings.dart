import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/source_instance.dart';
import '../services/content_policy_controller.dart';
import 'still_glass_switch.dart';

/// Renders descriptor-provided controls for any installed policy package.
class ContentPolicySettings extends StatelessWidget {
  const ContentPolicySettings({
    super.key,
    required this.controller,
    required this.sources,
    this.pluginId,
    this.embedded = false,
  });
  final ContentPolicyController controller;
  final List<SourceInstance> sources;
  final String? pluginId;
  final bool embedded;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final l10n = context.l10n;
      final language = Localizations.localeOf(context).toLanguageTag();
      final plugins = controller.plugins
          .where(
            (plugin) =>
                !controller.declaredUiPluginIds.contains(plugin.id) &&
                (pluginId == null || plugin.id == pluginId),
          )
          .toList();
      if (controller.plugins.isNotEmpty && plugins.isEmpty) {
        return const SizedBox.shrink();
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!embedded)
            Text(
              l10n.contentPolicyTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          const SizedBox(height: 8),
          Text(l10n.contentPolicyHint),
          if (plugins.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(l10n.contentPolicyEmpty),
            ),
          for (final plugin in plugins) ...[
            if (!embedded)
              StillGlassSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(plugin.name),
                subtitle: Text(plugin.description),
                value: controller.isEnabled(plugin.id),
                onChanged: controller.busy
                    ? null
                    : (enabled) async {
                        try {
                          await controller.configure(
                            plugin.id,
                            enabled: enabled,
                          );
                        } catch (_) {
                          /* The controller exposes the failure below. */
                        }
                      },
              ),
            for (final control in plugin.controls) ...[
              Text(
                control.label(language),
                style: Theme.of(context).textTheme.labelLarge,
              ),
              for (final source in sources.where((source) => source.enabled))
                Builder(
                  builder: (context) {
                    final config = controller.configFor(plugin.id);
                    final rawWeights = config[control.key];
                    final weights = rawWeights is Map
                        ? rawWeights
                        : const <String, Object?>{};
                    final rawWeight = weights[source.id];
                    final value =
                        (rawWeight is num ? rawWeight : control.defaultWeight)
                            .toInt()
                            .clamp(control.minimum, control.maximum);
                    return _WeightRow(
                      name: source.name,
                      value: value,
                      minimum: control.minimum,
                      maximum: control.maximum,
                      enabled:
                          controller.isEnabled(plugin.id) && !controller.busy,
                      onCommit: (next) async {
                        try {
                          await controller.setSourceWeight(
                            plugin.id,
                            control.key,
                            source.id,
                            next,
                          );
                        } catch (_) {
                          /* Controller displays the failure. */
                        }
                      },
                    );
                  },
                ),
            ],
          ],
          if (controller.error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                controller.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      );
    },
  );
}

class _WeightRow extends StatefulWidget {
  const _WeightRow({
    required this.name,
    required this.value,
    required this.minimum,
    required this.maximum,
    required this.enabled,
    required this.onCommit,
  });
  final String name;
  final int value, minimum, maximum;
  final bool enabled;
  final Future<void> Function(int) onCommit;
  @override
  State<_WeightRow> createState() => _WeightRowState();
}

class _WeightRowState extends State<_WeightRow> {
  late int _value = widget.value;
  bool _dragging = false;
  @override
  void didUpdateWidget(covariant _WeightRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        flex: 2,
        child: Text(widget.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
      Expanded(
        flex: 3,
        child: Slider(
          value: _value.toDouble(),
          min: widget.minimum.toDouble(),
          max: widget.maximum.toDouble(),
          divisions: widget.maximum > widget.minimum
              ? widget.maximum - widget.minimum
              : null,
          label: '$_value',
          onChanged: widget.enabled && widget.maximum > widget.minimum
              ? (value) => setState(() {
                  _dragging = true;
                  _value = value.round();
                })
              : null,
          onChangeEnd: (value) {
            setState(() => _dragging = false);
            widget.onCommit(value.round());
          },
        ),
      ),
      SizedBox(width: 32, child: Text('$_value', textAlign: TextAlign.end)),
    ],
  );
}
