import '../models/source_plugin.dart';
import 'plugin_i18n_registry.dart';

/// A validated, immutable discovery snapshot. It describes installed packages;
/// capability services remain authoritative for activation and configuration.
class InstalledPluginInventory {
  Map<String, Map<String, Object?>> _byId = const {};
  List<SourcePlugin> _sources = const [];
  List<String> _issues = const [];
  PluginI18nRegistry _i18n = const PluginI18nRegistry.empty();
  List<Map<String, Object?>> get descriptors => List.unmodifiable(_byId.values);
  List<SourcePlugin> get sourcePlugins => _sources;
  List<String> get issues => _issues;
  PluginI18nRegistry get i18n => _i18n;
  String? get error => _issues.isEmpty ? null : _issues.join('\n');
  Map<String, Object?>? descriptor(String id) => _byId[id];

  void clear(String? reason) {
    _byId = const {};
    _sources = const [];
    _i18n = const PluginI18nRegistry.empty();
    _issues = reason == null ? const [] : List.unmodifiable([reason]);
  }

  void adopt(List<Object?> rawPlugins, List<Object?> rawIssues) {
    final byId = <String, Map<String, Object?>>{};
    final duplicates = <String>{};
    final issues = <String>[];
    if (rawPlugins.length > 4096 || rawIssues.length > 4096) {
      clear('Installed plugin inventory exceeds its item limit');
      return;
    }
    for (final raw in rawPlugins) {
      try {
        final descriptor = _freeze(raw) as Map<String, Object?>;
        final manifest = descriptor['manifest'];
        if (manifest is! Map)
          throw const FormatException('Missing plugin manifest');
        final id = manifest['id'],
            name = manifest['name'],
            version = manifest['version'];
        if (id is! String ||
            id.isEmpty ||
            id.length > 128 ||
            !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(id) ||
            name is! String ||
            name.trim().isEmpty ||
            name.length > 160 ||
            version is! String ||
            version.isEmpty ||
            version.length > 64) {
          throw const FormatException('Invalid installed plugin identity');
        }
        if (byId.containsKey(id) || duplicates.contains(id)) {
          byId.remove(id);
          duplicates.add(id);
          issues.add('Duplicate installed plugin identity: $id');
        } else {
          byId[id] = descriptor;
        }
      } catch (error) {
        issues.add('Invalid installed plugin descriptor: $error');
      }
    }
    final sources = <SourcePlugin>[];
    for (final descriptor in byId.values) {
      if (!_isSource(descriptor)) continue;
      try {
        sources.add(SourcePlugin.fromDescriptor(descriptor));
      } catch (error) {
        issues.add('${(descriptor['manifest'] as Map)['id']}: $error');
      }
    }
    for (final raw in rawIssues) {
      if (raw is Map && raw['package'] is String && raw['error'] is String) {
        issues.add('${raw['package']}: ${raw['error']}');
      } else {
        issues.add('Invalid installed plugin discovery issue');
      }
    }
    _byId = Map.unmodifiable(byId);
    _sources = List.unmodifiable(sources);
    _i18n = PluginI18nRegistry.fromDescriptors(_byId.values);
    _issues = List.unmodifiable(issues);
  }

  bool _isSource(Map<String, Object?> descriptor) {
    if (descriptor['image_processor'] != null ||
        descriptor['content_policy'] != null ||
        descriptor['text_processor'] != null ||
        descriptor['widget'] != null)
      return false;
    final capabilities = descriptor['capabilities'];
    // Legacy source packages without native UI retain their existing behavior.
    return descriptor['ui'] == null ||
        capabilities is Map && capabilities.values.any((v) => v == true);
  }

  Object? _freeze(Object? value, [int depth = 0]) {
    if (depth > 32)
      throw const FormatException(
        'Plugin descriptor nesting exceeds its limit',
      );
    if (value == null || value is bool || value is num || value is String)
      return value;
    if (value is List)
      return List<Object?>.unmodifiable(
        value.map((item) => _freeze(item, depth + 1)),
      );
    if (value is Map) {
      if (value.keys.any((key) => key is! String))
        throw const FormatException('Plugin descriptor keys must be strings');
      return Map<String, Object?>.unmodifiable({
        for (final entry in value.entries)
          entry.key as String: _freeze(entry.value, depth + 1),
      });
    }
    throw const FormatException('Plugin descriptor must contain JSON values');
  }
}
