import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/image_processor.dart';
import '../../models/plugin_catalog_entry.dart';
import '../../services/image_enhancement_service.dart';
import '../../services/image_processing_service.dart';
import '../../services/window_control.dart';
import '../still_glass_switch.dart';
import 'enhancement_device_settings.dart';
import 'page_components.dart';

const _customSentinel = '__custom__';

List<(String, String)> _visibleAccelerators(Map status, String current) {
  final hw = status['hardware'] as Map?;
  final hasNpu = (hw?['npus'] as List?)?.isNotEmpty ?? false;
  final hasTpu = (hw?['tpus'] as List?)?.isNotEmpty ?? false;
  return [
    ('auto', 'Auto'),
    ('gpu', 'GPU'),
    if (hasNpu || current == 'npu') ('npu', 'NPU'),
    if (hasTpu || current == 'tpu') ('tpu', 'TPU'),
    ('cpu', 'CPU'),
  ];
}

class ImageEnhancementSettings extends StatelessWidget {
  const ImageEnhancementSettings({
    super.key,
    required this.processing,
    required this.lifecycle,
    required this.accepting,
    required this.onChanged,
    this.pluginId,
    this.embedded = false,
  });
  final ImageProcessingService processing;
  final Listenable lifecycle;
  final bool Function() accepting;
  final Future<void> Function(String) onChanged;
  final String? pluginId;
  final bool embedded;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final plugin in processing.plugins.where(
        (p) => p.enhancement != null && (pluginId == null || p.id == pluginId),
      ))
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _EnhancementPanel(
            key: ValueKey(plugin.id),
            processing: processing,
            lifecycle: lifecycle,
            accepting: accepting,
            onChanged: onChanged,
            plugin: plugin,
            embedded: embedded,
          ),
        ),
    ],
  );
}

