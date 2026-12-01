import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/automation_configuration_files.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_form_action.dart';
import '../configuration_draft.dart';
import 'policy_preview.dart';

/// Views share their workspace's draft. Navigating or rebuilding a contribution
/// never changes the captured revision or discards unsaved configuration text.
class AutomationConfigurationPanel extends StatefulWidget {
  const AutomationConfigurationPanel({
    super.key,
    required this.draft,
    this.displayNames = const {},
  });
  final AutomationConfigurationDraft draft;
  final Map<String, String> displayNames;
  @override
  State<AutomationConfigurationPanel> createState() =>
      _AutomationConfigurationPanelState();
}

class _AutomationConfigurationPanelState
    extends State<AutomationConfigurationPanel> {
  final _source = TextEditingController();
  AutomationConfigurationDraft get draft => widget.draft;
  @override
  void initState() {
    super.initState();
    _source.text = draft.source;
    _source.addListener(_edit);
    draft.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant AutomationConfigurationPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draft != draft) {
      oldWidget.draft.removeListener(_changed);
      draft.addListener(_changed);
      _source.text = draft.source;
    }
  }

  void _edit() => draft.edit(_source.text);
  void _changed() {
    if (!mounted) return;
    if (_source.text != draft.source)
      _source.value = TextEditingValue(text: draft.source);
    setState(() {});
  }

  @override
  void dispose() {
    draft.removeListener(_changed);
    _source.removeListener(_edit);
    _source.dispose();
    super.dispose();
  }

  String? _statusText(AppLocalizations l10n) => switch (draft.status) {
    AutomationDraftStatus.saved => l10n.automationSaved,
    AutomationDraftStatus.imported => l10n.automationImported,
    AutomationDraftStatus.exported => l10n.automationExported(
      draft.exportedFilename ?? '',
    ),
    AutomationDraftStatus.copied => l10n.automationCopied,
    AutomationDraftStatus.restored => l10n.automationRestored,
    null => null,
  };

  String _errorText(AppLocalizations l10n, Object error) {
    if (error is AutomationConfigurationFileException) {
      return switch (error.code) {
        'file_too_large' => l10n.automationFileTooLarge,
        'json_object_required' => l10n.automationJsonObjectRequired,
        'canonical_export_forbidden' => l10n.automationCanonicalExportForbidden,
        _ => error.toString(),
      };
    }
    if (error.toString() == 'core_unavailable') return l10n.coreUnavailableHint;
    if (error.toString() == 'automation_operation_failed')
      return l10n.automationOperationFailed;
    return error.toString();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final error = draft.error;
    final version = draft.schemaVersion;
    return TonalSection(
      key: const ValueKey('automation-configuration-panel'),
      padding: EdgeInsets.zero,
      child: ExpansionTile(
        key: const ValueKey('automation-configuration-expand'),
        shape: const Border(),
        collapsedShape: const Border(),
        leading: const Icon(Icons.data_object, size: 20),
        title: Text(l10n.automationConfigurationTitle),
        subtitle: Text(
          draft.dirty
              ? l10n.automationUnsaved
              : l10n.automationConfigurationHint,
        ),
        initiallyExpanded: draft.expanded,
        onExpansionChanged: draft.setExpanded,
        childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.automationSchemaVersion(version),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              SelectableText(
                draft.configurationPath,
                style: theme.textTheme.bodySmall,
              ),
              if (draft.baseRevision case final revision?) ...[
                const SizedBox(height: 6),
                SelectableText(
                  '${l10n.automationRevision}: $revision',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              Text(l10n.automationDraftHint, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              if (draft.externalChange) ...[
                _FeedbackMessage(
                  icon: Icons.sync_problem,
                  text: l10n.automationExternalChange,
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                key: const ValueKey('automation-json-editor'),
                controller: _source,
                readOnly: !draft.textEditable,
                minLines: 8,
                maxLines: 16,
                autocorrect: false,
                enableSuggestions: false,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                keyboardType: TextInputType.multiline,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                  height: 1.5,
                ),
                decoration: InputDecoration(
                  labelText: l10n.automationEditorLabel,
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder(
                    borderRadius: BorderRadius.zero,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 210,
                    child: DropdownButtonFormField<String>(
                      key: const ValueKey('automation-preview-event'),
                      initialValue: draft.event,
                      isExpanded: true,
                      borderRadius: BorderRadius.zero,
                      elevation: 0,
                      decoration: InputDecoration(
                        labelText: l10n.automationPreviewEvent,
                      ),
                      items: [
                        DropdownMenuItem(
                          value: 'timer',
                          child: Text(
                            l10n.automationPreviewNow,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'startup',
                          child: Text(
                            l10n.triggerStartup,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'wake',
                          child: Text(
                            l10n.triggerWake,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        DropdownMenuItem(
                          value: 'display_connected',
                          child: Text(
                            l10n.triggerDisplay,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      onChanged: !draft.canPerform
                          ? null
                          : (value) => draft.setEvent(value!),
                    ),
                  ),
                  StillFormAction(
                    child: OutlinedButton.icon(
                      key: const ValueKey('automation-preview'),
                      onPressed: !draft.canPerform || !draft.loaded
                          ? null
                          : draft.previewDraft,
                      icon: draft.busyOperation == 'preview'
                          ? const _OperationProgress()
                          : const Icon(Icons.fact_check_outlined, size: 20),
                      label: Text(l10n.automationPreview),
                    ),
                  ),
                  StillFormAction(
                    child: FilledButton.icon(
                      key: const ValueKey('automation-save'),
                      onPressed:
                          !draft.canPerform ||
                              draft.baseRevision == null ||
                              !draft.dirty
                          ? null
                          : draft.save,
                      icon: draft.busyOperation == 'save'
                          ? const _OperationProgress()
                          : const Icon(Icons.save_outlined, size: 20),
                      label: Text(l10n.saveConfiguration),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    key: const ValueKey('automation-reload'),
                    onPressed: !draft.canPerform ? null : draft.load,
                    icon: const Icon(Icons.refresh, size: 20),
                    label: Text(
                      draft.dirty
                          ? l10n.automationReloadDiscard
                          : l10n.automationReload,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('automation-import'),
                    onPressed: !draft.canPerform || !draft.loaded
                        ? null
                        : () => draft.importFile(
                            title: l10n.automationSelectJson,
                          ),
                    icon: const Icon(Icons.file_open_outlined, size: 20),
                    label: Text(l10n.automationImport),
                  ),
                  TextButton.icon(
                    key: const ValueKey('automation-export'),
                    onPressed: !draft.canPerform || !draft.loaded
                        ? null
                        : () =>
                              draft.exportFile(title: l10n.automationSaveJson),
                    icon: const Icon(Icons.save_alt, size: 20),
                    label: Text(l10n.automationExport),
                  ),
                  TextButton.icon(
                    key: const ValueKey('automation-copy'),
                    onPressed: !draft.canPerform || !draft.loaded
                        ? null
                        : draft.copy,
                    icon: const Icon(Icons.content_copy, size: 20),
                    label: Text(l10n.automationCopy),
                  ),
                ],
              ),
              if (error != null) ...[
                const SizedBox(height: 12),
                _FeedbackMessage(
                  icon: Icons.error_outline,
                  text: _errorText(l10n, error),
                  isError: true,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('automation-restore'),
                    onPressed: !draft.canPerform ? null : draft.restore,
                    icon: const Icon(Icons.restore, size: 20),
                    label: Text(l10n.automationRestore),
                  ),
                ),
                Text(
                  l10n.automationRestoreHint,
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (_statusText(l10n) case final status?) ...[
                const SizedBox(height: 12),
                _FeedbackMessage(
                  icon: Icons.check_circle_outline,
                  text: status,
                ),
              ],
              if (draft.preview case final preview?) ...[
                const SizedBox(height: 20),
                AutomationPolicyPreview(
                  document: preview,
                  displayNames: widget.displayNames,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _FeedbackMessage extends StatelessWidget {
  const _FeedbackMessage({
    required this.icon,
    required this.text,
    this.isError = false,
  });
  final IconData icon;
  final String text;
  final bool isError;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context),
        color = isError ? theme.colorScheme.error : theme.colorScheme.onSurface;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: SelectableText(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}

class _OperationProgress extends StatelessWidget {
  const _OperationProgress();
  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 18,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}
