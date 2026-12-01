import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/source_plugin.dart';
import '../../../models/widget_plugin.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/plugin_i18n_scope.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'widget_text_sources_editor.dart';

class WidgetContentSettings extends StatelessWidget {
  const WidgetContentSettings({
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
    void save(WidgetInstanceEdit edit) =>
        unawaited(controller.editInstance(instance.id, edit));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plugin != null && plugin!.supportedBindings.length > 1) ...[
          DropdownButtonFormField<String>(
            key: ValueKey('binding-${instance.id}-${instance.binding}'),
            initialValue: instance.binding,
            isExpanded: true,
            borderRadius: BorderRadius.zero,
            elevation: 0,
            decoration: InputDecoration(labelText: l10n.widgetContentBinding),
            items: [
              for (final b in plugin!.supportedBindings)
                DropdownMenuItem(
                  value: b,
                  child: Text(
                    switch (b) {
                      'current_wallpaper' => l10n.widgetBindingCurrentWallpaper,
                      'selected_wallpaper' =>
                        l10n.widgetBindingSelectedWallpaper,
                      _ => l10n.widgetBindingStandalone,
                    },
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null)
                save((latest) => latest.copyWith(binding: value));
            },
          ),
          const SizedBox(height: 12),
        ],
        if (plugin != null && plugin!.fields.isNotEmpty) ...[
          Text(
            l10n.widgetContentSettings,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          for (final field in plugin!.fields)
            _configField(context, field, save),
          const SizedBox(height: 16),
        ],

        if (plugin != null)
          WidgetTextSourcesEditor(
            controller: controller,
            instance: instance,
            plugin: plugin!,
          ),
      ],
    );
  }

  Widget _configField(
    BuildContext context,
    PluginSetting field,
    ValueChanged<WidgetInstanceEdit> save,
  ) {
    final i18n = PluginI18nScope.of(context);
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final label = i18n.fieldLabel(
      instance.pluginId,
      field.id,
      localeTag,
      field.label,
    );
    final rawHint = field.hint;
    final resolvedHint = i18n.fieldDescription(
      instance.pluginId,
      field.id,
      localeTag,
      rawHint ?? '',
    );
    final hint = resolvedHint.isEmpty ? rawHint : resolvedHint;
    final current = instance.config.containsKey(field.id)
        ? instance.config[field.id]
        : field.defaultValue;
    void setField(Object? value) => save(
      (latest) => latest.copyWith(config: {...latest.config, field.id: value}),
    );
    switch (field.type) {
      case PluginSettingType.toggle:
        return StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          subtitle: hint == null ? null : Text(hint),
          value: current == true,
          onChanged: setField,
        );
      case PluginSettingType.choice:
        final value = field.choices.any((o) => o.value == current)
            ? current as String
            : field.choices.firstOrNull?.value;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DropdownButtonFormField<String>(
            key: ValueKey('cfg-${instance.id}-${field.id}-$value'),
            initialValue: value,
            isExpanded: true,
            borderRadius: BorderRadius.zero,
            elevation: 0,
            decoration: InputDecoration(
              labelText: label,
              helperText: hint,
              helperMaxLines: 6,
            ),
            items: [
              for (final option in field.choices)
                DropdownMenuItem(
                  value: option.value,
                  child: Text(
                    i18n.optionLabel(
                      instance.pluginId,
                      field.id,
                      option.value,
                      localeTag,
                      option.label,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: setField,
          ),
        );
      case PluginSettingType.number:
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextFormField(
            key: ValueKey('cfg-${instance.id}-${field.id}'),
            initialValue: current?.toString() ?? '',
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            decoration: InputDecoration(
              labelText: label,
              helperText: hint,
              helperMaxLines: 6,
            ),
            onChanged: (raw) {
              final parsed = num.tryParse(raw.trim());
              if (parsed != null && parsed.isFinite) setField(parsed);
            },
            onFieldSubmitted: (raw) {
              final parsed = num.tryParse(raw.trim());
              if (parsed != null && parsed.isFinite) setField(parsed);
            },
          ),
        );
      case PluginSettingType.multiChoice:
        final values = current is List
            ? current.whereType<String>().toSet()
            : <String>{};
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label),
              if (hint != null)
                Text(hint, style: Theme.of(context).textTheme.bodySmall),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final option in field.choices)
                    FilterChip(
                      avatar: const SizedBox.square(dimension: 20),
                      avatarBorder: const StillSelectionMarkBorder(),
                      label: Text(
                        i18n.optionLabel(
                          instance.pluginId,
                          field.id,
                          option.value,
                          localeTag,
                          option.label,
                        ),
                      ),
                      selected: values.contains(option.value),
                      onSelected: (selected) {
                        final next = {...values};
                        if (selected) {
                          next.add(option.value);
                        } else {
                          next.remove(option.value);
                        }
                        setField(next.toList());
                      },
                    ),
                ],
              ),
            ],
          ),
        );
      case PluginSettingType.numberMap:
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextFormField(
            key: ValueKey('cfg-${instance.id}-${field.id}'),
            initialValue: jsonEncode(
              current is Map ? current : const <String, Object?>{},
            ),
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: label,
              helperText: hint,
              helperMaxLines: 6,
            ),
            onChanged: (raw) {
              try {
                final decoded = jsonDecode(raw);
                if (decoded is Map &&
                    decoded.keys.every((key) => key is String) &&
                    decoded.values.every(
                      (value) => value is num && value.isFinite,
                    ))
                  setField(Map<String, Object?>.from(decoded));
              } on FormatException {
                /* Keep the unfinished JSON draft in the field. */
              }
            },
          ),
        );
      default:
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextFormField(
            key: ValueKey('cfg-${instance.id}-${field.id}'),
            initialValue: current?.toString() ?? '',
            minLines: 1,
            maxLines: field.type == PluginSettingType.secret ? 1 : 3,
            obscureText: field.type == PluginSettingType.secret,
            autocorrect: field.type != PluginSettingType.secret,
            enableSuggestions: field.type != PluginSettingType.secret,
            decoration: InputDecoration(
              labelText: label,
              helperText: hint,
              helperMaxLines: 6,
            ),
            onChanged: setField,
            onFieldSubmitted: setField,
          ),
        );
    }
  }
}
