import '../../models/widget_text_input.dart';
import '../../services/core_bridge.dart';

/// A picked file crosses into bounded, portable text; the path is not persisted.
Future<WidgetTextSource> importWidgetTextCollection({
  required CoreBridge bridge,
  required String pluginId,
  required WidgetTextInputDefinition input,
  required String path,
  required String format,
  required String label,
  required String id,
}) async {
  final response = await bridge.request('widgets', {
    'command': 'import_text',
    'plugin_id': pluginId,
    'input_key': input.key,
    'path': path,
    'format': format,
  }) as Map;
  return WidgetTextSource(
    type: 'imported',
    id: id,
    label: label,
    entries: [
      for (final entry in response['entries'] as List)
        (entry as Map).cast<String, Object?>(),
    ],
  );
}
