import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../services/library_metadata_service.dart';
import '../../../widgets/pages/page_labels.dart';

/// Edits library-owned text, without mutating the image or its source record.
class DockMetadataEditor extends StatefulWidget {
  const DockMetadataEditor({
    super.key,
    required this.service,
    required this.asset,
    required this.onClose,
  });

  final LibraryMetadataService service;
  final WallpaperAsset asset;
  final VoidCallback onClose;

  @override
  State<DockMetadataEditor> createState() => _DockMetadataEditorState();
}

class _DockMetadataEditorState extends State<DockMetadataEditor> {
  final _controllers = {
    for (final field in LibraryMetadataField.values)
      field: TextEditingController(),
  };
  LibraryMetadataDocument? _document;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _read();
    });
  }

  Future<void> _read({bool keepDraft = false}) async {
    final draft = <LibraryMetadataField, String>{
      if (keepDraft && _document != null)
        for (final field in LibraryMetadataField.values)
          if (_controllers[field]!.text != (_document!.value(field) ?? ''))
            field: _controllers[field]!.text,
    };
    try {
      final document = await widget.service.read(widget.asset);
      if (!mounted) return;
      setState(() {
        _document = document;
        for (final field in LibraryMetadataField.values) {
          _controllers[field]!.text =
              draft[field] ?? document.value(field) ?? '';
        }
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (mounted)
        setState(() {
          _error = error.toString();
          _loading = false;
        });
    }
  }

  Future<void> _save({bool restore = false}) async {
    final document = _document;
    if (document == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (restore) {
        await widget.service.clear(
          widget.asset,
          expectedRevision: document.revision,
        );
      } else {
        await widget.service.save(
          widget.asset,
          patch: {
            for (final field in LibraryMetadataField.values)
              if (_controllers[field]!.text != (document.value(field) ?? ''))
                field:
                    _controllers[field]!.text ==
                        (document.original[field] ?? '')
                    ? null
                    : _controllers[field]!.text,
          },
          expectedRevision: document.revision,
        );
      }
      if (mounted) widget.onClose();
    } catch (error) {
      // Preserve the draft on validation or revision conflict.
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _label(
    BuildContext context,
    LibraryMetadataField field,
  ) => switch (field) {
    LibraryMetadataField.title => context.l10n.imageMetadataTitle,
    LibraryMetadataField.description => context.l10n.imageMetadataDescription,
    LibraryMetadataField.author => context.l10n.imageMetadataAuthor,
    LibraryMetadataField.license => context.l10n.imageMetadataLicense,
    LibraryMetadataField.sourceUri => context.l10n.imageMetadataSource,
    LibraryMetadataField.attributionText => context.l10n.imageMetadataCredit,
  };

  @override
  Widget build(BuildContext context) => Column(
    key: const ValueKey('dock-metadata-editor'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 4, top: 4),
        child: Row(
          children: [
            Expanded(child: Text(context.l10n.editImageInformation)),
            IconButton(
              tooltip: context.l10n.cancel,
              onPressed: _saving ? null : widget.onClose,
              icon: const Icon(Icons.close, size: 20),
            ),
          ],
        ),
      ),
      if (_loading || _saving) const LinearProgressIndicator(),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          children: [
            Text(
              context.l10n.imageMetadataHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            if (_error != null) ...[
              SelectableText(
                widget.service.hasConflict(widget.asset.id)
                    ? context.l10n.imageMetadataConflict
                    : _error!,
                key: const ValueKey('metadata-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              if (widget.service.hasConflict(widget.asset.id))
                TextButton(
                  key: const ValueKey('metadata-reload'),
                  onPressed: () => _read(keepDraft: true),
                  child: Text(context.l10n.imageMetadataReload),
                ),
              if (_document == null)
                TextButton(onPressed: _read, child: Text(context.l10n.refresh)),
              const SizedBox(height: 8),
            ],
            if (_document != null)
              for (final field in LibraryMetadataField.values) ...[
                TextField(
                  key: ValueKey('metadata-${field.name}'),
                  controller: _controllers[field],
                  enabled: !_saving,
                  minLines: 1,
                  maxLines: field == LibraryMetadataField.description ? 5 : 2,
                  decoration: InputDecoration(
                    labelText: _label(context, field),
                  ),
                ),
                const SizedBox(height: 12),
              ],
            SelectableText(
              '${widget.asset.resolution} · ${widget.asset.fileSize}\n${readableFolderPath(widget.asset.assetPath)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          children: [
            TextButton(
              key: const ValueKey('metadata-restore'),
              onPressed:
                  _saving || _document == null || _document!.overrides.isEmpty
                  ? null
                  : () => _save(restore: true),
              child: Text(context.l10n.imageMetadataRestore),
            ),
            FilledButton(
              key: const ValueKey('metadata-save'),
              onPressed: _saving || _document == null ? null : _save,
              child: Text(context.l10n.sourceSave),
            ),
          ],
        ),
      ),
    ],
  );
}
