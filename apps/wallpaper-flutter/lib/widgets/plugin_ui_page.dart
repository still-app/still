import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/plugin_ui.dart';
import '../models/source_plugin.dart';
import '../services/plugin_ui_service.dart';
import '../theme/still_components.dart';
import '../theme/still_design_system.dart';
import 'plugin_number_collection.dart';
import 'still_glass_switch.dart';

IconData pluginUiIcon(String icon, {bool selected = false}) => switch (icon) {
  'gallery' => selected ? Icons.grid_view_rounded : Icons.grid_view_outlined,
  'local_library' => selected ? Icons.folder_rounded : Icons.folder_outlined,
  'favorite' => selected ? Icons.favorite_rounded : Icons.favorite_outline,
  'history' => Icons.history,
  'rotation' => Icons.autorenew,
  'displays' => selected ? Icons.monitor : Icons.monitor_outlined,
  'widgets' => selected ? Icons.widgets_rounded : Icons.widgets_outlined,
  'rss_feed' => selected ? Icons.explore : Icons.explore_outlined,
  'extension' => selected ? Icons.extension : Icons.extension_outlined,
  'account_circle' => selected ? Icons.cloud_sync : Icons.cloud_sync_outlined,
  'settings' => selected ? Icons.settings : Icons.settings_outlined,
  'tune' => Icons.tune_outlined,
  'image' => selected ? Icons.image : Icons.image_outlined,
  'palette' => selected ? Icons.palette : Icons.palette_outlined,
  'translate' => Icons.translate_outlined,
  'check' => selected ? Icons.check_circle : Icons.check_circle_outline,
  'info' => selected ? Icons.info : Icons.info_outline,
  'bolt' => selected ? Icons.bolt : Icons.bolt_outlined,
  'eye' => selected ? Icons.visibility : Icons.visibility_outlined,
  _ => Icons.description_outlined,
};

class PluginUiPage extends StatefulWidget {
  const PluginUiPage({
    super.key,
    required this.service,
    required this.pluginId,
    required this.pageId,
    this.embedded = false,
    this.configuration = false,
    this.showTitle = true,
  });
  final PluginUiService service;
  final String pluginId, pageId;
  final bool embedded;
  final bool configuration, showTitle;
  @override
  State<PluginUiPage> createState() => _PluginUiPageState();
}

class _PluginUiPageState extends State<PluginUiPage> {
  PluginUiPageSession? _pageSession;
  PluginUiService get service => widget.service;
  String get id => widget.pluginId;
  String get language => Localizations.localeOf(context).toLanguageTag();
  @override
  void initState() {
    super.initState();
    _open();
  }

