import 'package:material_ui/material_ui.dart';

import '../capabilities/image_preview.dart';
import '../capabilities/wallpaper_actions.dart';
import '../features/account_workspace/plugin.dart';
import '../features/automation_workspace/plugin.dart';
import '../features/library_workspace/plugin.dart';
import '../features/library_workspace/presentation/library_status.dart';
import '../features/library_workspace/presentation/slots.dart';
import '../features/plugins_workspace/plugin.dart';
import '../features/plugins_workspace/slots.dart';
import '../features/settings_workspace/plugin.dart';
import '../features/sources/source_badge.dart';
import '../features/sources_workspace/plugin.dart';
import '../features/sources_workspace/views/plugin_source_configuration.dart';
import '../features/story_translation/story_body.dart';
import '../features/wallpaper_session/plugin.dart';
import '../features/wallpaper_sync/views/sync_panel.dart';
import '../features/widgets_workspace/plugin.dart';
import '../l10n/l10n.dart';
import '../models/wallpaper_asset.dart';
import '../plugins/contribution_region.dart';
import '../plugins/plugin_contributions.dart';
import '../plugins/sandbox_ui_contributions.dart';
import '../state/still_app_state.dart';
import '../widgets/content_policy_settings.dart';
import '../widgets/still_glass_dialog.dart';

/// Owns presentation composition only. Domain data and task lifetimes remain
/// with their sessions; the window receives complete declared page surfaces.
final class ApplicationPresentation {
  ApplicationPresentation(this.state) {
    actions = state.wallpaperSession;
    preview = state.wallpaperSession.preview;
    library = LibraryWorkspacePlugin(
      controller: state.library,
      actions: actions,
      preview: preview,
      slots: LibraryPresentationSlots(
        storyBody: (context, asset, originalFallback) => StoryTranslationBody(
          service: state.storyTranslation,
          asset: asset,
          originalFallback: originalFallback,
        ),
        sourceBadge: (context, asset) => SourceBadge(
          asset: asset,
          plugin: state.pluginsWorkspace.sourcePluginById(asset.sourcePluginId),
        ),
        toolbarActions: [(context) => _LibraryDomainActions(state: state)],
      ),
    );
    contributions.attach(library);
    wallpaper = WallpaperSessionPlugin(
      session: state.wallpaperSession,
      assetLookup: state.library.asset,
      resolveEntryAsset: (entry) => state.library.resolveAsset(
        id: entry.wallpaperId,
        sourceUri: entry.sourceUri,
        title: entry.title,
      ),
      fallbackAsset: () =>
          state.library.view.selected ?? state.library.assets.firstOrNull,
      showAsset: (id) {
        state.selectSection(AppSection.library);
        state.library.select(id, reveal: true);
      },
      chooseWallpaper: (_) => state.selectSection(AppSection.library),
      isFavorite: (id) => state.library.savedState.favoriteIds.contains(id),
      onToggleFavorite: state.library.toggleFavorite,
      favoritesListenable: state.library,
      historyExtensions: (_) =>
          PluginContentRegion(contributions: contributions, name: 'history'),
      displayExtensions: [
        (_) =>
            PluginContentRegion(contributions: contributions, name: 'displays'),
        (_) => _EnabledDisplayEnhancements(state: state),
      ],
    );
    contributions.attach(wallpaper);
    automation = AutomationWorkspacePlugin(
      controller: state.automationWorkspace,
      sources: state.sources,
      displays: state.wallpaperSession.displays,
      processing: state.wallpaperSession.processing,
      processingChanges: state.wallpaperSession.preview,
      sourcePluginName: (id) =>
          state.pluginsWorkspace.sourcePluginById(id)?.name,
      extensions: (_) =>
          PluginContentRegion(contributions: contributions, name: 'rotation'),
    );
    contributions.attach(automation);
    sources = SourcesWorkspacePlugin(
      controller: state.sourcesWorkspace,
      onOpenPlugins: () => state.selectSection(AppSection.plugins),
      onOpenHome: () => state.selectSection(AppSection.library),
      extensions: (_) =>
          PluginContentRegion(contributions: contributions, name: 'sources'),
    );
    contributions.attach(sources);
    widgets = WidgetsWorkspacePlugin(
      controller: state.widgetsWorkspace,
      onOpenPlugins: () => state.selectSection(AppSection.plugins),
      extensions: (_) =>
          PluginContentRegion(contributions: contributions, name: 'widgets'),
    );
    contributions.attach(widgets);
    plugins = PluginsWorkspacePlugin(
      controller: state.pluginsWorkspace,
      slots: PluginsWorkspaceSlots(
        sourceConfiguration: (_, plugin) => SourcePluginConfiguration(
          controller: state.sourcesWorkspace,
          pluginId: plugin.id,
          onManage: () => state.selectSection(AppSection.sources),
        ),
        setSourceEnabled: state.sourcesWorkspace.setPluginEnabled,
        setProcessorEnabled: state.wallpaperSession.setProcessorEnabled,
        refreshEnhancement: state.wallpaperSession.refreshEnhancement,
        processingChanges: state.wallpaperSession.preview,
        setWidgetEnabled: state.widgetsWorkspace.setPluginEnabled,
        onManageWidgets: () => state.selectPluginPage(widgets.route),
        widgetsChanges: state.widgetsWorkspace,
        onManageAccountSync: () => state.selectSection(AppSection.accountSync),
      ),
    );
    contributions.attach(plugins);
    account = AccountWorkspacePlugin(
      controller: state.accountWorkspace,
      extensions: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PluginContentRegion(
            contributions: contributions,
            name: 'account_sync',
          ),
          ListenableBuilder(
            listenable: state.wallpaperSync,
            builder: (context, _) {
              if (!state.wallpaperSync.pluginEnabled) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: WallpaperSyncPanel(controller: state.wallpaperSync),
              );
            },
          ),
        ],
      ),
    );
    contributions.attach(account);
    settings = SettingsWorkspacePlugin(
      controller: state.settingsWorkspace,
      libraryStatus: (_) => LibraryStatusTile(controller: state.library),
      extensions: (_) =>
          PluginContentRegion(contributions: contributions, name: 'settings'),
    );
    contributions.attach(settings);
    sandbox = SandboxUiContributions(
      service: state.pluginUi,
      contributions: contributions,
    );
    state.bindPluginContributions(
      contributions,
      libraryRoute: library.route,
      domainRoutes: {
        AppSection.history: wallpaper.historyRoute,
        AppSection.displays: wallpaper.displaysRoute,
        AppSection.rotation: automation.route,
        AppSection.sources: sources.route,
        AppSection.plugins: plugins.route,
        AppSection.accountSync: account.route,
        AppSection.settings: settings.route,
      },
    );
  }

  final StillAppState state;
  final contributions = PluginContributions();
  late final WallpaperActions actions;
  late final ImagePreviewCapability preview;
  late final LibraryWorkspacePlugin library;
  late final WallpaperSessionPlugin wallpaper;
  late final AutomationWorkspacePlugin automation;
  late final SourcesWorkspacePlugin sources;
  late final WidgetsWorkspacePlugin widgets;
  late final PluginsWorkspacePlugin plugins;
  late final AccountWorkspacePlugin account;
  late final SettingsWorkspacePlugin settings;
  late final SandboxUiContributions sandbox;

  void dispose() {
    sandbox.dispose();
    contributions.detach(library.ownerId);
    contributions.detach(wallpaper.ownerId);
    contributions.detach(automation.ownerId);
    contributions.detach(sources.ownerId);
    contributions.detach(widgets.ownerId);
    contributions.detach(plugins.ownerId);
    contributions.detach(account.ownerId);
    contributions.detach(settings.ownerId);
    library.dispose();
    wallpaper.dispose();
    automation.dispose();
    sources.dispose();
    widgets.dispose();
    plugins.dispose();
    account.dispose();
    settings.dispose();
    contributions.dispose();
  }
}

