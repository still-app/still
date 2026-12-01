import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/source_plugin.dart';
import '../../../widgets/pages/source_editors.dart';
import '../../../widgets/source_setup_guide.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';

Future<bool?> showSourceSettings(
  BuildContext context, {
  required SourcesWorkspaceController controller,
  required SourceSettingsDraft draft,
}) => showStillDialog<bool>(
  context: context,
  builder: (context) => StillGlassDialog(
    title: draft.editContent
        ? context.l10n.sourceContentSettings
        : context.l10n.sourceSettings,
    maxWidth: 480,
    content: SourceSettingsForm(
      controller: controller,
      draft: draft,
      onSaved: () => Navigator.pop(context, true),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.closeAction),
      ),
    ],
  ),
);

/// Both plugin cards and source details render this exact session-owned draft.
class SourceSettingsForm extends StatefulWidget {
  const SourceSettingsForm({
    super.key,
    required this.controller,
    required this.draft,
    this.onSaved,
  });
  final SourcesWorkspaceController controller;
  final SourceSettingsDraft draft;
  final VoidCallback? onSaved;
  @override
  State<SourceSettingsForm> createState() => _SourceSettingsFormState();
}

class _SourceSettingsFormState extends State<SourceSettingsForm> {
  final _form = GlobalKey<FormState>();
  String _failure(AppLocalizations l10n, String error) {
    if (error.contains('source_configuration_changed_externally')) {
      return l10n.sourceFieldChangedExternally;
    }
    if (error.contains('source_content_removed_externally')) {
      return l10n.sourceContentRemovedExternally;
    }
    if (error.contains('sources_workspace_suspended') ||
        error.contains('source_manager_suspended')) {
      return l10n.sourceMaintenancePaused;
    }
    return error;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    try {
      await widget.controller.saveDraft(widget.draft);
      if (mounted) widget.onSaved?.call();
    } catch (_) {
      // The workspace retains the scoped failure and all unsaved input.
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, widget.draft]),
    builder: (context, _) {
      final draft = widget.draft,
          owner = widget.controller,
          l10n = context.l10n;
      final enabled = draft.accepting && owner.accepting && !owner.busy;
      final plugin = owner.pluginById(draft.pluginId);
      return Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!draft.editContent && plugin?.setupGuide != null)
              SourceSetupGuidePanel(
                guide: plugin!.setupGuide!,
                ready: plugin.setupGuide!.credentialsReady(
                  draft.effectiveConfig,
                  {...draft.configuredSecrets, ...draft.pendingSecretKeys},
                ),
              ),
            ExcludeFocus(
              excluding: !enabled,
              child: AbsorbPointer(
                absorbing: !enabled,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      key: ValueKey('source-name:${draft.revision}'),
                      initialValue: draft.name,
                      maxLength: 160,
                      decoration: InputDecoration(labelText: l10n.sourceName),
                      onChanged: draft.setName,
                    ),
                    StillGlassSwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.sourceEnable),
                      value: draft.enabled,
                      onChanged: draft.setEnabled,
                    ),
                    if (!draft.editContent)
                      StillGlassSwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.sourceUseProxy),
                        value: draft.useProxy,
                        onChanged: draft.setUseProxy,
                      ),
                    if (draft.editContent)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: draft.inheritSettings,
                          child: Text(l10n.sourceInheritSettings),
                        ),
                      ),
                    for (final field in draft.fields)
                      Padding(
                        key: ValueKey('${field.id}:${draft.revision}'),
                        padding: const EdgeInsets.only(top: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            PluginSettingField(
                              pluginId: draft.pluginId,
                              field: field,
                              value: field.type == PluginSettingType.secret
                                  ? null
                                  : draft.value(field.id),
                              configured: draft.configuredSecrets.contains(
                                field.id,
                              ),
                              onChanged: (value) =>
                                  draft.setValue(field, value),
                            ),
                            if (draft.pendingSecretKeys.contains(field.id))
                              Text(
                                l10n.sourceCredentialDraftNotice,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            if (field.type == PluginSettingType.secret &&
                                (draft.configuredSecrets.contains(field.id) ||
                                    draft.clearedSecretKeys.contains(
                                      field.id,
                                    ) ||
                                    draft.pendingSecretKeys.contains(field.id)))
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(l10n.sourceClearCredential),
                                value: draft.clearedSecretKeys.contains(
                                  field.id,
                                ),
                                onChanged: (value) => draft.clearCredential(
                                  field.id,
                                  value == true,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (draft.dirty) ...[
              const SizedBox(height: 12),
              Text(l10n.sourceUnsavedChanges),
            ],
            if (draft.conflict ?? owner.errorFor(draft.instanceId)
                case final error?) ...[
              const SizedBox(height: 8),
              SelectableText(
                _failure(l10n, error),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const ValueKey('save-source-settings'),
                  onPressed: enabled ? _save : null,
                  child: Text(l10n.sourceSave),
                ),
                TextButton(
                  key: const ValueKey('discard-source-draft'),
                  onPressed: enabled && draft.dirty ? draft.discard : null,
                  child: Text(l10n.sourceDiscardChanges),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
