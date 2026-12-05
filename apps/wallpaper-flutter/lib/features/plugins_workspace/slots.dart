import 'package:flutter/widgets.dart';

import '../../models/source_plugin.dart';

/// Explicit capability owners supply their configuration and mutations. The
/// plugin center does not take application state or own their execution.
@immutable
class PluginsWorkspaceSlots {
  const PluginsWorkspaceSlots({
    required this.sourceConfiguration,
    required this.setSourceEnabled,
    required this.setProcessorEnabled,
    required this.refreshEnhancement,
    required this.processingChanges,
    this.setWidgetEnabled,
    this.onManageWidgets,
    this.widgetsChanges,
    this.onManageAccountSync,
  });
  final Widget Function(BuildContext, SourcePlugin) sourceConfiguration;
  final Future<void> Function(String, bool) setSourceEnabled;
  final Future<void> Function(String, bool) setProcessorEnabled;
  final Future<void> Function(String) refreshEnhancement;
  final Listenable processingChanges;
  final Future<void> Function(String, bool)? setWidgetEnabled;
  final VoidCallback? onManageWidgets;
  final Listenable? widgetsChanges;
  final VoidCallback? onManageAccountSync;
}
