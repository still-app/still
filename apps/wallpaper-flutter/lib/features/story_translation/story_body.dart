import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/wallpaper_asset.dart';
import '../../models/wallpaper_story.dart';
import '../../services/story_translation_service.dart';

/// Presentation owned by the text-processing capability, injected into the
/// library's story slot. Selection and language scheduling stay with the owner.
class StoryTranslationBody extends StatelessWidget {
  const StoryTranslationBody({
    super.key,
    required this.service,
    required this.asset,
    required this.originalFallback,
  });
  final StoryTranslationService service;
  final WallpaperAsset asset;
  final Widget originalFallback;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) {
      if (!service.enabled ||
          service.original != WallpaperStory.fromAsset(asset).body) {
        return originalFallback;
      }
      final theme = Theme.of(context);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (service.busy)
                Text(
                  context.l10n.storyTranslating,
                  style: theme.textTheme.labelSmall,
                ),
              if (service.hasTranslation)
                TextButton.icon(
                  key: const ValueKey('story-toggle-original'),
                  onPressed: () =>
                      service.setShowOriginal(!service.showOriginal),
                  icon: const Icon(Icons.translate, size: 16),
                  label: Text(
                    service.showOriginal
                        ? context.l10n.storyShowTranslation
                        : context.l10n.storyShowOriginal,
                  ),
                ),
              if (service.error != null)
                TextButton.icon(
                  key: const ValueKey('story-translation-retry'),
                  onPressed: service.translateCurrent,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: Text(context.l10n.storyTranslationRetry),
                ),
            ],
          ),
          if (service.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                context.l10n.storyTranslationFailed,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          if (!service.hasTranslation || service.showOriginal)
            originalFallback
          else
            Text(
              service.displayText,
              style: theme.textTheme.bodyLarge?.copyWith(height: 1.65),
            ),
        ],
      );
    },
  );
}
