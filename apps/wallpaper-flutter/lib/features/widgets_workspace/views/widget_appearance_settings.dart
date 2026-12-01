import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/widget_plugin.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';

class _WidgetPreset {
  const _WidgetPreset({required this.id, required this.style});
  final String id;
  final WidgetStyle style;
}

const _appearancePresets = [
  _WidgetPreset(
    id: 'obsidian_glass',
    style: WidgetStyle(
      fontFamily: '',
      fontSize: 16,
      textColor: '#FFF4F6F8',
      backgroundColor: '#FF182029',
      backgroundOpacity: 0.68,
      borderColor: '#2EFFFFFF',
      borderWidth: 1,
      borderRadius: 0,
      shadowEnabled: false,
      shadowBlur: 0,
      shadowOpacity: 0,
      glass: true,
      padding: 24,
    ),
  ),
  _WidgetPreset(
    id: 'gallery_paper',
    style: WidgetStyle(
      fontFamily: '',
      fontSize: 16,
      textColor: '#FF182029',
      backgroundColor: '#FFF2F4F6',
      backgroundOpacity: 0.86,
      borderColor: '#2E182029',
      borderWidth: 1,
      borderRadius: 0,
      shadowEnabled: false,
      shadowBlur: 0,
      shadowOpacity: 0,
      glass: true,
      padding: 24,
    ),
  ),
  _WidgetPreset(
    id: 'minimal_floating',
    style: WidgetStyle(
      fontFamily: '',
      fontSize: 16,
      textColor: '#FFF4F6F8',
      backgroundColor: '#FF182029',
      backgroundOpacity: 0.68,
      borderColor: '#00FFFFFF',
      borderWidth: 0,
      borderRadius: 0,
      shadowEnabled: false,
      shadowBlur: 0,
      shadowOpacity: 0,
      glass: true,
      padding: 24,
    ),
  ),
  _WidgetPreset(
    id: 'warm_stone',
    style: WidgetStyle(
      fontFamily: '',
      fontSize: 16,
      textColor: '#FFF7F3ED',
      backgroundColor: '#FF2E2924',
      backgroundOpacity: 0.74,
      borderColor: '#2EFFFFFF',
      borderWidth: 1,
      borderRadius: 0,
      shadowEnabled: false,
      shadowBlur: 0,
      shadowOpacity: 0,
      glass: true,
      padding: 24,
    ),
  ),
];

String _presetLabel(String id, AppLocalizations l10n) => switch (id) {
  'obsidian_glass' => l10n.widgetPresetObsidianGlass,
  'gallery_paper' => l10n.widgetPresetGalleryPaper,
  'minimal_floating' => l10n.widgetPresetMinimalFloating,
  'warm_stone' => l10n.widgetPresetWarmStone,
  _ => id,
};

