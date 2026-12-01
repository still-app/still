import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/source_plugin.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/external_link.dart';

/// Source identity supplied by the composition root. This widget neither
/// resolves plugins nor owns the gallery, source manager or navigation.
class SourceBadge extends StatelessWidget {
  const SourceBadge({super.key, required this.asset, this.plugin});

  final WallpaperAsset asset;
  final SourcePlugin? plugin;

  @override
  Widget build(BuildContext context) {
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    final sourceLabel = asset.source == WallpaperSource.local
        ? context.l10n.localSource
        : asset.source.label.isEmpty || asset.source.label == asset.source.name
        ? plugin?.localizedName(localeTag) ?? asset.source.label
        : asset.source.label;
    final uri = Uri.tryParse(asset.sourceUri);
    final hasOriginal =
        uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (plugin case final source?)
          Image.memory(source.logoBytes, width: 20, height: 20)
        else
          const Icon(Icons.landscape_outlined, size: 20),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            sourceLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
