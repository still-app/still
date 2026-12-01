import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/sync/portable_store.dart';
import '../../../services/sync_service.dart';
import '../../../widgets/still_form_action.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';

Future<void> configureSyncService(
  BuildContext context,
  AccountWorkspaceController controller,
) async {
  final saved = controller.currentConfiguration;
  if (saved != null) {
    controller.configurationDraft.seedFrom(saved);
  }
  final configuration = await showStillDialog<SyncServiceConfiguration>(
    context: context,
    builder: (context) => _SyncConfigurationDialog(controller: controller),
  );
  if (configuration == null) return;
  await controller.configureSyncService(
    cloudBaseUrl: configuration.cloudBaseUrl,
    authMode: configuration.authMode,
    issuer: configuration.issuer,
    clientId: configuration.clientId,
    allowInsecurePrivateNetwork: configuration.allowInsecurePrivateNetwork,
  );
}

class _SyncConfigurationDialog extends StatefulWidget {
  const _SyncConfigurationDialog({required this.controller});
  final AccountWorkspaceController controller;
  AccountConfigurationDraft get draft => controller.configurationDraft;

  @override
  State<_SyncConfigurationDialog> createState() =>
      _SyncConfigurationDialogState();
}

enum _SyncServerPreset { official, selfHosted }