class WidgetAppearanceSettings extends StatelessWidget {
  const WidgetAppearanceSettings({
    super.key,
    required this.controller,
    required this.instance,
    required this.plugin,
  });
  final WidgetsWorkspaceController controller;
  final WidgetInstance instance;
  final WidgetPluginDescriptor? plugin;
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final style = instance.style;
    void save(WidgetInstanceEdit edit) =>
        controller.editInstance(instance.id, edit);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StillSectionHeader(
          title: l10n.widgetAppearance,
          subtitle: l10n.widgetAppearanceSubtitle,
        ),
        const SizedBox(height: StillSpace.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 600
                ? 4
                : (constraints.maxWidth >= 260 ? 2 : 1);
            final width =
                (constraints.maxWidth - StillSpace.sm * (columns - 1)) /
                columns;
            return Wrap(
              spacing: StillSpace.sm,
              runSpacing: StillSpace.sm,
              children: [
                for (final preset in _appearancePresets)
                  SizedBox(
                    width: width,
                    child: _PresetCard(
                      key: ValueKey('widget-preset-${preset.id}'),
                      preset: preset,
                      label: _presetLabel(preset.id, l10n),
                      selected: _matchesPreset(style, preset.style),
                      onTap: () => save(
                        (latest) => latest.copyWith(
                          style: preset.style.copyWith(
                            alignment: latest.style.alignment,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: StillSpace.sm),
        Text(l10n.widgetFontSize(style.fontSize.round())),
        Slider(
          value: style.fontSize.clamp(10, 42),
          min: 10,
          max: 42,
          divisions: 32,
          onChanged: (value) => save(
            (latest) =>
                latest.copyWith(style: latest.style.copyWith(fontSize: value)),
          ),
        ),
        Text(
          l10n.widgetBackgroundOpacity((style.backgroundOpacity * 100).round()),
        ),
        Slider(
          value: style.backgroundOpacity.clamp(0, 1),
          min: 0,
          max: 1,
          divisions: 20,
          onChanged: (value) => save(
            (latest) => latest.copyWith(
              style: latest.style.copyWith(backgroundOpacity: value),
            ),
          ),
        ),
        const SizedBox(height: StillSpace.xs),
        _colorRow(
          context,
          label: l10n.widgetTextColor,
          selected: style.textColor,
          swatches: const [
            ('#FFF4F6F8', Color(0xFFF4F6F8)),
            ('#FFF2F4F7', Color(0xFFF2F4F7)),
            ('#FFD6D2C8', Color(0xFFD6D2C8)),
            ('#FF171A1F', Color(0xFF171A1F)),
          ],
          onSelected: (hex) => save(
            (latest) =>
                latest.copyWith(style: latest.style.copyWith(textColor: hex)),
          ),
        ),
        const SizedBox(height: StillSpace.xs),
        _colorRow(
          context,
          label: l10n.widgetCardSurface,
          selected: style.backgroundColor,
          swatches: const [
            ('#FF182029', Color(0xFF182029)),
            ('#FF161B22', Color(0xFF161B22)),
            ('#FF231F1C', Color(0xFF231F1C)),
            ('#FFF5F2EC', Color(0xFFF5F2EC)),
          ],
          onSelected: (hex) => save(
            (latest) => latest.copyWith(
              style: latest.style.copyWith(backgroundColor: hex),
            ),
          ),
        ),
        const SizedBox(height: 8),
        StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.widgetGlassTint),
          value: style.glass,
          onChanged: (value) => save(
            (latest) =>
                latest.copyWith(style: latest.style.copyWith(glass: value)),
          ),
        ),
        StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.widgetShadow),
          value: style.shadowEnabled,
          onChanged: (value) => save(
            (latest) => latest.copyWith(
              style: latest.style.copyWith(
                shadowEnabled: value,
                shadowBlur: value && latest.style.shadowBlur <= 0
                    ? 20
                    : latest.style.shadowBlur,
                shadowOpacity: value && latest.style.shadowOpacity <= 0
                    ? 0.24
                    : latest.style.shadowOpacity,
              ),
            ),
          ),
        ),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 'left', label: Text(l10n.widgetAlignLeft)),
            ButtonSegment(value: 'center', label: Text(l10n.widgetAlignCenter)),
            ButtonSegment(value: 'right', label: Text(l10n.widgetAlignRight)),
          ],
          selected: {style.alignment},
          onSelectionChanged: (values) => save(
            (latest) => latest.copyWith(
              style: latest.style.copyWith(alignment: values.first),
            ),
          ),
        ),
      ],
    );
  }

  Widget _colorRow(
    BuildContext context, {
    required String label,
    required String selected,
    required List<(String, Color)> swatches,
    required ValueChanged<String> onSelected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label),
        const SizedBox(height: StillSpace.xs),
        Wrap(
          spacing: 8,
          children: [
            for (final (hex, color) in swatches)
              Semantics(
                label: '$label $hex',
                selected: selected.toUpperCase() == hex,
                button: true,
                child: Tooltip(
                  message: hex,
                  child: InkWell(
                    onTap: () => onSelected(hex),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: color,
                          border: Border.all(
                            color: selected.toUpperCase() == hex
                                ? scheme.onSurface
                                : scheme.outline,
                            width: selected.toUpperCase() == hex ? 2 : 1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

bool _matchesPreset(WidgetStyle current, WidgetStyle preset) =>
    current.fontFamily == preset.fontFamily &&
    current.fontSize == preset.fontSize &&
    current.textColor == preset.textColor &&
    current.backgroundColor == preset.backgroundColor &&
    current.backgroundOpacity == preset.backgroundOpacity &&
    current.borderColor == preset.borderColor &&
    current.borderWidth == preset.borderWidth &&
    current.borderRadius == preset.borderRadius &&
    current.glass == preset.glass &&
    current.shadowEnabled == preset.shadowEnabled &&
    current.padding == preset.padding;

class _PresetCard extends StatelessWidget {
  const _PresetCard({
    super.key,
    required this.preset,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final _WidgetPreset preset;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = preset.style;
    Color color(String value) =>
        Color(int.parse(value.substring(1), radix: 16));
    return Semantics(
      label: label,
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(
                color: scheme.onSurface.withValues(
                  alpha: selected ? 0.6 : 0.16,
                ),
                width: selected ? 2 : 1,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(StillSpace.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 64),
                      alignment: AlignmentDirectional.centerStart,
                      padding: const EdgeInsets.all(StillSpace.sm),
                      decoration: BoxDecoration(
                        color: color(style.backgroundColor)
                            .withValues(alpha: style.backgroundOpacity),
                        border: style.borderWidth > 0
                            ? Border.all(
                                color: color(style.borderColor),
                                width: style.borderWidth,
                              )
                            : null,
                      ),
                      child: Text(
                        'Aa',
                        style: TextStyle(
                          color: color(style.textColor),
                          fontFamily: style.fontFamily.isEmpty
                              ? null
                              : style.fontFamily,
                          fontSize: 24,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: StillSpace.xs),
                  Text(label, style: Theme.of(context).textTheme.labelLarge),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
