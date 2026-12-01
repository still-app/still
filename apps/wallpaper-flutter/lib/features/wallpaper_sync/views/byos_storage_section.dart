import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../byos_storage.dart';
import '../controller.dart';

class ByosStorageSection extends StatefulWidget {
  const ByosStorageSection({super.key, required this.controller});

  final WallpaperSyncController controller;

  @override
  State<ByosStorageSection> createState() => _ByosStorageSectionState();
}

class _ByosStorageSectionState extends State<ByosStorageSection> {
  late ByosStorageKind _kind;
  late final TextEditingController _endpointCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _secretCtrl;
  late final TextEditingController _bucketCtrl;
  late final TextEditingController _regionCtrl;
  late final TextEditingController _prefixCtrl;
  late final TextEditingController _passphraseCtrl;
  late bool _allowLanHttp;
  bool _expanded = false;
  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.byosConfig;
    _kind = cfg.kind;
    _endpointCtrl = TextEditingController(text: cfg.endpointUrl);
    _usernameCtrl = TextEditingController(text: cfg.username);
    _secretCtrl = TextEditingController(text: cfg.secret);
    _bucketCtrl = TextEditingController(text: cfg.bucket);
    _regionCtrl = TextEditingController(
      text: cfg.region.isEmpty ? 'auto' : cfg.region,
    );
    _prefixCtrl = TextEditingController(
      text: cfg.prefix.isEmpty ? 'still-blobs' : cfg.prefix,
    );
    _passphraseCtrl = TextEditingController(text: cfg.e2eePassphrase);
    _allowLanHttp = cfg.allowInsecurePrivateNetwork;
  }

  @override
  void dispose() {
    _endpointCtrl.dispose();
    _usernameCtrl.dispose();
    _secretCtrl.dispose();
    _bucketCtrl.dispose();
    _regionCtrl.dispose();
    _prefixCtrl.dispose();
    _passphraseCtrl.dispose();
    super.dispose();
  }

  ByosStorageConfig _draftConfig() => ByosStorageConfig(
    kind: _kind,
    endpointUrl: _endpointCtrl.text.trim(),
    username: _usernameCtrl.text.trim(),
    secret: _secretCtrl.text,
    bucket: _bucketCtrl.text.trim(),
    region: _regionCtrl.text.trim().isEmpty ? 'auto' : _regionCtrl.text.trim(),
    prefix: _prefixCtrl.text.trim(),
    e2eePassphrase: _passphraseCtrl.text,
    allowInsecurePrivateNetwork: _allowLanHttp,
  );

  Future<void> _testConnection() async {
    final l10n = context.l10n;
    final draft = _draftConfig();
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    try {
      await widget.controller.testByosConnection(draft);
      if (!mounted) return;
      setState(() {
        _statusMessage = l10n.wallpaperSyncByosTestSuccess;
        _statusIsError = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _statusMessage = error.toString();
        _statusIsError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final draft = _draftConfig();
    setState(() {
      _busy = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    try {
      await widget.controller.updateByosConfig(draft);
      if (!mounted) return;
      setState(() {
        _statusMessage = l10n.wallpaperSyncByosSaved;
        _statusIsError = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _statusMessage = error.toString();
        _statusIsError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeByos = widget.controller.byosConfig.enabled;
    final summary = activeByos
        ? l10n.wallpaperSyncLocalStorageSummaryByos
        : l10n.wallpaperSyncLocalStorageSummaryRelay;

    return TonalSection(
      key: const ValueKey('wallpaper-sync-byos-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    activeByos
                        ? Icons.cloud_done_outlined
                        : Icons.enhanced_encryption_outlined,
                    size: 20,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.wallpaperSyncLocalStorageTitle,
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          summary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 12),
            SegmentedButton<ByosStorageKind>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ByosStorageKind.none,
                  label: Text(
                    l10n.wallpaperSyncByosModeDefault,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: ByosStorageKind.webdav,
                  label: Text(
                    l10n.wallpaperSyncByosModeWebdav,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: ByosStorageKind.s3,
                  label: Text(
                    l10n.wallpaperSyncByosModeS3,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (values) =>
                  setState(() => _kind = values.first),
            ),
            if (_kind != ByosStorageKind.none) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _endpointCtrl,
                decoration: InputDecoration(
                  labelText: l10n.wallpaperSyncByosEndpointLabel,
                  hintText: _kind == ByosStorageKind.webdav
                      ? l10n.wallpaperSyncByosEndpointHintWebdav
                      : l10n.wallpaperSyncByosEndpointHintS3,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              if (_kind == ByosStorageKind.s3) ...[
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _bucketCtrl,
                        decoration: InputDecoration(
                          labelText: l10n.wallpaperSyncByosBucketLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _regionCtrl,
                        decoration: InputDecoration(
                          labelText: l10n.wallpaperSyncByosRegionLabel,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _usernameCtrl,
                      decoration: InputDecoration(
                        labelText: _kind == ByosStorageKind.s3
                            ? l10n.wallpaperSyncByosAccessKeyLabel
                            : l10n.wallpaperSyncByosUsernameLabel,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _secretCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: _kind == ByosStorageKind.s3
                            ? l10n.wallpaperSyncByosSecretKeyLabel
                            : l10n.wallpaperSyncByosPasswordLabel,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _prefixCtrl,
                decoration: InputDecoration(
                  labelText: l10n.wallpaperSyncByosPrefixLabel,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              StillGlassSwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.wallpaperSyncByosAllowLanHttp),
                value: _allowLanHttp,
                onChanged: (value) => setState(() => _allowLanHttp = value),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _passphraseCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l10n.wallpaperSyncE2eePassphraseLabel,
                helperText: l10n.wallpaperSyncE2eePassphraseHint,
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _statusIsError
                      ? colorScheme.error
                      : colorScheme.primary,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_kind != ByosStorageKind.none) ...[
                  OutlinedButton(
                    onPressed: _busy ? null : _testConnection,
                    child: Text(l10n.wallpaperSyncByosTestButton),
                  ),
                  const SizedBox(width: 10),
                ],
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Text(l10n.wallpaperSyncByosSaveButton),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
