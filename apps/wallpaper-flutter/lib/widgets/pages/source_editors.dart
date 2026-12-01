import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/source_plugin.dart';
import '../../theme/still_design_system.dart';
import '../plugin_i18n_scope.dart';
import '../still_glass_dialog.dart';
import '../still_glass_switch.dart';

class PluginSettingField extends StatelessWidget {
  const PluginSettingField({
    super.key,
    required this.field,
    required this.value,
    required this.configured,
    required this.onChanged,
    this.pluginId,
  });
  final PluginSetting field;
  final Object? value;
  final bool configured;
  final ValueChanged<Object?> onChanged;
  final String? pluginId;
  @override
  Widget build(BuildContext context) {
    final i18n = PluginI18nScope.of(context);
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final label = pluginId == null
        ? field.label
        : i18n.fieldLabel(pluginId!, field.id, localeTag, field.label);
    final rawHint = field.hint;
    final localizedHint = pluginId == null
        ? rawHint
        : i18n.fieldDescription(pluginId!, field.id, localeTag, rawHint ?? '');
    final hint = localizedHint == null || localizedHint.isEmpty
        ? rawHint
        : localizedHint;
    String choiceLabel(PluginChoice choice) => pluginId == null
        ? choice.label
        : i18n.optionLabel(
            pluginId!,
            field.id,
            choice.value,
            localeTag,
            choice.label,
          );
    final decoration = InputDecoration(
      labelText: label,
      helperText: field.type == PluginSettingType.secret && configured
          ? [
              context.l10n.sourceCredentialSaved,
              if (hint != null) hint,
            ].join('\n')
          : hint,
      helperMaxLines: 6,
    );
    return switch (field.type) {
      PluginSettingType.numberMap => Text(context.l10n.pluginUiConfigureInList),
      PluginSettingType.choice => DropdownButtonFormField<String>(
        initialValue: value as String?,
        isExpanded: true,
        borderRadius: BorderRadius.zero,
        elevation: 0,
        decoration: decoration,
        items: [
          for (final choice in field.choices)
            DropdownMenuItem(
              value: choice.value,
              child: Text(
                choiceLabel(choice),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: onChanged,
      ),
      PluginSettingType.multiChoice => FormField<List<String>>(
        initialValue: (value as List?)?.cast<String>() ?? [],
        builder: (state) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            Wrap(
              spacing: 8,
              children: [
                for (final choice in field.choices)
                  FilterChip(
                    avatar: const SizedBox.square(dimension: 20),
                    avatarBorder: const StillSelectionMarkBorder(),
                    label: Text(choiceLabel(choice)),
                    selected: state.value!.contains(choice.value),
                    onSelected: (selected) {
                      final next = [...state.value!];
                      if (selected) {
                        next.add(choice.value);
                      } else {
                        next.remove(choice.value);
                      }
                      state.didChange(next);
                      onChanged(next);
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
      PluginSettingType.toggle => FormField<bool>(
        initialValue: value as bool? ?? false,
        builder: (state) => StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: state.value!,
          onChanged: (next) {
            state.didChange(next);
            onChanged(next);
          },
        ),
      ),
      _ => TextFormField(
        initialValue: field.type == PluginSettingType.secret
            ? ''
            : value?.toString(),
        obscureText: field.type == PluginSettingType.secret,
        enableSuggestions: field.type != PluginSettingType.secret,
        autocorrect: field.type != PluginSettingType.secret,
        keyboardType: field.type == PluginSettingType.number
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : TextInputType.text,
        decoration: decoration,
        validator: field.type == PluginSettingType.number
            ? (text) =>
                  text != null && text.isNotEmpty && num.tryParse(text) == null
                  ? context.l10n.sourceNumberRequired
                  : null
            : null,
        onChanged: (text) => onChanged(
          field.type == PluginSettingType.number ? num.tryParse(text) : text,
        ),
      ),
    };
  }
}

Future<Map<String, Object?>?> showProxyEditor(
  BuildContext context,
  Map<String, Object?> proxy,
) async {
  var url = proxy['url']! as String;
  var username = proxy['username']! as String;
  String? password;
  return showStillDialog<Map<String, Object?>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) {
        final hasStoredPassword =
            proxy['passwordConfigured'] == true && password != '';
        return StillGlassDialog(
          title: context.l10n.sourceAppProxy,
          maxWidth: 440,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                initialValue: url,
                decoration: InputDecoration(
                  labelText: context.l10n.sourceProxyAddress,
                  hintText: 'http://127.0.0.1:7890',
                ),
                onChanged: (value) => url = value,
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: username,
                decoration: InputDecoration(
                  labelText: context.l10n.sourceUsername,
                ),
                onChanged: (value) => username = value,
              ),
              const SizedBox(height: 12),
              TextFormField(
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: context.l10n.sourcePassword,
                  helperText: hasStoredPassword
                      ? context.l10n.sourcePasswordSaved
                      : null,
                ),
                onChanged: (value) =>
                    setLocal(() => password = value.isEmpty ? null : value),
              ),
              if (hasStoredPassword) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => setLocal(() => password = ''),
                    child: Text(context.l10n.sourceClearPassword),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, <String, Object?>{
                'url': url,
                'username': username,
                'password': password,
              }),
              child: Text(context.l10n.sourceSave),
            ),
          ],
        );
      },
    ),
  );
}
