import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../models/source_plugin.dart';
import '../services/external_link.dart';
import 'still_glass_dialog.dart';

/// Provider instructions stay in the plugin; the host only renders steps and
/// opens explicit HTTPS links. No provider-specific account flow lives here.
class SourceSetupGuidePanel extends StatelessWidget {
  const SourceSetupGuidePanel({
    super.key,
    required this.guide,
    this.ready = false,
    this.onSettings,
    this.onTest,
    this.busy = false,
  });
  final SourceSetupGuide guide;
  final bool ready, busy;
  final VoidCallback? onSettings, onTest;

  @override
  Widget build(BuildContext context) {
    final language = Localizations.localeOf(context).toLanguageTag();
    return ExpansionTile(
      key: ValueKey('source-setup-${SourceSetupGuide.text(guide.title, "en")}'),
      tilePadding: EdgeInsets.zero,
      initiallyExpanded: !ready,
      title: Text(SourceSetupGuide.text(guide.title, language)),
      children: [
        for (var index = 0; index < guide.steps.length; index++)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${index + 1}. ${SourceSetupGuide.text(guide.steps[index], language)}',
              ),
            ),
          ),
        if (!ready && guide.credentialGroups.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(context.l10n.sourceAuthorizationChoice),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final link in guide.links)
              TextButton.icon(
                icon: const Icon(Icons.open_in_new, size: 18),
                label: Text(
                  SourceSetupGuide.text(
                    (link['label']! as Map).cast<String, String>(),
                    language,
                  ),
                ),
                onPressed: () async {
                  final uri = Uri.tryParse(link['url']! as String);
                  if (uri == null ||
                      uri.scheme != 'https' ||
                      uri.host.isEmpty ||
                      uri.userInfo.isNotEmpty)
                    return;
                  if (!await ExternalLink.open(uri.toString()) &&
                      context.mounted) {
                    await showStillDialog<void>(
                      context: context,
                      builder: (context) => StillGlassDialog(
                        maxWidth: 440,
                        content: SelectableText(uri.toString()),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: Text(context.l10n.sourceBack),
                          ),
                        ],
                      ),
                    );
                  }
                },
              ),
            if (onSettings != null)
              OutlinedButton(
                onPressed: busy ? null : onSettings,
                child: Text(context.l10n.sourceSettings),
              ),
            if (onTest != null)
              FilledButton(
                onPressed: busy ? null : onTest,
                child: Text(context.l10n.sourceTestConnection),
              ),
          ],
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}
