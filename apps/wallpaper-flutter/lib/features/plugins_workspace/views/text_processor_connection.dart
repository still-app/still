import 'package:collection/collection.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/plugin_ui_service.dart';
import '../../../services/story_translation_service.dart';

/// Compatibility preparation for the existing text-transport capability. All
/// editable configuration and credentials remain owned by the declared UI.
/// A probe lists available models; it never submits a photograph or story.
class TextProcessorConnection extends StatefulWidget {
  const TextProcessorConnection({
    super.key,
    required this.pluginId,
    required this.ui,
    required this.service,
  });
  final String pluginId;
  final PluginUiService ui;
  final StoryTranslationService service;
  @override
  State<TextProcessorConnection> createState() =>
      _TextProcessorConnectionState();
}

class _TextProcessorConnectionState extends State<TextProcessorConnection> {
  bool _checking = false;
  List<String> _models = const [];
  String? _message, _error, _revision;
  Map<String, Object?>? _testedConfig;
  static const _equal = DeepCollectionEquality();

  bool get _current =>
      !widget.ui.dirty(widget.pluginId) &&
      _revision == widget.ui.entry(widget.pluginId)?.revision &&
      _equal.equals(_testedConfig, widget.ui.draft(widget.pluginId));

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _models = const [];
      _message = _error = null;
    });
    try {
      await widget.ui.save(widget.pluginId);
      final revision = widget.ui.entry(widget.pluginId)?.revision;
      final config = Map<String, Object?>.of(widget.ui.draft(widget.pluginId));
      final response = await widget.service.probe(widget.pluginId);
      if (!mounted) return;
      _revision = revision;
      _testedConfig = config;
      if (_current) {
        setState(() {
          _models = (response['models'] as List).cast<String>();
          _message = context.l10n.storyTranslationConnectedNotice;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.ui,
    builder: (context, _) {
      final l10n = context.l10n;
      final busy = _checking || widget.ui.busy(widget.pluginId);
      final model = widget.ui.draft(widget.pluginId)['model'];
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : _check,
                  child: Text(l10n.storyTranslationCheckConnection),
                ),
                if (_checking)
                  TextButton(
                    onPressed: widget.service.cancel,
                    child: Text(l10n.cancel),
                  ),
              ],
            ),
            if (_checking) const LinearProgressIndicator(),
            if (_current && _models.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: ValueKey((_models.join('|'), model)),
                initialValue: _models.contains(model) ? model as String : null,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(
                  labelText: l10n.storyTranslationReturnedModels,
                ),
                items: [
                  for (final model in _models)
                    DropdownMenuItem(
                      value: model,
                      child: Text(model, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (model) => widget.ui.updateField(
                        widget.pluginId,
                        'model',
                        model,
                      ),
              ),
            ],
            if (_current && _message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_message!),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SelectableText(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      );
    },
  );
}
