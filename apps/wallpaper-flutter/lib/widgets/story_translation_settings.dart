import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/story_translation.dart';
import '../services/story_translation_service.dart';
import 'still_glass_switch.dart';

/// The same panel configures official and community text processors. A probe
/// lists models only; it never sends the currently selected photograph/story.
class StoryTranslationSettings extends StatefulWidget {
  const StoryTranslationSettings({
    super.key,
    required this.service,
    this.pluginId,
    this.embedded = false,
  });
  final StoryTranslationService service;
  final String? pluginId;
  final bool embedded;
  @override
  State<StoryTranslationSettings> createState() =>
      _StoryTranslationSettingsState();
}

class _StoryTranslationSettingsState extends State<StoryTranslationSettings> {
  final _endpoint = TextEditingController();
  final _model = TextEditingController();
  final _secret = TextEditingController();
  String? _pluginId, _error, _message;
  String _execution = 'local_service';
  List<String> _models = const [];
  bool _saving = false, _clearSecret = false;
  Map<String, Object?>? _baseline;
  StoryTranslationService get service => widget.service;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await service.load();
      if (!mounted) return;
      _read(
        widget.pluginId == null
            ? service.activePlugin ?? service.plugins.firstOrNull
            : service.plugins.where((p) => p.id == widget.pluginId).firstOrNull,
      );
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  void _read(StoryTranslationPlugin? plugin) {
    _remember();
    setState(() {
      _pluginId = plugin?.id;
      final config =
          plugin?.configuration ?? const StoryTranslationConfiguration();
      final saved = <String, Object?>{
        'execution': config.execution,
        'endpoint': config.endpoint.isEmpty
            ? 'http://127.0.0.1:1234/v1'
            : config.endpoint,
        'model': config.model,
        'secret': '',
        'clearSecret': false,
      };
      _baseline = saved;
      final draft = plugin == null
          ? saved
          : service.formDrafts.restore(plugin.id, saved);
      _execution = draft['execution'] as String;
      _endpoint.text = draft['endpoint'] as String;
      _model.text = draft['model'] as String;
      _secret.text = draft['secret'] as String;
      _clearSecret = draft['clearSecret'] as bool;
      _models = const [];
      _message = null;
    });
  }

  StoryTranslationConfiguration get _config => StoryTranslationConfiguration(
    execution: _execution,
    endpoint: _endpoint.text.trim(),
    model: _model.text.trim(),
  );
  Map<String, Object?> get _values => {
    'execution': _execution,
    'endpoint': _endpoint.text,
    'model': _model.text,
    'secret': _secret.text,
    'clearSecret': _clearSecret,
  };
  void _remember() {
    final id = _pluginId, baseline = _baseline;
    if (id != null && baseline != null) {
      service.formDrafts.remember(id, baseline: baseline, values: _values);
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
      _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save({bool? enabled}) async {
    final id = _pluginId;
    if (id == null) return;
    final submitted = _values;
    await service.configure(
      id,
      enabled: enabled,
      configuration: enabled == false ? null : _config,
      secret: enabled == false
          ? null
          : _clearSecret
          ? ''
          : _secret.text.isEmpty
          ? null
          : _secret.text,
    );
    if (enabled != false) {
      service.formDrafts.committed(id, submitted);
      if (mounted) {
        _secret.clear();
        _clearSecret = false;
        _baseline = _values;
      }
    }
  }

  @override
  void dispose() {
    _remember();
    _endpoint.dispose();
    _model.dispose();
    _secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: service,
    builder: (context, _) {
      final l10n = context.l10n;
      final plugin = service.plugins
          .where((p) => p.id == _pluginId)
          .firstOrNull;
      final busy = _saving;
      if (service.plugins.isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: widget.embedded ? EdgeInsets.zero : const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.embedded)
              Text(
                l10n.storyTranslationTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            if (!widget.embedded) const SizedBox(height: 8),
            Text(l10n.storyTranslationPrivacyHint),
            const SizedBox(height: 12),
            if (widget.pluginId == null)
              DropdownButtonFormField<String>(
                key: ValueKey(_pluginId),
                initialValue: _pluginId,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(
                  labelText: l10n.storyTranslationPluginLabel,
                ),
                items: [
                  for (final plugin in service.plugins)
                    DropdownMenuItem(
                      value: plugin.id,
                      child: Text(
                        plugin.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (id) => _read(
                        service.plugins.where((p) => p.id == id).firstOrNull,
                      ),
              ),
            if (!widget.embedded)
              StillGlassSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.storyTranslationAutoTranslate),
                value: service.activePluginId == _pluginId,
                onChanged: busy || plugin == null
                    ? null
                    : (enabled) => _act(() => _save(enabled: enabled)),
              ),
            DropdownButtonFormField<String>(
              key: ValueKey((_pluginId, _execution)),
              initialValue: _execution,
              isExpanded: true,
              borderRadius: BorderRadius.zero,
              elevation: 0,
              decoration: InputDecoration(
                labelText: l10n.storyTranslationExecutionLocation,
              ),
              items: [
                DropdownMenuItem(
                  value: 'local_service',
                  child: Text(l10n.storyTranslationLocalService),
                ),
                DropdownMenuItem(
                  value: 'api',
                  child: Text(l10n.storyTranslationRemoteApi),
                ),
              ],
              onChanged: busy
                  ? null
                  : (value) => setState(() {
                      _execution = value!;
                      _models = const [];
                    }),
            ),
            const SizedBox(height: 8),
            Text(
              _execution == 'local_service'
                  ? l10n.storyTranslationLocalServiceHint
                  : l10n.storyTranslationRemoteApiHint,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _endpoint,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: l10n.storyTranslationBaseUrl,
                hintText: 'http://127.0.0.1:1234/v1',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _model,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: l10n.storyTranslationModelId,
              ),
            ),
            if (_models.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: ValueKey((_models.join('|'), _model.text)),
                initialValue: _models.contains(_model.text)
                    ? _model.text
                    : null,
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
                    : (value) => setState(() => _model.text = value!),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _secret,
              enabled: !busy,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l10n.storyTranslationApiKey,
                helperText: l10n.storyTranslationApiKeyHint,
                helperMaxLines: 2,
              ),
            ),
            if (plugin?.hasSecret == true)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.storyTranslationRemoveKey),
                value: _clearSecret,
                onChanged: busy
                    ? null
                    : (value) => setState(() => _clearSecret = value ?? false),
              ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: busy || plugin == null
                      ? null
                      : () => _act(() async {
                          await _save();
                          if (mounted)
                            setState(
                              () => _message = l10n.storyTranslationConfigSaved,
                            );
                        }),
                  child: Text(l10n.sourceSave),
                ),
                OutlinedButton(
                  onPressed: busy || plugin == null
                      ? null
                      : () => _act(() async {
                          await _save();
                          final response = await service.probe(_pluginId!);
                          if (!mounted) return;
                          setState(() {
                            _models = (response['models'] as List)
                                .cast<String>();
                            _message = l10n.storyTranslationConnectedNotice;
                          });
                        }),
                  child: Text(l10n.storyTranslationCheckConnection),
                ),
                if (service.busy || _saving)
                  TextButton(
                    onPressed: () => _act(service.cancel),
                    child: Text(l10n.cancel),
                  ),
              ],
            ),
            if (_saving)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_message!),
              ),
            if (_error != null || service.error != null) ...[
              const SizedBox(height: 12),
              SelectableText(
                _error ?? service.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () {
                    service.clearError();
                    setState(() => _error = null);
                  },
                  child: Text(l10n.pluginUiDismiss),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}
