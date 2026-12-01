import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../platform/platform_driver_manager.dart';
import '../../../services/window_control.dart';
import '../../../widgets/command_driver_configuration_panel.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../displays.dart';
import '../drivers.dart';
import 'driver_authorization.dart';

class PlatformDriversPanel extends StatelessWidget {
  const PlatformDriversPanel({
    super.key,
    required this.displays,
    required this.drivers,
    required this.fallbackAsset,
    this.enabled = true,
  });
  final WallpaperDisplays displays;
  final WallpaperDrivers drivers;
  final WallpaperAsset? Function() fallbackAsset;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final view = drivers.view;
    final ready = enabled && !view.busy;
    final capabilities = displays.view.capabilities;
    final error = view.error ?? displays.view.error;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.platformAdapter,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 4),
        Text(l10n.platformAdapterDescription),
      ],
    );
    final actions = Wrap(
      spacing: 8,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('install-platform-driver'),
          onPressed: !ready
              ? null
              : () async {
                  try {
                    final path = await WindowControl.pickDirectory();
                    if (path != null && path.isNotEmpty)
                      await drivers.install(path);
                  } catch (error) {
                    if (context.mounted) _showError(context, error);
                  }
                },
          icon: const Icon(Icons.create_new_folder_outlined),
          label: Text(l10n.installDriver),
        ),
        IconButton(
          key: const ValueKey('refresh-platform-drivers'),
          tooltip: l10n.rescanDrivers,
          onPressed: ready ? drivers.refresh : null,
          icon: view.busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
        ),
      ],
    );
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, bounds) => bounds.maxWidth < 560
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [title, const SizedBox(height: 12), actions],
                  )
                : Row(
                    children: [
                      Expanded(child: title),
                      const SizedBox(width: 12),
                      actions,
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          if (error != null) ...[
            Text(
              localizedPlatformError(l10n, error),
              key: const ValueKey('platform-driver-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 12),
          ],
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.memory),
            title: Text(l10n.nativeAdapter),
            subtitle: Text(
              view.selectionMode == 'disabled'
                  ? l10n.driversDisabled
                  : capabilities?.adapter == 'unavailable'
                  ? localizedPlatformError(
                      l10n,
                      capabilities?.limitation ?? 'driver_unavailable',
                    )
                  : capabilities?.adapter ?? l10n.detectingDesktop,
            ),
            trailing: FilledButton(
              key: const ValueKey('native-platform-driver'),
              onPressed: ready && view.selectionMode != 'automatic'
                  ? drivers.useNative
                  : null,
              child: Text(
                view.selectionMode == 'automatic' ? l10n.inUse : l10n.useNative,
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: ready && view.selectionMode != 'disabled'
                  ? drivers.disable
                  : null,
              child: Text(
                view.selectionMode == 'disabled'
                    ? l10n.driversDisabled
                    : l10n.disableDrivers,
              ),
            ),
          ),
          for (final driver in view.drivers) ...[
            const SizedBox(height: 10),
            _DriverTile(drivers: drivers, driver: driver, enabled: ready),
            if (driver.authorized &&
                (driver.manifest?.supportsCurrentPlatform ?? false) &&
                driver.manifest?.configuration?.kind == 'command')
              _CommandConfiguration(
                key: ValueKey(
                  'command-form:${driver.id}:${driver.manifest?.version}',
                ),
                drivers: drivers,
                driver: driver,
                enabled: ready,
                fallbackAsset: fallbackAsset,
              ),
          ],
          if (view.drivers.isEmpty) ...[
            const SizedBox(height: 12),
            Text(
              l10n.driverInstallHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _DriverTile extends StatelessWidget {
  const _DriverTile({
    required this.drivers,
    required this.driver,
    required this.enabled,
  });
  final WallpaperDrivers drivers;
  final PlatformDriverRecord driver;
  final bool enabled;
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final manifest = driver.manifest;
    final incompatible =
        driver.error?.startsWith('unsupported_platform:') ?? false;
    final actual = driver.runtimeCapabilities;
    return TonalSection(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                incompatible
                    ? Icons.inventory_2_outlined
                    : driver.error == null
                    ? Icons.terminal
                    : Icons.warning_amber,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      manifest == null
                          ? driver.name
                          : '${manifest.name}  ${manifest.version}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      incompatible
                          ? l10n.driverBundledOtherSystem
                          : driver.error != null
                          ? localizedPlatformError(l10n, driver.error!)
                          : actual?.limitation ?? driver.id,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (driver.bundled)
                      Text(
                        l10n.driverBundled,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    if (driver.active && actual != null)
                      Text(
                        '${actual.adapter} · ${actual.desktop ? l10n.desktopWallpaperCapability : ''}'
                        '${actual.perDisplay ? ' · ${l10n.perDisplayCapability}' : ''}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (manifest != null && driver.error == null) ...[
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (driver.authorized)
                  TextButton(
                    onPressed: enabled
                        ? () => drivers.revoke(manifest.id)
                        : null,
                    child: Text(l10n.revokeAuthorization),
                  ),
                FilledButton(
                  key: ValueKey('platform-driver-${manifest.id}'),
                  onPressed: !enabled || driver.active
                      ? null
                      : () async {
                          try {
                            if (driver.authorized) {
                              await drivers.select(manifest.id);
                            } else {
                              await reviewWallpaperDriver(
                                context,
                                drivers,
                                driver,
                              );
                            }
                          } catch (error) {
                            if (context.mounted) _showError(context, error);
                          }
                        },
                  child: Text(
                    driver.active
                        ? l10n.inUse
                        : driver.authorized
                        ? l10n.enable
                        : l10n.reviewAuthorize,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CommandConfiguration extends StatefulWidget {
  const _CommandConfiguration({
    super.key,
    required this.drivers,
    required this.driver,
    required this.enabled,
    required this.fallbackAsset,
  });
  final WallpaperDrivers drivers;
  final PlatformDriverRecord driver;
  final bool enabled;
  final WallpaperAsset? Function() fallbackAsset;
  @override
  State<_CommandConfiguration> createState() => _CommandConfigurationState();
}

class _CommandConfigurationState extends State<_CommandConfiguration> {
  late final service = widget.drivers.configuration(widget.driver.id);
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final currentService = service;
    if (currentService == null) return const SizedBox.shrink();
    return ExpansionTile(
      key: ValueKey('driver-command-configuration-${widget.driver.id}'),
      title: Text(l10n.driverCommandTemplatesTitle),
      subtitle: Text(l10n.driverCommandTemplatesSubtitle),
      children: [
        CommandDriverConfigurationPanel(
          service: currentService,
          enabled: widget.enabled,
          onSave: (config) => widget.drivers.saveConfiguration(
            widget.driver.id,
            currentService,
            config,
          ),
          onTest: (config) => widget.drivers.testConfiguration(
            widget.driver.id,
            config,
            fallbackAsset: widget.fallbackAsset(),
            language: Localizations.localeOf(context).toLanguageTag(),
          ),
        ),
      ],
    );
  }
}

void _showError(BuildContext context, Object error) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(localizedPlatformError(context.l10n, error.toString())),
      ),
    );
