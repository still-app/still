import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/plugin_ui.dart';
import '../../../widgets/content_policy_settings.dart';
import '../../../widgets/pages/image_enhancement_settings.dart';
import '../../../widgets/plugin_ui_page.dart';
import '../../../widgets/still_glass_switch.dart';
import '../../../widgets/story_translation_settings.dart';
import '../controller.dart';
import '../entries.dart';
import '../slots.dart';
import 'text_processor_connection.dart';

/// Capability adapters share one card; product identities never choose a
/// privileged renderer or a second activation/configuration lifecycle.
class PluginCenterConfiguration extends StatefulWidget {
  const PluginCenterConfiguration({
    super.key,
    required this.controller,
    required this.slots,
    required this.entry,
  });
  final PluginsWorkspaceController controller;
  final PluginsWorkspaceSlots slots;
  final PluginCenterEntry entry;
  @override
  State<PluginCenterConfiguration> createState() =>
      _PluginCenterConfigurationState();
}

class _PluginCenterConfigurationState extends State<PluginCenterConfiguration> {
  bool _working = false;
  String? _error;
  PluginUiPageDefinition? get _settingsPage =>
      widget.entry.nativeUi?.interactive == true
      ? widget.entry.nativeUi!.pages
            .where((page) => page.placement == 'settings')
            .firstOrNull
      : null;
  bool get _enabled {
    final owner = widget.controller, entry = widget.entry;
    if (_settingsPage != null) return owner.ui.entry(entry.id)?.enabled == true;
    if (entry.source != null)
      return owner.sourcePluginById(entry.id)?.enabled == true;
    if (entry.widget != null)
      return owner.widgets?.isPluginEnabled(entry.id) == true;
    if (entry.text != null) return owner.translation.activePluginId == entry.id;
    if (entry.nativeUi?.interactive == true)
      return owner.ui.entry(entry.id)?.enabled == true;
    if (entry.processor != null) return owner.processing.isEnabled(entry.id);
    if (entry.policy != null) return owner.policy.isEnabled(entry.id);
    return false;
  }

  bool get _canActivate =>
      widget.entry.source != null ||
      (widget.entry.widget != null && widget.slots.setWidgetEnabled != null) ||
      widget.entry.text != null ||
      widget.entry.nativeUi?.interactive == true ||
      widget.entry.processor != null ||
      widget.entry.policy != null;

  Future<void> _enable(bool value) async {
    final owner = widget.controller, entry = widget.entry;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      if (_settingsPage != null) {
        await owner.ui.setEnabled(entry.id, value);
      } else if (entry.source != null) {
        await widget.slots.setSourceEnabled(entry.id, value);
      } else if (entry.widget != null &&
          widget.slots.setWidgetEnabled != null) {
        await widget.slots.setWidgetEnabled!(entry.id, value);
      } else if (entry.text != null) {
        await owner.translation.configure(entry.id, enabled: value);
        if (entry.nativeUi != null) await owner.ui.load();
      } else if (entry.nativeUi?.interactive == true) {
        await owner.ui.setEnabled(entry.id, value);
      } else if (entry.processor != null) {
        await widget.slots.setProcessorEnabled(entry.id, value);
      } else if (entry.policy != null) {
        await owner.policy.configure(entry.id, enabled: value);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller,
      widget.controller.ui,
      widget.controller.policy,
      widget.controller.translation,
      widget.slots.processingChanges,
      if (widget.slots.widgetsChanges case final listenable?) listenable,
    ]),
    builder: (context, _) => _body(context),
  );

  Widget _body(BuildContext context) {
    final owner = widget.controller, entry = widget.entry;
    final busy =
        _working ||
        owner.busy ||
        (_settingsPage != null && owner.ui.busy(entry.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StillGlassSwitchListTile(
          key: ValueKey('enable-plugin-${entry.id}'),
          contentPadding: EdgeInsets.zero,
          title: Text(context.l10n.pluginUiEnablePlugin),
          value: _enabled,
          onChanged: busy || !_canActivate ? null : _enable,
        ),
        if (_working) const LinearProgressIndicator(),
        const SizedBox(height: 12),
        _configuration(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SelectableText(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }

  Widget _configuration() {
    final owner = widget.controller, entry = widget.entry;
    if (_settingsPage case final page?) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PluginUiPage(
            key: ValueKey('${entry.id}:${page.id}'),
            service: owner.ui,
            pluginId: entry.id,
            pageId: page.id,
            embedded: true,
            configuration: true,
            showTitle: false,
          ),
          if (entry.text != null)
            TextProcessorConnection(
              key: ValueKey('connection-${entry.id}'),
              pluginId: entry.id,
              ui: owner.ui,
              service: owner.translation,
            ),
        ],
      );
    }
    if (entry.source case final plugin?)
      return widget.slots.sourceConfiguration(context, plugin);
    if (entry.widget != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.pluginWidgetEnableHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (widget.slots.onManageWidgets != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: ValueKey('manage-widget-${entry.id}'),
              onPressed: _enabled ? widget.slots.onManageWidgets : null,
              icon: const Icon(Icons.widgets_outlined),
              label: Text(context.l10n.pluginManageInWidgets),
            ),
          ],
        ],
      );
    }
    if (entry.text != null)
      return StoryTranslationSettings(
        key: ValueKey(entry.id),
        service: owner.translation,
        pluginId: entry.id,
        embedded: true,
      );
    if (entry.nativeUi case final ui?) {
      if (ui.interactive) {
        final page =
            ui.pages
                .where((page) => page.placement == 'settings')
                .firstOrNull ??
            ui.pages.firstOrNull;
        if (page != null) {
          final uiWidget = PluginUiPage(
            key: ValueKey('${entry.id}:${page.id}'),
            service: owner.ui,
            pluginId: entry.id,
            pageId: page.id,
            embedded: true,
            configuration: true,
            showTitle: false,
          );
          if (entry.id == 'org.wallpaper.utility.wallpaper-sync' &&
              widget.slots.onManageAccountSync != null) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                uiWidget,
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const ValueKey('manage-wallpaper-sync'),
                  onPressed: _enabled ? widget.slots.onManageAccountSync : null,
                  icon: const Icon(Icons.sync_outlined),
                  label: Text(context.l10n.pluginManageInAccountSync),
                ),
              ],
            );
          }
          return uiWidget;
        }
      }
    }
    if (entry.processor case final processor?) {
      if (processor.enhancement != null)
        return ImageEnhancementSettings(
          processing: owner.processing,
          lifecycle: owner,
          accepting: () => owner.accepting,
          onChanged: widget.slots.refreshEnhancement,
          pluginId: entry.id,
          embedded: true,
        );
      final language = Localizations.localeOf(context).toLanguageTag();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.pluginAvailableOptions,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: 8),
          for (final option in processor.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(option.label(language)),
                  Text(
                    option.description(language),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
        ],
      );
    }
    if (entry.policy != null)
      return ContentPolicySettings(
        controller: owner.policy,
        sources: owner.sources.instances,
        pluginId: entry.id,
        embedded: true,
      );
    return Text(context.l10n.pluginNoConfigFields);
  }
}
