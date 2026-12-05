import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../services/external_link.dart';
import '../controller.dart';
import '../presentation/slots.dart';
import 'dock_display_targets.dart';
import 'dock_image_fit.dart';
import 'dock_image_story.dart';
import 'dock_metadata_editor.dart';

enum DockPanel { displays, imageFit, metadata }

/// Reading & expandable controls pane on the right (or bottom on narrow widths)
/// of the Dock. Listens only to [controller.selectedAssetListenable] and the
/// local [panelListenable] so image/playback ticks never rebuild story prose.
class DockReadingPane extends StatelessWidget {
  const DockReadingPane({
    super.key,
    required this.controller,
    required this.actions,
    required this.preview,
    required this.slots,
    required this.panelListenable,
    required this.onTogglePanel,
    required this.onClosePanel,
  });

  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;
  final ValueListenable<DockPanel?> panelListenable;
  final ValueChanged<DockPanel> onTogglePanel;
  final VoidCallback onClosePanel;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xFF20252A).withValues(alpha: .72),
    child: ListenableBuilder(
      listenable: Listenable.merge([
        controller.selectedAssetListenable,
        panelListenable,
      ]),
      builder: (context, _) {
        final asset = controller.selectedAssetListenable.value;
        if (asset == null) return const SizedBox.shrink();
        final panel = panelListenable.value;
        if (panel == DockPanel.metadata) {
          return DockMetadataEditor(
            key: ValueKey(('metadata-editor', asset.id)),
            service: controller.metadata,
            asset: asset,
            onClose: onClosePanel,
          );
        }
        if (panel == DockPanel.imageFit) {
          return DockImageFitPanel(
            preview: preview,
            asset: asset,
            actions: actions,
            onClose: onClosePanel,
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: panel == null ? 1 : 4,
              child: DockImageStory(
                asset: asset,
                storyBody: slots.storyBody,
                sourceEntry: _sourceEntry(context, asset),
                onEdit: controller.metadata.available
                    ? () => onTogglePanel(DockPanel.metadata)
                    : null,
                onTagTap: (tag) {
                  final current = controller.view;
                  controller.setQuery(
                    current.query.copyWith(search: tag),
                    view: current.activeView,
                  );
                  controller.setSearchOpen(true);
                },
              ),
            ),
            if (panel == DockPanel.displays)
              Expanded(
                flex: 5,
                child: DockDisplayTargets(
                  actions: actions,
                  preview: preview,
                  asset: asset,
                  onClose: onClosePanel,
                ),
              ),
          ],
        );
      },
    ),
  );

  Widget _sourceEntry(BuildContext context, WallpaperAsset asset) {
    if (slots.sourceBadge case final buildEntry?) {
      return buildEntry(context, asset);
    }
    final uri = Uri.tryParse(asset.sourceUri);
    final hasOriginal =
        uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    final label = asset.source == WallpaperSource.local
        ? context.l10n.localSource
        : asset.source.label;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.landscape_outlined, size: 20),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        if (hasOriginal) ...[
          const SizedBox(width: 6),
          const Icon(Icons.open_in_new, size: 14),
        ],
      ],
    );
    if (!hasOriginal) return content;
    return Tooltip(
      message: context.l10n.goToSource,
      child: TextButton(
        key: const ValueKey('go-to-source-button'),
        onPressed: () => ExternalLink.open(asset.sourceUri),
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          alignment: Alignment.centerLeft,
          minimumSize: const Size(0, 32),
        ),
        child: content,
      ),
    );
  }
}
