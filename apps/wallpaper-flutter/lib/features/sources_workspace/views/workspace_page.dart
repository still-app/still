import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/source_instance.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';
import 'source_instance_card.dart';
import 'source_status.dart';

class SourcesWorkspacePage extends StatelessWidget {
  const SourcesWorkspacePage({
    super.key,
    required this.controller,
    this.onOpenPlugins,
    this.onOpenHome,
    this.extensions,
  });
  final SourcesWorkspaceController controller;
  final VoidCallback? onOpenPlugins, onOpenHome;
  final WidgetBuilder? extensions;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final l10n = context.l10n;
      return PageFrame(
        pageKey: 'page-sources',
        title: l10n.navSources,
        description: l10n.sourceWorkspaceDescription,
        actions: [
          if (onOpenHome != null)
            TextButton.icon(
              onPressed: onOpenHome,
              icon: const Icon(Icons.photo_library_outlined),
              label: Text(l10n.sourceBrowseWallpapers),
            ),
          FilledButton.icon(
            onPressed: controller.accepting && !controller.busy
                ? () => _create(context)
                : null,
            icon: const Icon(Icons.add),
            label: Text(l10n.sourceCreate),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SourceStatus(controller: controller, includeBackground: true),
            if (controller.inventoryError case final error?)
              SelectableText(error),
            TextFormField(
              key: const ValueKey('source-instance-search'),
              initialValue: controller.query,
              decoration: InputDecoration(
                labelText: l10n.sourceFindInstance,
                prefixIcon: const Icon(Icons.search),
              ),
              onChanged: controller.setQuery,
            ),
            const SizedBox(height: 20),
            if (extensions != null) extensions!(context),
            if (controller.visibleInstances.isEmpty &&
                (controller.busy || controller.bootstrapping))
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (controller.visibleInstances.isEmpty)
              EmptyPageState(
                icon: Icons.public_outlined,
                title: l10n.sourceNoInstancesFound,
                message: l10n.sourceWorkspaceDescription,
              ),
            for (final instance in controller.visibleInstances)
              Padding(
                key: ValueKey('source-instance-${instance.id}'),
                padding: const EdgeInsets.only(bottom: 18),
                child: _instance(context, instance),
              ),
          ],
        ),
      );
    },
  );

  Widget _instance(BuildContext context, SourceInstance instance) {
    final plugin = controller.pluginById(instance.pluginId);
    if (plugin == null)
      return ListTile(
        title: Text(instance.name),
        subtitle: Text(context.l10n.sourceMissingPlugin(instance.pluginId)),
        trailing: TextButton(
          onPressed: controller.busy
              ? null
              : () async {
                  try {
                    await controller.removeInstance(instance.id);
                  } catch (_) {}
                },
          child: Text(context.l10n.sourceRemove),
        ),
      );
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6, left: 4),
          child: Text(
            plugin.localizedName(localeTag),
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        SourceInstanceCard(
          plugin: plugin,
          instance: instance,
          controller: controller,
        ),
      ],
    );
  }

  Future<void> _create(BuildContext context) async {
    if (controller.plugins.isEmpty) {
      onOpenPlugins?.call();
      return;
    }
    var selected = controller.plugins.first.id;
    await showStillDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocal) => StillGlassDialog(
          title: context.l10n.sourceCreate,
          maxWidth: 420,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: selected,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(
                  labelText: context.l10n.sourcePluginLabel,
                ),
                items: [
                  for (final plugin in controller.plugins)
                    DropdownMenuItem(
                      value: plugin.id,
                      child: Text(
                        plugin.localizedName(
                          Localizations.localeOf(context).toLanguageTag(),
                        ),
                      ),
                    ),
                ],
                onChanged: (id) {
                  if (id != null) setLocal(() => selected = id);
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: ValueKey('new-source-name:$selected'),
                initialValue: controller.creationName(selected),
                decoration: InputDecoration(labelText: context.l10n.sourceName),
                onChanged: (value) =>
                    controller.setCreationName(selected, value),
              ),
              SourceStatus(controller: controller, operationContext: selected),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.l10n.cancel),
            ),
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => FilledButton(
                onPressed: controller.busy || !controller.accepting
                    ? null
                    : () async {
                        try {
                          await controller.createInstance(
                            selected,
                            contentName: context.l10n.sourceNewContent,
                          );
                          if (context.mounted) Navigator.pop(context);
                        } catch (_) {}
                      },
                child: Text(context.l10n.sourceCreate),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