  void _open() {
    _pageSession = service.openPage(
      id,
      widget.pageId,
      embedded: widget.embedded,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A collapsed/searched-away configuration keeps its draft widgets, while
    // its action view closes. Other visible views keep their own sessions.
    if (!widget.configuration) return;
    if (!TickerMode.valuesOf(context).enabled) {
      final previous = _pageSession;
      _pageSession = null;
      scheduleMicrotask(() => previous?.close());
    } else if (_pageSession == null) {
      _open();
    }
  }

  @override
  void didUpdateWidget(covariant PluginUiPage old) {
    super.didUpdateWidget(old);
    if (old.pluginId != id ||
        old.pageId != widget.pageId ||
        old.service != service ||
        old.embedded != widget.embedded) {
      final previous = _pageSession;
      _pageSession = null;
      scheduleMicrotask(() => previous?.close());
      _open();
    }
  }

  @override
  void dispose() {
    final session = _pageSession;
    scheduleMicrotask(() => session?.close());
    super.dispose();
  }

  void _run(Future<void> operation) =>
      unawaited(operation.catchError((Object _) {}));
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: service,
    builder: (context, _) {
      final l10n = context.l10n;
      final entry = service.entry(id);
      final page = entry?.page(widget.pageId);
      if (widget.embedded &&
          !widget.configuration &&
          (entry?.enabled != true || !entry!.interactive))
        return const SizedBox.shrink();
      if (entry == null || page == null)
        return Center(child: Text(l10n.pluginUiPageUnavailable));
      final content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: widget.embedded ? double.infinity : 880,
          ),
          child: Padding(
            padding: widget.configuration
                ? EdgeInsets.zero
                : const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.showTitle)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(pluginUiIcon(page.icon), size: 24),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          pluginUiText(page.title, language),
                          style: widget.embedded
                              ? Theme.of(context).textTheme.titleMedium
                              : Theme.of(context).textTheme.headlineSmall,
                        ),
                      ),
                    ],
                  ),
                if (widget.showTitle) const SizedBox(height: 8),
                if (!widget.embedded)
                  StillGlassSwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.pluginUiEnablePlugin),
                    subtitle: Text(entry.name),
                    value: entry.enabled,
                    onChanged: entry.interactive
                        ? (enabled) => _run(service.setEnabled(id, enabled))
                        : null,
                  ),
                if (!entry.interactive)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(l10n.pluginUiReadOnlyNotice),
                  ),
                _node(entry, page.body, true),
                if (service.hasConflict(id))
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: () => _run(service.reload(id)),
                      child: Text(l10n.pluginUiReloadConfig),
                    ),
                  ),
                if (service.busy(id))
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator(),
                  ),
                if (service.busy(id))
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: () => _run(service.cancel(id)),
                      child: Text(l10n.pluginUiCancelAction),
                    ),
                  ),
                if (service.messages[id] case final String message)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: SelectableText(message),
                  ),
                if (service.errors[id] case final String error)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        TextButton(
                          onPressed: () => service.clearError(id),
                          child: Text(l10n.pluginUiDismiss),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      return widget.embedded ? content : SingleChildScrollView(child: content);
    },
  );
  Widget _node(PluginUiEntry entry, PluginUiNode node, bool parentEnabled) {
    final values = service.effectiveConfig(id);
    if (!node.visible(values)) return const SizedBox.shrink();
    final enabled = parentEnabled && entry.interactive && node.enabled(values);
    final children = node.children
        .where((child) => child.visible(values))
        .toList();
    List<Widget> vertical() => [
      for (var index = 0; index < children.length; index++) ...[
        if (index > 0) const SizedBox(height: 12),
        _node(entry, children[index], enabled),
      ],
    ];
    switch (node.type) {
      case 'collection_number':
        final field = entry.fields[node.fieldKey];
        if (field == null || field.type != PluginSettingType.numberMap)
          return const SizedBox.shrink();
        final raw = values[field.id];
        return PluginNumberCollection(
          items: entry.contexts[node.context] ?? const [],
          values: raw is Map ? raw.cast<String, Object?>() : const {},
          minimum: field.minimum!,
          maximum: field.maximum!,
          defaultValue: field.mapItemDefault!,
          label: node.label.isEmpty
              ? field.label
              : pluginUiText(node.label, language),
          hint: field.hint,
          enabled: enabled,
          onChanged: (value) => service.updateField(id, field.id, value),
        );
      case 'text':
        return Text(
          pluginUiText(node.text, language),
          style: switch (node.role) {
            'title' => Theme.of(context).textTheme.titleMedium,
            'caption' => Theme.of(context).textTheme.bodySmall,
            _ => Theme.of(context).textTheme.bodyMedium,
          },
        );
      case 'icon':
        return Align(
          alignment: Alignment.centerLeft,
          child: Icon(pluginUiIcon(node.icon), size: 20),
        );
      case 'field':
      case 'switch':
        final field = entry.fields[node.fieldKey];
        if (field == null) return const SizedBox.shrink();
        return _PluginUiField(
          key: ValueKey((id, field.id)),
          service: service,
          pluginId: id,
          field: field,
          label: node.label.isEmpty
              ? field.label
              : pluginUiText(node.label, language),
          enabled: enabled,
          readOnly: node.readOnly,
          required:
              field.required || (node.requiredWhen?.evaluate(values) ?? false),
        );
      case 'button':
        final intent = node.intent['type'];
        final canAct =
            enabled &&
            !service.busy(id) &&
            (intent != 'invoke' || entry.enabled);
        void action() {
          switch (intent) {
            case 'save':
              _run(service.save(id));
            case 'validate':
              _run(service.validate(id));
            case 'invoke':
              _run(service.invoke(id, node.intent['action_id']! as String));
          }
        }
        final label = Text(pluginUiText(node.label, language));
        return Align(
          alignment: Alignment.centerLeft,
          child: node.primary
              ? FilledButton(onPressed: canAct ? action : null, child: label)
              : OutlinedButton(onPressed: canAct ? action : null, child: label),
        );
      case 'help_link':
        return Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _run(
              service.openHelp(node.url!).catchError((Object error) {
                service.reportError(id, error);
              }),
            ),
            icon: const Icon(Icons.open_in_new_outlined, size: 18),
            label: Text(pluginUiText(node.label, language)),
          ),
        );
      case 'row':
        return LayoutBuilder(
          builder: (context, constraints) {
            if (!constraints.hasBoundedWidth || constraints.maxWidth < 640)
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: vertical(),
              );
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(child: _node(entry, children[i], enabled)),
                ],
              ],
            );
          },
        );
      case 'group':
        return StillSurfaceCard(
          padding: const EdgeInsets.all(StillSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (node.title.isNotEmpty) ...[
                Text(
                  pluginUiText(node.title, language),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: StillSpace.sm),
              ],
              ...vertical(),
            ],
          ),
        );
      case 'column':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: vertical(),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class _PluginUiField extends StatefulWidget {
  const _PluginUiField({
    super.key,
    required this.service,
    required this.pluginId,
    required this.field,
    required this.label,
    required this.enabled,
    required this.readOnly,
    required this.required,
  });
  final PluginUiService service;
  final String pluginId, label;
  final PluginSetting field;
  final bool enabled, readOnly, required;
  @override
  State<_PluginUiField> createState() => _PluginUiFieldState();
}

