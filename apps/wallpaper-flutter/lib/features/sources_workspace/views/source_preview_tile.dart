import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/wallpaper_image.dart';
import '../controller.dart';

class SourcePreviewTile extends StatefulWidget {
  const SourcePreviewTile({
    super.key,
    required this.controller,
    required this.instanceId,
    required this.page,
    required this.item,
  });
  final SourcesWorkspaceController controller;
  final String instanceId;
  final SourcePreviewPage page;
  final Map<String, Object?> item;
  @override
  State<SourcePreviewTile> createState() => SourcePreviewTileState();
}

class SourcePreviewTileState extends State<SourcePreviewTile> {
  late Future<String?> _path;
  @override
  void initState() {
    super.initState();
    _path = Future.microtask(_load);
  }

  Future<String?> _load({bool retry = false}) =>
      widget.controller.previews.image(
        widget.instanceId,
        widget.page,
        widget.item['id']! as String,
        retry: retry,
      );

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 200,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 16 / 10,
          child: FutureBuilder<String?>(
            future: _path,
            builder: (context, snapshot) {
              if (snapshot.hasError)
                return Tooltip(
                  message: snapshot.error.toString(),
                  child: Center(
                    child: TextButton.icon(
                      onPressed: () =>
                          setState(() => _path = _load(retry: true)),
                      icon: const Icon(Icons.refresh),
                      label: Text(context.l10n.sourcePreviewRetry),
                    ),
                  ),
                );
              final path = snapshot.data;
              if (path == null)
                return const Center(child: CircularProgressIndicator());
              return WallpaperImage(
                path: path,
                revision: widget.page.token,
                cacheWidth: 480,
                fit: BoxFit.cover,
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        Text(
          widget.item['title'] as String? ?? widget.item['id']! as String,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );
}