class _SyncConfigurationDialogState extends State<_SyncConfigurationDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _cloudController = TextEditingController(
    text: widget.draft.cloudBaseUrl,
  );
  late final _issuerController = TextEditingController(
    text: widget.draft.issuer,
  );
  late final _clientController = TextEditingController(
    text: widget.draft.clientId,
  );
  late SyncAuthMode _authMode = widget.draft.authMode;
  late bool _allowPrivateHttp = widget.draft.allowInsecurePrivateNetwork;
  late _SyncServerPreset _preset =
      widget.controller.isOfficialCloud ||
          widget.draft.cloudBaseUrl.trim() ==
              SyncPortableStore.officialCloudBaseUrl
      ? _SyncServerPreset.official
      : _SyncServerPreset.selfHosted;
  SyncServerInfo? _detectedInfo;
  bool _detecting = false;
  String? _detectError;

  @override
  void initState() {
    super.initState();
    _detectedInfo = widget.draft.detectedServerInfo;
  }

  void _applyOfficialPreset() {
    setState(() {
      _preset = _SyncServerPreset.official;
      _cloudController.text = SyncPortableStore.officialCloudBaseUrl;
      _issuerController.text = SyncPortableStore.officialOidcIssuer;
      _clientController.text = SyncPortableStore.officialOidcClientId;
      _authMode = SyncAuthMode.oidc;
      _allowPrivateHttp = false;
      _detectError = null;
      widget.draft
        ..cloudBaseUrl = SyncPortableStore.officialCloudBaseUrl
        ..issuer = SyncPortableStore.officialOidcIssuer
        ..clientId = SyncPortableStore.officialOidcClientId
        ..authMode = SyncAuthMode.oidc
        ..allowInsecurePrivateNetwork = false;
    });
  }

  @override
  void dispose() {
    _cloudController.dispose();
    _issuerController.dispose();
    _clientController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final accepting =
        widget.controller.accepting && !widget.controller.syncBusy;
    final interactive = accepting && !_detecting;
    return StillGlassDialog(
      title: l10n.configureSyncTitle,
      subtitle: l10n.configureSyncHint,
      maxWidth: 560,
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<_SyncServerPreset>(
              key: const ValueKey('sync-preset-selector'),
              segments: [
                ButtonSegment<_SyncServerPreset>(
                  value: _SyncServerPreset.official,
                  icon: const Icon(Icons.cloud_done_outlined, size: 16),
                  label: Text(
                    l10n.syncPresetStillCloud,
                    key: const ValueKey('use-official-still-cloud'),
                  ),
                ),
                ButtonSegment<_SyncServerPreset>(
                  value: _SyncServerPreset.selfHosted,
                  icon: const Icon(Icons.dns_outlined, size: 16),
                  label: Text(l10n.syncPresetSelfHosted),
                ),
              ],
              selected: {_preset},
              onSelectionChanged: !interactive
                  ? null
                  : (selection) {
                      final next = selection.first;
                      if (next == _SyncServerPreset.official) {
                        _applyOfficialPreset();
                      } else {
                        setState(() => _preset = _SyncServerPreset.selfHosted);
                      }
                    },
            ),
            const SizedBox(height: 12),
            if (_preset == _SyncServerPreset.official)
              Text(
                l10n.stillCloudPresetDescription,
                key: const ValueKey('still-cloud-preset-summary'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            else ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextFormField(
                      key: const ValueKey('sync-cloud-url'),
                      controller: _cloudController,
                      enabled: interactive,
                      onChanged: (value) => widget.draft.cloudBaseUrl = value,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(
                        labelText: l10n.cloudServiceUrl,
                        hintText: 'https://still.example.com',
                      ),
                      validator: _validateServerUrl,
                    ),
                  ),
                  if (widget.controller.supportsServerProbe) ...[
                    const SizedBox(width: 8),
                    StillFormAction(
                      child: OutlinedButton.icon(
                        key: const ValueKey('detect-sync-server'),
                        onPressed: interactive ? _detectServer : null,
                        icon: _detecting
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.radar_outlined, size: 18),
                        label: Text(l10n.syncServerDetect),
                      ),
                    ),
                  ],
                ],
              ),
              if (_detectedInfo != null) ...[
                const SizedBox(height: 10),
                Row(
                  key: const ValueKey('detected-server-banner'),
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      size: 18,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _detectedInfo!.isSelfHosted
                            ? l10n.syncServerDetectedSelfHosted(
                                _detectedInfo!.version,
                              )
                            : l10n.syncServerDetectedHosted(
                                _detectedInfo!.version,
                              ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
              if (_detectError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _detectError!,
                  key: const ValueKey('detect-server-error'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              CheckboxListTile(
                key: const ValueKey('sync-allow-private-http'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _allowPrivateHttp,
                onChanged: !interactive
                    ? null
                    : (value) => setState(() {
                        _allowPrivateHttp = value ?? false;
                        widget.draft.allowInsecurePrivateNetwork =
                            _allowPrivateHttp;
                      }),
                title: Text(l10n.syncAllowPrivateHttpTitle),
                subtitle: Text(l10n.syncAllowPrivateHttpSubtitle),
              ),
              const SizedBox(height: 12),
              SegmentedButton<SyncAuthMode>(
                key: const ValueKey('sync-auth-mode-selector'),
                segments: [
                  ButtonSegment<SyncAuthMode>(
                    value: SyncAuthMode.password,
                    label: Text(l10n.syncAuthModePassword),
                  ),
                  const ButtonSegment<SyncAuthMode>(
                    value: SyncAuthMode.oidc,
                    label: Text('OIDC'),
                  ),
                ],
                selected: {_authMode},
                onSelectionChanged: !interactive
                    ? null
                    : (selection) => setState(() {
                        _authMode = selection.first;
                        widget.draft.authMode = _authMode;
                      }),
              ),
              if (_authMode == SyncAuthMode.oidc) ...[
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('sync-oidc-issuer'),
                  controller: _issuerController,
                  enabled: interactive,
                  onChanged: (value) => widget.draft.issuer = value,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(labelText: l10n.oidcIssuer),
                  validator: _validateServerUrl,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('sync-oidc-client-id'),
                  controller: _clientController,
                  enabled: interactive,
                  onChanged: (value) => widget.draft.clientId = value,
                  decoration: InputDecoration(labelText: l10n.oidcClientId),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? l10n.syncErrorConfiguration
                      : null,
                ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('save-sync-configuration'),
          onPressed: !interactive
              ? null
              : () {
                  if (!(_formKey.currentState?.validate() ?? false)) return;
                  Navigator.pop(
                    context,
                    SyncServiceConfiguration(
                      cloudBaseUrl: _cloudController.text.trim(),
                      authMode: _authMode,
                      issuer: _authMode == SyncAuthMode.oidc
                          ? _issuerController.text.trim()
                          : '',
                      clientId: _authMode == SyncAuthMode.oidc
                          ? _clientController.text.trim()
                          : '',
                      allowInsecurePrivateNetwork: _allowPrivateHttp,
                    ),
                  );
                },
          child: Text(l10n.saveConfiguration),
        ),
      ],
    );
  }

  Future<void> _detectServer() async {
    final urlError = _validateServerUrl(_cloudController.text);
    if (urlError != null) {
      setState(() => _detectError = urlError);
      return;
    }
    setState(() {
      _detecting = true;
      _detectError = null;
    });
    try {
      final info = await widget.controller.probeSyncServer(
        _cloudController.text.trim(),
        allowInsecurePrivateNetwork: _allowPrivateHttp,
      );
      if (!mounted) return;
      final preferred = info.preferredAuthMode;
      setState(() {
        _detecting = false;
        _detectedInfo = info;
        _authMode = preferred;
        widget.draft
          ..detectedServerInfo = info
          ..authMode = preferred;
        if (info.oidc != null) {
          _issuerController.text = info.oidc!.issuer;
          _clientController.text = info.oidc!.clientId;
          widget.draft
            ..issuer = info.oidc!.issuer
            ..clientId = info.oidc!.clientId;
        }
      });
    } on SyncServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _detecting = false;
        _detectedInfo = null;
        _detectError = error.code == 'insecure_service_configuration'
            ? context.l10n.syncErrorHttpsRequired
            : context.l10n.syncErrorServerReachCode(error.code);
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _detecting = false;
        _detectedInfo = null;
        _detectError = context.l10n.syncErrorServerConnect;
      });
    }
  }

  String? _validateServerUrl(String? value) {
    final uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
      return context.l10n.syncErrorConfiguration;
    }
    try {
      validateSyncRemoteUri(uri, allowPrivateNetwork: _allowPrivateHttp);
      return null;
    } on SyncServiceException {
      return context.l10n.syncErrorConfiguration;
    }
  }
}
