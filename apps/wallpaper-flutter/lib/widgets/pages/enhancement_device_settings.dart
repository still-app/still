import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../services/image_enhancement_service.dart';

/// Displays detected CPU / GPU / NPU / TPU hardware and the active execution
/// backend for all local modes (including Built-in), without invoking inference.
class EnhancementHardwareStrip extends StatelessWidget {
  const EnhancementHardwareStrip({super.key, required this.status});

  final Map status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hw = status['hardware'] as Map?;
    final cpu = hw?['cpu'] as Map?;
    final gpus = (hw?['gpus'] as List? ?? const []).cast<Map>();
    final npus = (hw?['npus'] as List? ?? const []).cast<Map>();
    final tpus = (hw?['tpus'] as List? ?? const []).cast<Map>();
    final runtimes = (status['runtimes'] as List? ?? const []).cast<Map>();
    final activeBackend = status['active_backend'] as String? ?? '';
    final activeAccel = status['active_accelerator'] as String? ?? '';
    final deviceName = status['device_name'] as String? ?? '';
    final fallbackReason = status['fallback_reason'] as String?;

    if (hw == null && activeBackend.isEmpty) {
      return const SizedBox.shrink();
    }

    final cpuLabel = cpu != null
        ? 'CPU · ${cpu['logical_cores'] ?? '?'}T'
        : 'CPU';
    final gpuLabel = gpus.isNotEmpty
        ? 'GPU · ${_shortName(gpus.first['name'] as String? ?? 'GPU')}'
        : 'GPU · —';
    final npuLabel = npus.isNotEmpty
        ? 'NPU · ${_shortName(npus.first['name'] as String? ?? 'NPU')}'
        : 'NPU · —';
    final tpuLabel = tpus.isNotEmpty
        ? 'TPU · ${_shortName(tpus.first['name'] as String? ?? 'TPU')}'
        : 'TPU · —';

    Widget chip(String label, bool present, bool active) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: active
            ? colors.primaryContainer
            : present
            ? colors.surfaceContainerHighest
            : colors.surfaceContainerLow,
        border: Border.all(
          color: active ? colors.primary : colors.outlineVariant,
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: active
              ? colors.onPrimaryContainer
              : present
              ? colors.onSurface
              : colors.onSurfaceVariant,
          fontWeight: active ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
    );

