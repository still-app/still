import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../controller.dart';

class SourceStatus extends StatelessWidget {
  const SourceStatus({
    super.key,
    required this.controller,
    this.operationContext,
    this.includeBackground = false,
  });
  final SourcesWorkspaceController controller;
  final String? operationContext;
  final bool includeBackground;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final manager = controller.manager;
    final sameScope = manager.operationContext == operationContext;
    final scopedBackground =
        operationContext != null && manager.isInstanceBusy(operationContext!);
    final showBusy =
        manager.busy && (sameScope || scopedBackground || includeBackground);
    final busyLabel = scopedBackground
        ? manager.activeLabelFor(operationContext!)
        : (includeBackground || sameScope ? manager.updatingSource : null);
    final error = controller.errorFor(operationContext);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (manager.waitingForWifi && (sameScope || includeBackground))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(context.l10n.downloadWaitingForWifi),
          ),
        if (showBusy) ...[
          if (busyLabel case final source?)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(source),
            ),
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(),
          ),
        ],
        if (error != null)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              context.l10n.sourceOperationFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            subtitle: Text(context.l10n.sourceErrorDetails),
            children: [SelectableText(error)],
          ),
        if (sameScope && manager.rateLimitNotice != null)
          Text(manager.rateLimitNotice!),
      ],
    );
  }
}
