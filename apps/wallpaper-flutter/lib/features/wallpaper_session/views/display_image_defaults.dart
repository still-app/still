import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/image_processor.dart';
import '../../../services/image_processing_service.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../controller.dart';

class DisplayImageDefaultsSection extends StatelessWidget {
  const DisplayImageDefaultsSection({required this.session, super.key});
  final WallpaperSession session;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, session.preview]),
    builder: (context, _) {
      if (session.processing.options.isEmpty) return const SizedBox.shrink();
      return TonalSection(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.l10n.displayImageDefaults,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(context.l10n.displayImageDefaultsHint),
            for (final display in session.displays.view.displays)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final field = DisplayImageDefaultField(
                      processing: session.processing,
                      displayId: display.id,
                      enabled: session.view.canSetDesktop,
                      onSave: session.setDefaultProcessing,
                    );
                    return bounds.maxWidth < 520
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(display.name),
                              const SizedBox(height: 10),
                              field,
                            ],
                          )
                        : Row(
                            children: [
                              Expanded(child: Text(display.name)),
                              const SizedBox(width: 24),
                              SizedBox(width: 260, child: field),
                            ],
                          );
                  },
                ),
              ),
          ],
        ),
      );
    },
  );
}

class DisplayImageDefaultField extends StatefulWidget {
  const DisplayImageDefaultField({
    super.key,
    required this.processing,
    required this.displayId,
    required this.enabled,
    required this.onSave,
  });
  final ImageProcessingService processing;
  final String displayId;
  final bool enabled;
  final Future<void> Function(ImageProcessingChoice choice, String displayId)
  onSave;
  @override
  State<DisplayImageDefaultField> createState() =>
      DisplayImageDefaultFieldState();
}

class DisplayImageDefaultFieldState extends State<DisplayImageDefaultField> {
  String? _error;
  @override
  Widget build(BuildContext context) => InputDecorator(
    decoration: InputDecoration(
      labelText: context.l10n.imageFit,
      errorText: _error,
      errorMaxLines: 4,
      enabled: widget.enabled,
    ),
    isEmpty: widget.processing.choiceFor(widget.displayId) == null,
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: widget.processing.choiceFor(widget.displayId)?.key,
        isExpanded: true,
        isDense: true,
        borderRadius: BorderRadius.zero,
        elevation: 0,
        items: [
          for (final option in widget.processing.options)
            DropdownMenuItem(
              value: option.key,
              child: Text(
                option.label(Localizations.localeOf(context).toLanguageTag()),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: !widget.enabled
            ? null
            : (key) async {
                final choice = widget.processing.options
                    .where((option) => option.key == key)
                    .firstOrNull;
                if (choice == null) return;
                try {
                  await widget.onSave(choice, widget.displayId);
                  if (mounted) setState(() => _error = null);
                } catch (error) {
                  if (mounted)
                    setState(
                      () => _error = localizedPlatformError(
                        context.l10n,
                        error.toString(),
                      ),
                    );
                }
              },
      ),
    ),
  );
}