    return Container(
      key: const ValueKey('enhancement-hardware-strip'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLowest,
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (activeBackend.isNotEmpty)
                chip(
                  '${activeAccel.toUpperCase()} · ${_backendLabel(activeBackend)}',
                  true,
                  true,
                ),
              chip(cpuLabel, true, activeAccel == 'cpu'),
              chip(gpuLabel, gpus.isNotEmpty, activeAccel == 'gpu'),
              if (npus.isNotEmpty || activeAccel == 'npu')
                chip(npuLabel, npus.isNotEmpty, activeAccel == 'npu'),
              if (tpus.isNotEmpty || activeAccel == 'tpu')
                chip(tpuLabel, tpus.isNotEmpty, activeAccel == 'tpu'),
            ],
          ),
          if (deviceName.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              deviceName,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (runtimes.length > 1 ||
              (runtimes.length == 1 &&
                  runtimes.first['id'] != activeBackend)) ...[
            const SizedBox(height: 4),
            Text(
              runtimes
                  .map((r) => _backendLabel(r['id'] as String? ?? ''))
                  .where((s) => s.isNotEmpty)
                  .join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (fallbackReason != null && fallbackReason.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              fallbackReason,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  String _backendLabel(String id) => switch (id) {
    'ncnn_pinned' || 'ncnn' => 'NCNN Vulkan',
    'cpu_spatial' => 'CPU Spatial',
    'onnxruntime' => 'ONNX Runtime',
    'openvino' => 'OpenVINO',
    'coreml' => 'CoreML',
    'edgetpu' => 'EdgeTPU',
    'rknn' => 'RKNN',
    'hailo' => 'Hailo',
    _ => id,
  };

  String _shortName(String name) {
    final trimmed = name.trim();
    if (trimmed.length <= 24) return trimmed;
    return '${trimmed.substring(0, 23)}…';
  }
}

/// Discovery lists hardware only. The panel's explicit compatibility action
/// runs the selected model; a detected GPU is never presented as ready.
class EnhancementDeviceSettings extends StatefulWidget {
  const EnhancementDeviceSettings({
    super.key,
    required this.service,
    required this.pluginId,
    required this.fingerprint,
    required this.device,
    required this.probe,
    required this.busy,
    required this.onChanged,
    this.onDiscovered,
  });
  final ImageEnhancementService service;
  final String pluginId, fingerprint;
  final int? device;
  final Map? probe;
  final bool busy;
  final void Function(String fingerprint, int? device) onChanged;
  final void Function(Map result)? onDiscovered;
  @override
  State<EnhancementDeviceSettings> createState() =>
      _EnhancementDeviceSettingsState();
}

class _EnhancementDeviceSettingsState extends State<EnhancementDeviceSettings> {
  List<Map> _devices = const [];
  String? _error;

  Future<void> _discover() async {
    setState(() => _error = null);
    try {
      final result =
          await widget.service.perform(widget.pluginId, 'devices') as Map;
      if (mounted) {
        setState(
          () => _devices = (result['devices'] as List? ?? const []).cast<Map>(),
        );
        widget.onDiscovered?.call(result);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final probe = widget.probe ?? const {};
    final binding = probe['device_binding'] as Map?;
    final previous = binding?['device'] as Map?;
    final current = widget.fingerprint.isNotEmpty
        ? probe['selection'] == 'explicit' &&
              (previous ?? const {})['fingerprint'] == widget.fingerprint
        : widget.device != null
        ? probe['selection'] == 'explicit' &&
              (binding ?? const {})['runtime_id'] == widget.device
        : probe['selection'] == 'automatic';
    final bound = current ? previous : null;
    final inventory = _devices.isNotEmpty
        ? _devices
        : (widget.probe?['devices'] as List? ?? const []).cast<Map>();
    final devices = {
      for (final device in inventory) device['fingerprint'] as String: device,
    };
    final selected = widget.fingerprint.isNotEmpty
        ? widget.fingerprint
        : widget.device != null
        ? 'ordinal:${widget.device}'
        : '';
    return ExpansionTile(
      key: const ValueKey('enhancement-device-advanced'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      title: Text(l.enhanceDeviceAdvanced),
      children: [
        Text(l.enhanceDeviceHint),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: ValueKey(('enhancement-device-choice', selected)),
          initialValue: selected,
          isExpanded: true,
          borderRadius: BorderRadius.zero,
          elevation: 0,
          decoration: InputDecoration(labelText: l.enhanceDeviceAdvanced),
          items: [
            DropdownMenuItem(
              value: '',
              child: Text(
                l.enhanceDeviceAutomatic,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (selected.isNotEmpty && !devices.containsKey(selected))
              DropdownMenuItem(
                value: selected,
                child: Text(
                  '${l.enhanceDeviceDiscovered} · ${selected.length > 16 ? selected.substring(0, 16) : selected}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            for (final entry in devices.entries)
              DropdownMenuItem(
                value: entry.key,
                child: Text(
                  '${entry.value['name']} · ${bound?['fingerprint'] == entry.key ? l.enhanceDeviceSelected : l.enhanceDeviceDiscovered}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: widget.busy
              ? null
              : (value) => widget.onChanged(value ?? '', null),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('enhancement-device-discover'),
            onPressed: widget.busy ? null : _discover,
            icon: const Icon(Icons.search),
            label: Text(l.enhanceDeviceDiscover),
          ),
        ),
        if (bound != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${l.enhanceDeviceSelected}: ${bound['name']}'),
          ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}
