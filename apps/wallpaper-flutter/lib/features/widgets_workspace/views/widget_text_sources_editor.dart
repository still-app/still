import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/plugin_ui.dart';
import '../../../models/widget_plugin.dart';
import '../../../models/widget_text_input.dart';
import '../../../services/window_control.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';

/// Edits the host's portable text-source contract. Providers decide which slots
/// exist and when they are active; this view has no provider-specific branches.
class WidgetTextSourcesEditor extends StatefulWidget {
  const WidgetTextSourcesEditor({
    super.key,
    required this.controller,
    required this.instance,
    required this.plugin,
  });
  final WidgetsWorkspaceController controller;
  final WidgetInstance instance;
  final WidgetPluginDescriptor plugin;
  @override
  State<WidgetTextSourcesEditor> createState() =>
      _WidgetTextSourcesEditorState();
}

class _WidgetTextSourcesEditorState extends State<WidgetTextSourcesEditor> {
  bool _busy = false;
  String? _error;

  @override
  void didUpdateWidget(covariant WidgetTextSourcesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.instance.id != widget.instance.id) _error = null;
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (failure) {
      if (mounted) {
        setState(() => _error = _reason(failure));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(
    WidgetTextInputDefinition input, [
    WidgetTextSource? source,
  ]) async {
    await showStillDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _SourceDialog(
        input: input,
        source: source,
        onSave: (edited) => widget.controller.saveTextSource(
          widget.instance.id,
          input.key,
          edited,
        ),
        newId: widget.controller.newTextSourceId,
      ),
    );
  }

  Future<void> _import(WidgetTextInputDefinition input) async {
    String? path;
    await _run(() async {
      path = await WindowControl.pickFile(
        title: context.l10n.widgetTextImportFile,
        extensions: _extensions(input.formats),
      );
      if (path == null || !mounted) return;
      final file = _basename(path!);
      final extension = file.split('.').last.toLowerCase();
      final format = switch (extension) {
        'json' => 'json',
        'atom' => 'atom',
        'txt' || 'md' => 'text',
        'rss' => 'rss',
        'xml' => input.formats.contains('rss') ? 'rss' : 'atom',
        _ => '',
      };
      if (!input.formats.contains(format))
        throw FormatException(context.l10n.widgetTextUnsupportedFormat);
      try {
        await widget.controller.importTextSource(
          widget.instance.id,
          input,
          path!,
          format,
          file,
        );
      } catch (failure) {
        throw StateError(failure.toString().replaceAll(path!, file));
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final instance =
          widget.controller.instances
              .where((item) => item.id == widget.instance.id)
              .firstOrNull ??
          widget.instance;
      final inputs = widget.plugin.textInputs
          .where((input) => input.active(instance.config))
          .toList();
      if (inputs.isEmpty) return const SizedBox.shrink();
      final l10n = context.l10n;
      final enabled =
          !_busy && !widget.controller.busy && widget.controller.accepting;
      final statuses = {
        for (final status in widget.controller.sourceStatusesFor(instance.id))
          status.id: status,
      };
      final sourceIds = {
        for (final sources in instance.textSources.values)
          for (final source in sources) source.id,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final input in inputs) ...[
            Text(
              pluginUiText(
                input.label,
                Localizations.localeOf(context).toLanguageTag(),
              ),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            for (final source
                in instance.textSources[input.key] ?? <WidgetTextSource>[]) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          source.type == 'remote'
                              ? Icons.rss_feed
                              : Icons.description_outlined,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            source.label,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        IconButton(
                          key: ValueKey('text-source-edit-${source.id}'),
                          tooltip: l10n.edit,
                          onPressed: enabled
                              ? () => unawaited(_edit(input, source))
                              : null,
                          icon: const Icon(Icons.edit_outlined, size: 18),
                        ),
                        IconButton(
                          key: ValueKey('text-source-delete-${source.id}'),
                          tooltip: l10n.delete,
                          onPressed: enabled
                              ? () => unawaited(
                                  _run(
                                    () => widget.controller.removeTextSource(
                                      instance.id,
                                      input.key,
                                      source.id,
                                    ),
                                  ),
                                )
                              : null,
                          icon: const Icon(Icons.delete_outline, size: 18),
                        ),
                      ],
                    ),
                    if (source.type == 'remote')
                      Text(
                        source.url,
                        textDirection: TextDirection.ltr,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    Text(
                      source.type == 'imported'
                          ? l10n.widgetTextEntryCount(source.entries.length)
                          : statuses[source.id] == null
                          ? l10n.widgetTextPending
                          : l10n.widgetTextEntryCount(
                              statuses[source.id]!.count,
                            ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (statuses[source.id]?.stale == true)
                      Text(
                        l10n.widgetTextStale,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (statuses[source.id]?.error case final error?)
                      Text(
                        l10n.widgetTextFailure(_reason(error)),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    if (source.type == 'remote')
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed:
                              enabled &&
                                  instance.enabled &&
                                  widget.controller.isPluginEnabled(
                                    instance.pluginId,
                                  )
                              ? () => unawaited(
                                  _run(
                                    () => widget.controller.refreshInstance(
                                      instance.id,
                                    ),
                                  ),
                                )
                              : null,
                          icon: const Icon(Icons.refresh, size: 16),
                          label: Text(l10n.refresh),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (input.allowRemote)
                  TextButton.icon(
                    key: ValueKey('text-source-add-${input.key}'),
                    onPressed: enabled ? () => unawaited(_edit(input)) : null,
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(l10n.widgetTextAddRemote),
                  ),
                if (input.allowImport)
                  TextButton.icon(
                    key: ValueKey('text-source-import-${input.key}'),
                    onPressed: enabled ? () => unawaited(_import(input)) : null,
                    icon: const Icon(Icons.file_open_outlined, size: 18),
                    label: Text(l10n.widgetTextImportFile),
                  ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(
                l10n.widgetTextFormatHelp,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              childrenPadding: const EdgeInsets.only(bottom: 12),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    l10n.widgetTextFormatGuide(
                      input.maxEntries,
                      (input.maxBytes / 1024).floor(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    '[{"text":"…","author":"…","source":"…","source_url":"https://example.org"}]',
                    textDirection: TextDirection.ltr,
                  ),
                ),
                const SizedBox(height: 8),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    '… — … | … | https://example.org',
                    textDirection: TextDirection.ltr,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          for (final status in statuses.values.where(
            (status) => !sourceIds.contains(status.id) && status.error != null,
          ))
            Text(
              l10n.widgetTextFailure(_reason(status.error!)),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                l10n.widgetTextFailure(error),
                key: const ValueKey('text-source-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      );
    },
  );
}

class _SourceDialog extends StatefulWidget {
  const _SourceDialog({
    required this.input,
    required this.source,
    required this.onSave,
    required this.newId,
  });
  final WidgetTextInputDefinition input;
  final WidgetTextSource? source;
  final Future<void> Function(WidgetTextSource) onSave;
  final String Function() newId;
  @override
  State<_SourceDialog> createState() => _SourceDialogState();
}

class _SourceDialogState extends State<_SourceDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name, _url, _seconds;
  late final String _id;
  late String _format;
  bool _saving = false;
  String? _error;
  bool get _remote => widget.source?.type != 'imported';
  @override
  void initState() {
    super.initState();
    _id = widget.source?.id ?? widget.newId();
    _name = TextEditingController(text: widget.source?.label ?? '');
    _url = TextEditingController(text: widget.source?.url ?? '');
    _seconds = TextEditingController(
      text: '${widget.source?.refreshSeconds ?? 3600}',
    );
    _format = widget.input.formats.contains(widget.source?.format)
        ? widget.source!.format
        : widget.input.formats.first;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _seconds.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final source = WidgetTextSource(
      type: _remote ? 'remote' : 'imported',
      id: _id,
      label: _name.text.trim(),
      url: _url.text.trim(),
      format: _format,
      refreshSeconds: int.tryParse(_seconds.text.trim()) ?? 3600,
      entries: widget.source?.entries ?? const [],
    );
    try {
      await widget.onSave(source);
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (mounted)
        setState(() {
          _saving = false;
          _error = _reason(failure);
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope(
      canPop: !_saving,
      child: StillGlassDialog(
        title: _remote
            ? l10n.widgetTextRemoteTitle
            : l10n.widgetTextImportedTitle,
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const ValueKey('text-source-name'),
                controller: _name,
                enabled: !_saving,
                autofocus: true,
                decoration: InputDecoration(labelText: l10n.sourceName),
                validator: (value) =>
                    value == null ||
                        value.trim().isEmpty ||
                        utf8.encode(value.trim()).length > 200
                    ? l10n.widgetTextNameValidation
                    : null,
              ),
              if (_remote) ...[
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('text-source-url'),
                  controller: _url,
                  enabled: !_saving,
                  keyboardType: TextInputType.url,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: l10n.widgetTextUrl,
                    helperText: l10n.widgetTextPublicUrlHint,
                    helperMaxLines: 4,
                  ),
                  validator: (value) => _validPublicUrl(value ?? '')
                      ? null
                      : l10n.widgetTextInvalidUrl,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('text-source-format'),
                  initialValue: _format,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  decoration: InputDecoration(labelText: l10n.widgetTextFormat),
                  items: [
                    for (final format in widget.input.formats)
                      DropdownMenuItem(
                        value: format,
                        child: Text(
                          format == 'text' ? 'TXT' : format.toUpperCase(),
                        ),
                      ),
                  ],
                  onChanged: _saving
                      ? null
                      : (value) {
                          if (value != null) setState(() => _format = value);
                        },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('text-source-seconds'),
                  controller: _seconds,
                  enabled: !_saving,
                  keyboardType: TextInputType.number,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: l10n.widgetTextRefreshSeconds,
                  ),
                  validator: (value) {
                    final parsed = int.tryParse(value?.trim() ?? '');
                    return parsed == null || parsed < 60 || parsed > 86400
                        ? l10n.widgetTextIntervalValidation
                        : null;
                  },
                ),
              ],
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    l10n.widgetTextFailure(error),
                    key: const ValueKey('text-source-dialog-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (_saving)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('text-source-save'),
            onPressed: _saving ? null : _save,
            child: Text(l10n.saveConfiguration),
          ),
        ],
      ),
    );
  }
}

bool _validPublicUrl(String value) {
  try {
    final uri = Uri.tryParse(value.trim());
    const keys = {
      'token',
      'access_token',
      'api_key',
      'apikey',
      'key',
      'secret',
      'password',
      'authorization',
      'signature',
    };
    return value.length <= 4096 &&
        uri != null &&
        ['http', 'https'].contains(uri.scheme) &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        !uri.queryParameters.keys.any(
          (key) => keys.contains(key.toLowerCase()),
        );
  } on FormatException {
    return false;
  }
}

String _reason(Object error) => error.toString().replaceFirst(
  RegExp(r'^(?:(?:Bad state|FormatException|Exception):\s*)+'),
  '',
);

String _basename(String path) => path.split(RegExp(r'[/\\]')).last;

List<String> _extensions(List<String> formats) => [
  if (formats.contains('text')) ...['txt', 'md'],
  if (formats.contains('json')) 'json',
  if (formats.contains('rss')) 'rss',
  if (formats.contains('atom')) 'atom',
  if (formats.contains('rss') || formats.contains('atom')) 'xml',
];
