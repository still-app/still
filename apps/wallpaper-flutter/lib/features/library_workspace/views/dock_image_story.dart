import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../models/wallpaper_story.dart';
import '../../../services/image_exif_reader.dart';
import '../presentation/slots.dart';

/// Displays wallpaper title, credit, story/personal note and real EXIF values.
/// Uses a single [SelectionArea] over lightweight
/// [Text] leaves and reuses its [ScrollController] across asset switches to
/// avoid destroying ~180 EditableText elements per click.
class DockImageStory extends StatefulWidget {
  const DockImageStory({
    super.key,
    required this.asset,
    required this.sourceEntry,
    this.storyBody,
    this.onEdit,
    this.onTagTap,
  });
  final WallpaperAsset asset;
  final Widget sourceEntry;
  final LibraryStoryBodyBuilder? storyBody;
  final VoidCallback? onEdit;
  final ValueChanged<String>? onTagTap;

  @override
  State<DockImageStory> createState() => DockImageStoryState();
}

class DockImageStoryState extends State<DockImageStory> {
  final _scroll = ScrollController();
  LocalPhotoExif? _exif;

  @override
  void initState() {
    super.initState();
    _exif = LocalPhotoExif.peekCached(widget.asset.assetPath);
    if (_exif == null) _loadExif();
  }

  @override
  void didUpdateWidget(DockImageStory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id && _scroll.hasClients) {
      _scroll.jumpTo(0);
    }
    if (oldWidget.asset.assetPath != widget.asset.assetPath) {
      _exif = LocalPhotoExif.peekCached(widget.asset.assetPath);
      if (_exif == null) _loadExif();
    }
  }

  Future<void> _loadExif() async {
    final path = widget.asset.assetPath;
    final exif = await LocalPhotoExif.readFile(path);
    if (mounted && widget.asset.assetPath == path && exif != null) {
      setState(() => _exif = exif);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _body(BuildContext context, WallpaperAsset asset, String prose) {
    final original = Text(
      prose,
      style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.65),
    );
    return widget.storyBody?.call(context, asset, original) ?? original;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final asset = widget.asset;
    final story = WallpaperStory.fromAsset(asset);
    final author = asset.author.trim();
    final license = asset.license.trim();
    final prose = story.body;
    final suppliedCredit = story.credit;
    final exifChips = _exif?.chips ?? const <String>[];
    final reading = SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Scrollbar(
              controller: _scroll,
              thumbVisibility: true,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            asset.title,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontSize: 22,
                              height: 1.25,
                            ),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('edit-image-information'),
                          tooltip: context.l10n.editImageInformation,
                          onPressed: widget.onEdit,
                          icon: const Icon(Icons.edit_outlined, size: 20),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    widget.sourceEntry,
                    if (author.isNotEmpty &&
                        author != 'localFile' &&
                        !suppliedCredit.contains(author)) ...[
                      const SizedBox(height: 10),
                      Text(author, style: theme.textTheme.bodyMedium),
                    ],
                    if (suppliedCredit.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        suppliedCredit,
                        style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                      ),
                    ],
                    if (prose.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      _body(context, asset, prose),
                    ],
                    if (exifChips.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        exifChips.join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                      ),
                    ],
                    if (asset.tags.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in asset.tags.take(8))
                            InkWell(
                              onTap: widget.onTagTap == null
                                  ? null
                                  : () => widget.onTagTap!(tag),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.16),
                                  ),
                                ),
                                child: Text(
                                  '#$tag',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: Colors.white.withValues(alpha: 0.86),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (license.isNotEmpty && license != 'userManaged') ...[
                      const SizedBox(height: 12),
                      Text(license, style: theme.textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return KeyedSubtree(
      key: const ValueKey('image-information-panel'),
      child: reading,
    );
  }
}