/// Transitional domain navigation injected into the library toolbar. The
/// library's own refresh/import/filter controls never read these services.
class _LibraryDomainActions extends StatelessWidget {
  const _LibraryDomainActions({required this.state});
  final StillAppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      state,
      state.sources,
      state.library.contentPolicy,
    ]),
    builder: (context, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (state.wallpaperSession.view.canSetDesktop)
          IconButton(
            key: const ValueKey('open-rotation-controls'),
            tooltip: context.l10n.rotationPlayback,
            onPressed: () => state.selectSection(AppSection.rotation),
            icon: Icon(
              Icons.slideshow_outlined,
              color: state.automationWorkspace.view.enabled
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
          ),
        if (state.library.contentPolicy.plugins.isNotEmpty)
          IconButton(
            key: const ValueKey('home-feed-settings'),
            tooltip: context.l10n.sourceMixSettings,
            icon: const Icon(Icons.tune),
            onPressed: () {
              if (state.library.contentPolicy.declaredUiPluginIds.isNotEmpty) {
                state.selectSection(AppSection.sources);
                return;
              }
              showStillDialog<void>(
                context: context,
                builder: (context) => StillGlassDialog(
                  maxWidth: 480,
                  content: ContentPolicySettings(
                    controller: state.library.contentPolicy,
                    sources: state.sources.instances,
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(context.l10n.closeAction),
                    ),
                  ],
                ),
              );
            },
          ),
        if (state.pluginsWorkspace.sourcePlugins.isNotEmpty)
          IconButton(
            key: const ValueKey('add-source-button'),
            tooltip: context.l10n.addSource,
            onPressed: () => state.selectSection(AppSection.sources),
            icon: const Icon(Icons.add),
          ),
      ],
    ),
  );
}

class _EnabledDisplayEnhancements extends StatelessWidget {
  const _EnabledDisplayEnhancements({required this.state});
  final StillAppState state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      state.pluginsWorkspace,
      state.wallpaperSession.preview,
    ]),
    builder: (context, _) {
      final processing = state.wallpaperSession.processing;
      final enabled = processing.plugins
          .where((p) => p.enhancement != null && processing.isEnabled(p.id))
          .toList();
      if (enabled.isEmpty) return const SizedBox.shrink();
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.auto_fix_high_outlined),
        title: Text(context.l10n.enhanceTitle),
        subtitle: Text(enabled.map((p) => p.name).join(' · ')),
        trailing: TextButton(
          onPressed: () => state.selectSection(AppSection.plugins),
          child: Text(context.l10n.pluginActionConfigure),
        ),
      );
    },
  );
}