class _PluginUiFieldState extends State<_PluginUiField> {
  late final TextEditingController _controller;
  bool _editing = false;
  Object? get value {
    final draft = widget.service.draft(widget.pluginId);
    return draft.containsKey(widget.field.id)
        ? draft[widget.field.id]
        : widget.field.defaultValue;
  }

  String get text => widget.field.type == PluginSettingType.secret
      ? widget.service.pendingSecret(widget.pluginId, widget.field.id)
      : value?.toString() ?? '';
  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: text);
  }

  @override
  void didUpdateWidget(covariant _PluginUiField old) {
    super.didUpdateWidget(old);
    // Numeric drafts are stored as numbers, but a user's intermediate spelling
    // (1., -0 or 1.20) must survive rebuilds while they finish typing. Update the
    // controller only when its value really differs from the shared draft.
    final sameNumber =
        widget.field.type == PluginSettingType.number &&
        value is num &&
        num.tryParse(_controller.text) == value;
    if (!_editing && !sameNumber && _controller.text != text) {
      _controller.text = text;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void change(Object? value) =>
      widget.service.updateField(widget.pluginId, widget.field.id, value);
  @override
  Widget build(BuildContext context) {
    final field = widget.field;
    final enabled = widget.enabled && !widget.readOnly;
    final label = '${widget.label}${widget.required ? ' *' : ''}';
    final l10n = context.l10n;
    if (widget.readOnly)
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          SelectableText(value?.toString() ?? l10n.pluginUiNoResultYet),
        ],
      );
    switch (field.type) {
      case PluginSettingType.numberMap:
        return Text(l10n.pluginUiConfigureInList);
      case PluginSettingType.toggle:
        return StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          subtitle: field.hint == null ? null : Text(field.hint!),
          value: value == true,
          onChanged: enabled ? change : null,
        );
      case PluginSettingType.choice:
        final selected = field.choices.any((choice) => choice.value == value)
            ? value as String
            : null;
        return DropdownButtonFormField<String>(
          key: ValueKey((field.id, selected)),
          initialValue: selected,
          isExpanded: true,
          borderRadius: BorderRadius.zero,
          elevation: 0,
          decoration: InputDecoration(
            labelText: label,
            helperText: field.hint,
            helperMaxLines: 4,
          ),
          items: [
            for (final choice in field.choices)
              DropdownMenuItem(
                value: choice.value,
                child: Text(choice.label, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: enabled ? change : null,
        );
      case PluginSettingType.multiChoice:
        final selected = value is List
            ? (value as List).cast<String>().toSet()
            : <String>{};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final choice in field.choices)
                  FilterChip(
                    avatar: const SizedBox.square(dimension: 20),
                    avatarBorder: const StillSelectionMarkBorder(),
                    label: Text(choice.label),
                    selected: selected.contains(choice.value),
                    onSelected: enabled
                        ? (selectedValue) {
                            final next = Set<String>.of(selected);
                            selectedValue
                                ? next.add(choice.value)
                                : next.remove(choice.value);
                            change(next.toList());
                          }
                        : null,
                  ),
              ],
            ),
          ],
        );
      case PluginSettingType.secret:
        final stored =
            widget.service
                .entry(widget.pluginId)
                ?.hasSecrets
                .contains(field.id) ??
            false;
        final pending = widget.service.hasPendingSecretChange(
          widget.pluginId,
          field.id,
        );
        final status = pending
            ? (text.isEmpty
                  ? l10n.pluginUiSecretWillRemove
                  : l10n.pluginUiSecretWillSave)
            : stored
            ? l10n.pluginUiSecretSavedRetain
            : l10n.pluginUiSecretSavePrivately;
        final helper = {
          if (field.hint?.trim().isNotEmpty == true) field.hint!,
          status,
        }.join('\n');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              enabled: enabled,
              obscureText: true,
              decoration: InputDecoration(
                labelText: label,
                helperText: helper,
                helperMaxLines: 6,
              ),
              onChanged: (value) {
                _editing = true;
                change(value);
                _editing = false;
              },
            ),
            if (stored)
              TextButton(
                onPressed: enabled
                    ? () {
                        _controller.clear();
                        change('');
                      }
                    : null,
                child: Text(l10n.pluginUiRemoveSavedCredential),
              ),
          ],
        );
      case PluginSettingType.number:
      case PluginSettingType.text:
        return TextField(
          controller: _controller,
          enabled: enabled,
          minLines: 1,
          maxLines: field.type == PluginSettingType.number ? 1 : 4,
          keyboardType: field.type == PluginSettingType.number
              ? const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                )
              : TextInputType.multiline,
          decoration: InputDecoration(
            labelText: label,
            helperText: field.hint,
            helperMaxLines: 4,
          ),
          onChanged: (value) {
            _editing = true;
            change(
              field.type == PluginSettingType.number
                  ? (value.isEmpty ? null : num.tryParse(value) ?? value)
                  : value,
            );
            _editing = false;
          },
        );
    }
  }
}