class EnhancementTaskStatus extends StatelessWidget {
  const EnhancementTaskStatus({
    super.key,
    required this.service,
    required this.pluginId,
  });
  final ImageEnhancementService service;
  final String pluginId;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: service,
    builder: (context, _) {
      if (!service.busy(pluginId)) return const SizedBox.shrink();
      final l = context.l10n;
      final status = service.progress[pluginId];
      final stage = switch (status?['stage']) {
        'downloading' => l.enhanceDownloading,
        'extracting' => l.enhanceExtracting,
        'inference' => l.enhanceInference,
        'outpainting' => l.enhanceOutpainting,
        'saving' => l.enhanceSaving,
        _ => l.enhancePreparing,
      };
      final fraction = (status?['fraction'] as num?)?.toDouble().clamp(
        0.0,
        1.0,
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LinearProgressIndicator(value: fraction),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$stage${fraction == null ? '' : ' · ${(fraction * 100).round()}%'}',
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    try {
                      await service.cancel(pluginId);
                    } catch (_) {}
                  },
                  child: Text(l.enhanceCancel),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _EnhancementPanel extends StatefulWidget {
  const _EnhancementPanel({
    super.key,
    required this.processing,
    required this.lifecycle,
    required this.accepting,
    required this.onChanged,
    required this.plugin,
    this.embedded = false,
  });
  final ImageProcessingService processing;
  final Listenable lifecycle;
  final bool Function() accepting;
  final Future<void> Function(String) onChanged;
  final ImageProcessorPlugin plugin;
  final bool embedded;
  @override
  State<_EnhancementPanel> createState() => _EnhancementPanelState();
}

class _EnhancementPanelState extends State<_EnhancementPanel> {
  final _endpoint = TextEditingController();
  final _secret = TextEditingController();
  final _upscaler = TextEditingController();
  final _prompt = TextEditingController();
  final _inpaintModel = TextEditingController();
  String _execution = 'builtin';
  String _accelerator = 'auto';
  String _runtimeOverride = '';
  double _detailStrength = 0.25;
  int? _vulkanDevice;
  String _vulkanFingerprint = '';
  String? _model, _param, _message, _error;
  bool _outpaint = false, _loading = true, _clearSecret = false;
  bool _customUpscaler = false, _customInpaintModel = false;
  List<String> _apiUpscalers = const [];
  List<String> _apiInpaintModels = const [];
  Map _status = const {};
  Map<String, Object?>? _baseline;
  ImageEnhancementService get service => widget.processing.enhancements;
  String get id => widget.plugin.id;
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _syncApiLists(Map? probe) {
    if (probe == null) return;
    final upscalers = (probe['upscalers'] as List? ?? const [])
        .whereType<String>()
        .where((s) => s.trim().isNotEmpty)
        .toList();
    final inpaints = (probe['inpaint_models'] as List? ?? const [])
        .whereType<String>()
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (upscalers.isNotEmpty) {
      _apiUpscalers = upscalers;
      if (_upscaler.text.trim().isEmpty) {
        _upscaler.text = upscalers.first;
      }
      _customUpscaler = !_apiUpscalers.contains(_upscaler.text.trim());
    }
    if (inpaints.isNotEmpty) {
      _apiInpaintModels = inpaints;
      if (_inpaintModel.text.trim().isEmpty) {
        _inpaintModel.text = inpaints.first;
      }
      _customInpaintModel = !_apiInpaintModels.contains(
        _inpaintModel.text.trim(),
      );
    }
  }

  Future<void> _load() async {
    try {
      final status = await service.inspect(id);
      if (!mounted) return;
      final saved = <String, Object?>{
        'execution': 'builtin',
        'model': '',
        'endpoint': '',
        'upscaler': '',
        'prompt': '',
        'inpaint_model': '',
        'outpaint': false,
        'detail_strength': 0.25,
        'accelerator': 'auto',
        'runtime_override': '',
        ...Map<String, Object?>.from(status['config'] as Map),
        'secret': '',
        'clearSecret': false,
        'param': null,
      };
      _baseline = saved;
      final config = service.formDrafts.restore(id, saved);
      setState(() {
        _status = status;
        _execution = config['execution'] as String? ?? 'builtin';
        _accelerator = config['accelerator'] as String? ?? 'auto';
        _runtimeOverride = config['runtime_override'] as String? ?? '';
        _model = (config['model'] as String?)?.isNotEmpty == true
            ? config['model'] as String
            : null;
        _endpoint.text = config['endpoint'] as String? ?? '';
        _upscaler.text = config['upscaler'] as String? ?? '';
        _prompt.text = config['prompt'] as String? ?? '';
        _inpaintModel.text = config['inpaint_model'] as String? ?? '';
        _outpaint = config['outpaint'] == true;
        _vulkanDevice = (config['vulkan_device'] as num?)?.toInt();
        _vulkanFingerprint = config['vulkan_fingerprint'] as String? ?? '';
        _detailStrength =
            (config['detail_strength'] as num?)?.toDouble() ?? 0.25;
        _secret.text = config['secret'] as String;
        _clearSecret = config['clearSecret'] as bool;
        _param = config['param'] as String?;
        _syncApiLists(status['probe'] as Map?);
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _loading = false;
        });
      }
    }
  }

  bool get _isDirty {
    final base = _baseline;
    if (base == null) return true;
    final current = _values;
    if (base.length != current.length) return true;
    for (final entry in current.entries) {
      if (base[entry.key] != entry.value) return true;
    }
    return false;
  }

  Future<void> _act(Future<void> Function() action) async {
    setState(() {
      _error = null;
      _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _save({bool force = true}) async {
    if (!force && !_isDirty) return;
    final submitted = _values;
    await service.perform(id, 'configure', {
      'config': {
        'execution': _execution,
        'model': _model ?? '',
        'endpoint': _endpoint.text.trim(),
        'upscaler': _upscaler.text.trim(),
        'prompt': _prompt.text.trim(),
        'inpaint_model': _inpaintModel.text.trim(),
        'outpaint': _outpaint,
        'detail_strength': _detailStrength,
        'vulkan_device': _vulkanDevice,
        'vulkan_fingerprint': _vulkanFingerprint,
        'accelerator': _accelerator,
        'runtime_override': _runtimeOverride,
      },
      if (_clearSecret || _secret.text.isNotEmpty)
        'secret': _clearSecret ? '' : _secret.text,
    });
    service.formDrafts.committed(id, submitted);
    if (mounted) {
      _secret.clear();
      _clearSecret = false;
      _baseline = _values;
      final refreshed = service.inspections[id];
      if (refreshed != null) {
        setState(() => _status = refreshed);
      }
    }
    await widget.onChanged(id);
  }

  Map<String, Object?> get _values => {
    'execution': _execution,
    'model': _model ?? '',
    'endpoint': _endpoint.text,
    'upscaler': _upscaler.text,
    'prompt': _prompt.text,
    'inpaint_model': _inpaintModel.text,
    'outpaint': _outpaint,
    'detail_strength': _detailStrength,
    'vulkan_device': _vulkanDevice,
    'vulkan_fingerprint': _vulkanFingerprint,
    'accelerator': _accelerator,
    'runtime_override': _runtimeOverride,
    'secret': _secret.text,
    'clearSecret': _clearSecret,
    'param': _param,
  };

  @override
  void dispose() {
    if (_baseline case final baseline?) {
      service.formDrafts.remember(id, baseline: baseline, values: _values);
    }
    for (final controller in [
      _endpoint,
      _secret,
      _upscaler,
      _prompt,
      _inpaintModel,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _buildApiModelPicker({
    required String label,
    required TextEditingController controller,
    required List<String> choices,
    required bool isCustom,
    required bool busy,
    required String hintText,
    String? helperText,
    required VoidCallback onSelectCustom,
    required ValueChanged<String> onSelectKnown,
    required Key dropdownKey,
  }) {
    if (choices.isEmpty || isCustom) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            enabled: !busy,
            decoration: InputDecoration(
              labelText: label,
              hintText: hintText,
              helperText: helperText,
              helperMaxLines: 3,
            ),
          ),
          if (choices.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: busy ? null : () => onSelectKnown(choices.first),
                child: Text(label),
              ),
            ),
        ],
      );
    }
    final current = choices.contains(controller.text.trim())
        ? controller.text.trim()
        : choices.first;
    return DropdownButtonFormField<String>(
      key: dropdownKey,
      initialValue: current,
      isExpanded: true,
      borderRadius: BorderRadius.zero,
      elevation: 0,
      decoration: InputDecoration(
        labelText: label,
        helperText: helperText,
        helperMaxLines: 3,
      ),
      items: [
        for (final item in choices)
          DropdownMenuItem(
            value: item,
            child: Text(item, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        const DropdownMenuItem(
          value: _customSentinel,
          child: Text('Custom…', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
      onChanged: busy
          ? null
          : (value) {
              if (value == null) return;
              if (value == _customSentinel) {
                onSelectCustom();
              } else {
                onSelectKnown(value);
              }
            },
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([service, widget.lifecycle]),
    builder: (context, _) {
      final l = context.l10n;
      final languageTag = Localizations.localeOf(context).toLanguageTag();
      final busy = service.busy(id) || _loading || !widget.accepting();
      final models =
          (widget.plugin.enhancement?['models'] as List? ?? const []);
      final modelChoices = <String, String>{
        if (_execution == 'builtin') ...{
          'builtin-auto': l.enhanceAlgoAuto,
          'builtin-fsr1': l.enhanceAlgoFsr1,
          'builtin-anime4k': l.enhanceAlgoAnime4k,
          'builtin-lanczos-cas': l.enhanceAlgoLanczosCas,
        },
        if (_execution == 'download')
          for (final raw in models)
            (raw as Map)['id'] as String: resolveLocalizedPluginText(
              parsePluginI18nMap(raw['label']),
              languageTag,
              raw['id'] as String,
            ),
        if (_execution == 'import')
          for (final value in (_status['imported'] as List? ?? const []))
            value as String: value,
      };
      final selected = modelChoices.containsKey(_model)
          ? _model
          : modelChoices.keys.firstOrNull;
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!widget.embedded)
            Text(
              '${l.enhanceTitle} · ${widget.plugin.name}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
            segments: [
              ButtonSegment(value: 'builtin', label: Text(l.enhanceBuiltin)),
              ButtonSegment(value: 'download', label: Text(l.enhanceDownload)),
              ButtonSegment(value: 'import', label: Text(l.enhanceImport)),
              ButtonSegment(value: 'api', label: Text(l.enhanceApi)),
            ],
            selected: {_execution},
            onSelectionChanged: busy
                ? null
                : (values) => setState(() {
                    _execution = values.single;
                    _model = null;
                  }),
          ),
          const SizedBox(height: 16),
          Text('${l.enhanceStrength} · ${(_detailStrength * 100).round()}%'),
          Slider(
            value: _detailStrength,
            onChanged: busy
                ? null
                : (value) => setState(() => _detailStrength = value),
            divisions: 20,
            label: '${(_detailStrength * 100).round()}%',
          ),
          if (_execution != 'api') ...[
            Text(
              _execution == 'builtin'
                  ? l.enhanceBuiltinHint
                  : _status['local_supported'] == false
                  ? l.enhanceUnsupported
                  : l.enhanceLocalHint,
            ),
            const SizedBox(height: 8),
            Text(l.enhanceNoUpload),
            const SizedBox(height: 12),
            KeyedSubtree(
              key: const ValueKey('enhancement-accelerator-selector'),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (value, label) in _visibleAccelerators(
                    _status,
                    _accelerator,
                  ))
                    ChoiceChip(
                      key: ValueKey('enhancement-accel-$value'),
                      label: Text(label),
                      selected: _accelerator == value,
                      showCheckmark: false,
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      onSelected: busy
                          ? null
                          : (_) => setState(() => _accelerator = value),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            EnhancementHardwareStrip(status: _status),
            const SizedBox(height: 12),
            if (modelChoices.isNotEmpty)
              DropdownButtonFormField<String>(
                key: ValueKey((id, _execution, selected)),
                initialValue: selected,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(labelText: l.enhanceModel),
                items: [
                  for (final entry in modelChoices.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(
                        entry.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (value) => setState(() => _model = value),
              ),
            if (_execution == 'import') ...[
              const SizedBox(height: 12),
              Text(l.enhanceImportedHint),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => _act(() async {
                            final path = await WindowControl.pickFile(
                              extensions: const ['param'],
                            );
                            if (mounted && path != null) {
                              setState(() => _param = path);
                            }
                          }),
                    child: Text(l.enhancePickParam),
                  ),
                  OutlinedButton(
                    onPressed: busy || _param == null
                        ? null
                        : () => _act(() async {
                            final path = await WindowControl.pickFile(
                              extensions: const ['bin'],
                            );
                            if (path == null) return;
                            await service.perform(id, 'import', {
                              'param': _param,
                              'weights': path,
                            });
                            await _load();
                            await widget.onChanged(id);
                          }),
                    child: Text(l.enhancePickWeights),
                  ),
                ],
              ),
              if (_param != null)
                Text(_param!, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
            if (_execution != 'builtin') ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: busy || _status['local_supported'] == false
                      ? null
                      : () => _act(() async {
                          _model ??= selected;
                          await _save(force: false);
                          await service.perform(id, 'prepare');
                          await _load();
                          if (mounted) {
                            setState(() => _message = l.enhancePrepared);
                          }
                        }),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(l.enhancePrepare),
                ),
              ),
            ],
            if (_execution == 'download' || _execution == 'import')
              EnhancementDeviceSettings(
                service: service,
                pluginId: id,
                fingerprint: _vulkanFingerprint,
                device: _vulkanDevice,
                probe: _status['probe'] as Map?,
                busy: busy,
                onChanged: (fingerprint, device) => setState(() {
                  _vulkanFingerprint = fingerprint;
                  _vulkanDevice = device;
                }),
                onDiscovered: (result) {
                  if (!mounted) return;
                  setState(() {
                    _status = {
                      ..._status,
                      if (result['hardware'] != null)
                        'hardware': result['hardware'],
                      if (result['runtimes'] != null)
                        'runtimes': result['runtimes'],
                    };
                  });
                },
              ),
          ] else ...[
            Text(l.enhanceApiHint),
            const SizedBox(height: 12),
            TextField(
              controller: _endpoint,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: l.enhanceEndpoint,
                hintText: 'http://127.0.0.1:7860',
              ),
            ),
            const SizedBox(height: 12),
            _buildApiModelPicker(
              label: l.enhanceUpscaler,
              controller: _upscaler,
              choices: _apiUpscalers,
              isCustom: _customUpscaler,
              busy: busy,
              hintText: 'R-ESRGAN 4x+',
              dropdownKey: ValueKey(('api-upscaler', _upscaler.text)),
              onSelectCustom: () => setState(() => _customUpscaler = true),
              onSelectKnown: (value) => setState(() {
                _upscaler.text = value;
                _customUpscaler = false;
              }),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _secret,
              enabled: !busy,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l.enhanceAuthorization,
                helperText: l.enhanceSecretHint,
                helperMaxLines: 3,
              ),
            ),
            if (_status['has_secret'] == true)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.enhanceClearSecret),
                value: _clearSecret,
                onChanged: busy
                    ? null
                    : (value) => setState(() => _clearSecret = value ?? false),
              ),
            StillGlassSwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l.enhanceOutpaint),
              value: _outpaint,
              onChanged: busy
                  ? null
                  : (value) => setState(() => _outpaint = value),
            ),
            if (_outpaint)
              _buildApiModelPicker(
                label: l.enhanceInpaintModel,
                controller: _inpaintModel,
                choices: _apiInpaintModels,
                isCustom: _customInpaintModel,
                busy: busy,
                hintText: 'sd_xl_base_1.0_inpainting',
                helperText: l.enhanceInpaintHint,
                dropdownKey: ValueKey(('api-inpaint', _inpaintModel.text)),
                onSelectCustom: () =>
                    setState(() => _customInpaintModel = true),
                onSelectKnown: (value) => setState(() {
                  _inpaintModel.text = value;
                  _customInpaintModel = false;
                }),
              ),
            if (_outpaint)
              TextField(
                controller: _prompt,
                enabled: !busy,
                maxLines: 2,
                decoration: InputDecoration(labelText: l.enhancePrompt),
              ),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: busy
                    ? null
                    : () => _act(() async {
                        _model ??= selected;
                        await _save();
                        if (mounted) {
                          setState(() => _message = l.enhanceConfigured);
                        }
                      }),
                child: Text(l.enhanceSave),
              ),
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => _act(() async {
                        _model ??= selected;
                        await _save(force: false);
                        final result = await service.perform(
                          id,
                          _execution == 'api' ? 'api_probe' : 'probe',
                        ) as Map;
                        await _load();
                        if (mounted && _execution == 'api') {
                          setState(() => _syncApiLists(result));
                        }
                        await widget.onChanged(id);
                        if (mounted) {
                          setState(
                            () => _message = _execution == 'api'
                                ? '${l.enhanceApiAvailable}: ${result['upscalers']} · ${l.enhanceInpaintModel}: ${result['inpaint_models'] ?? const <String>[]}'
                                : l.enhanceCompatible,
                          );
                        }
                      }),
                child: Text(l.enhanceProbe),
              ),
            ],
          ),
          EnhancementTaskStatus(service: service, pluginId: id),
          if (_message != null)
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
      );
      return widget.embedded ? content : TonalSection(child: content);
    },
  );
}
