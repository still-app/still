import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/source_instance.dart';
import '../../../models/source_plugin.dart';
import '../../../theme/still_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/source_setup_guide.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'settings_form.dart';
import 'source_preview_tile.dart';
import 'source_status.dart';

class SourceInstanceCard extends StatelessWidget {
  const SourceInstanceCard({
    super.key,
    required this.plugin,
    required this.instance,
    required this.controller,
  });
  final SourcePlugin plugin;
  final SourceInstance instance;
  final SourcesWorkspaceController controller;

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      /* The workspace presents scoped errors. */
    }
  }

  Future<void> _edit(
    BuildContext context, [
    SourceContent? content,
    bool editContent = false,
  ]) async {
    final saved = await showSourceSettings(
      context,
      controller: controller,
      draft: editContent
          ? controller.contentDraft(
              instance.id,
              contentId: content?.id,
              newContentName: context.l10n.sourceNewContent,
            )
          : controller.instanceDraft(instance.id),
    );
    if (editContent && content == null && saved != true) {
      controller.discardNewContentDraft(instance.id);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final current = controller.instanceById(instance.id);
      if (current == null) return const SizedBox.shrink();
      final enabled = controller.accepting && !controller.busy;
      final page = controller.previews.page(current.id);
      final guide = plugin.setupGuide;
      final alternatives = {
        if (guide != null && guide.credentialGroups.length > 1)
          for (final group in guide.credentialGroups) ...group,
      };
      final missing = {
        for (final content in current.contents.where((c) => c.enabled))
          ...current
              .missingSettings(plugin, content)
              .where((f) => !alternatives.contains(f.id))
              .map((f) => f.label),
      };
      return StillSurfaceCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    current.name,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                StillGlassSwitch(
                  key: ValueKey('source-enabled-${current.id}'),
                  value: current.enabled,
                  onChanged: enabled
                      ? (value) => _run(
                          () =>
                              controller.setInstanceEnabled(current.id, value),
                        )
                      : null,
                ),
                IconButton(
                  tooltip: context.l10n.sourceSettings,
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: enabled ? () => _edit(context) : null,
                ),
                IconButton(
                  tooltip: context.l10n.sourceRemove,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: enabled
                      ? () async {
                          final confirmed = await showStillConfirmDialog(
                            context: context,
                            title: context.l10n.sourceRemove,
                            content: Text(current.name),
                            cancelLabel: context.l10n.cancel,
                            confirmLabel: context.l10n.sourceRemove,
                            destructive: true,
                          );
                          if (confirmed) {
                            await _run(
                              () => controller.removeInstance(current.id),
                            );
                          }
                        }
                      : null,
                ),
              ],
            ),
            if (!plugin.enabled)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(context.l10n.sourcePluginDisabledNotice),
              ),
            SourceStatus(controller: controller, operationContext: current.id),
            if (guide != null)
              SourceSetupGuidePanel(
                guide: guide,
                ready: guide.credentialsReady(
                  current.config,
                  current.configuredSecrets,
                ),
                busy: !enabled,
                onSettings: () => _edit(context),
                onTest: current.contents.isEmpty
                    ? null
                    : () => _run(
                        () => controller.preview(
                          current.id,
                          current.contents.first.id,
                          testConnection: true,
                        ),
                      ),
              ),
            if (missing.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  context.l10n.sourceSetupRequired(missing.join(', ')),
                ),
                trailing: TextButton(
                  onPressed: enabled ? () => _edit(context) : null,
                  child: Text(context.l10n.sourceSettings),
                ),
              ),
            if (plugin.localFolders) ...[
              for (final folder in current.folders)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(folderDisplayName(folder)),
                  subtitle: Tooltip(
                    message: readableFolderPath(folder),
                    child: SelectableText(
                      readableFolderPath(folder),
                      maxLines: 2,
                    ),
                  ),
                  trailing: Wrap(
                    children: [
                      IconButton(
                        tooltip: context.l10n.sourceRescan,
                        icon: const Icon(Icons.refresh),
                        onPressed: enabled && plugin.enabled
                            ? () => _run(
                                () =>
                                    controller.rescanFolder(current.id, folder),
                              )
                            : null,
                      ),
                      IconButton(
                        tooltip: context.l10n.sourceRemoveFolder,
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: enabled
                            ? () => _run(
                                () =>
                                    controller.removeFolder(current.id, folder),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              TextButton.icon(
                icon: const Icon(Icons.create_new_folder_outlined),
                label: Text(context.l10n.sourceAddFolder),
                onPressed: enabled && plugin.enabled
                    ? () => _run(() => controller.addFolder(current.id))
                    : null,
              ),
            ] else ...[
              for (final content in current.contents)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(content.name),
                  subtitle: Text(
                    content.enabled
                        ? context.l10n.sourceEnabled
                        : context.l10n.sourceDisabled,
                  ),
                  trailing: Wrap(
                    children: [
                      TextButton(
                        onPressed: enabled
                            ? () => _run(
                                () =>
                                    controller.preview(current.id, content.id),
                              )
                            : null,
                        child: Text(context.l10n.sourcePreview),
                      ),
                      IconButton(
                        tooltip: context.l10n.sourceContentSettings,
                        icon: const Icon(Icons.edit_outlined),
                        onPressed: enabled
                            ? () => _edit(context, content, true)
                            : null,
                      ),
                      IconButton(
                        tooltip: context.l10n.sourceRemoveContent,
                        icon: const Icon(Icons.delete_outline),
                        onPressed: enabled
                            ? () async {
                                final confirmed = await showStillConfirmDialog(
                                  context: context,
                                  title: context.l10n.sourceRemoveContent,
                                  content: Text(content.name),
                                  cancelLabel: context.l10n.cancel,
                                  confirmLabel:
                                      context.l10n.sourceRemoveContent,
                                  destructive: true,
                                );
                                if (confirmed) {
                                  await _run(
                                    () => controller.removeContent(
                                      current.id,
                                      content.id,
                                    ),
                                  );
                                }
                              }
                            : null,
                      ),
                    ],
                  ),
                ),
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: Text(context.l10n.sourceAddContent),
                onPressed: enabled ? () => _edit(context, null, true) : null,
              ),
            ],
            if (page != null) ...[
              if (page.connectionTest)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(context.l10n.sourceConnectionVerified),
                ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final item in page.items)
                    SourcePreviewTile(
                      key: ValueKey('${page.token}:${item['id']}'),
                      controller: controller,
                      instanceId: current.id,
                      page: page,
                      item: item,
                    ),
                ],
              ),
              if (page.items.isEmpty) Text(context.l10n.sourceNoContent),
              if (page.cursor case final cursor?)
                TextButton(
                  onPressed: enabled
                      ? () => _run(
                          () => controller.preview(
                            current.id,
                            page.contentId,
                            cursor: cursor,
                          ),
                        )
                      : null,
                  child: Text(context.l10n.sourceNextPage),
                ),
            ],
          ],
        ),
      );
    },
  );
}
