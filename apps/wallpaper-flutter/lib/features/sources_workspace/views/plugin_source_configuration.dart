import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../controller.dart';
import 'settings_form.dart';
import 'source_status.dart';

/// Card and source page borrow the same draft; hiding the card never clears it.
class SourcePluginConfiguration extends StatelessWidget {
  const SourcePluginConfiguration({
    super.key,
    required this.controller,
    required this.pluginId,
    this.onManage,
  });
  final SourcesWorkspaceController controller;
  final String pluginId;
  final VoidCallback? onManage;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final plugin = controller.pluginById(pluginId);
      if (plugin == null) return const SizedBox.shrink();
      final instances = controller.instances.where(
        (i) => i.pluginId == pluginId,
      );
      final current = controller.selectedInstance(pluginId);
      final enabled = controller.accepting && !controller.busy;
      final l10n = context.l10n;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SourceStatus(
            controller: controller,
            operationContext: current?.id ?? pluginId,
            includeBackground: true,
          ),
          if (current != null) ...[
            DropdownButtonFormField<String>(
              key: ValueKey('source-instance-selector:${current.id}'),
              initialValue: current.id,
              isExpanded: true,
              borderRadius: BorderRadius.zero,
              elevation: 0,
              decoration: InputDecoration(
                labelText: l10n.sourceConfigureInstance,
              ),
              items: [
                for (final instance in instances)
                  DropdownMenuItem(
                    value: instance.id,
                    child: Text(instance.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: enabled
                  ? (id) {
                      if (id != null) controller.selectInstance(pluginId, id);
                    }
                  : null,
            ),
            const SizedBox(height: 12),
            SourceSettingsForm(
              key: ValueKey('source-draft:${current.id}'),
              controller: controller,
              draft: controller.instanceDraft(current.id),
            ),
          ] else ...[
            TextFormField(
              key: ValueKey('create-source-name:$pluginId'),
              initialValue: controller.creationName(pluginId),
              onChanged: (value) => controller.setCreationName(pluginId, value),
              enabled: enabled,
              decoration: InputDecoration(
                labelText: context.l10n.sourceName,
                hintText: plugin.localizedName(
                  Localizations.localeOf(context).toLanguageTag(),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: enabled
                    ? () async {
                        try {
                          await controller.createInstance(
                            pluginId,
                            contentName: context.l10n.sourceNewContent,
                          );
                        } catch (_) {}
                      }
                    : null,
                icon: const Icon(Icons.add),
                label: Text(context.l10n.sourceCreate),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onManage,
              icon: const Icon(Icons.arrow_forward),
              label: Text(l10n.sourceManageInstances),
            ),
          ),
        ],
      );
    },
  );
}
