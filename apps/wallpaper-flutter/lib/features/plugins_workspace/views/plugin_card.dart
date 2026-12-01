import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../theme/still_design_system.dart';
import '../../../widgets/glass_surface.dart';
import 'plugin_identity.dart';

/// Equal square glass cards with quiet identity and installation status.
class PluginCenterCard extends StatefulWidget {
  const PluginCenterCard({
    super.key,
    required this.id,
    required this.name,
    required this.version,
    required this.statusLabel,
    required this.installed,
    required this.selected,
    required this.onOpen,
    this.description = '',
    this.categoryLabel = '',
    this.logo,
    this.busy = false,
  });
  final String id, name, version, statusLabel, description, categoryLabel;
  final Uint8List? logo;
  final bool installed, selected, busy;
  final VoidCallback onOpen;
  @override
  State<PluginCenterCard> createState() => _PluginCenterCardState();
}

class _PluginCenterCardState extends State<PluginCenterCard> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final raised = _hovered || _focused || widget.selected;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        key: ValueKey('plugin-card-${widget.id}'),
        duration: StillMotion.duration(context, StillMotion.fast),
        curve: StillMotion.curve,
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: raised ? .10 : .04),
              blurRadius: raised ? 24 : 12,
              offset: Offset(0, raised ? 10 : 4),
            ),
          ],
        ),
        child: StillGlassSurface(
          grouped: true,
          blurSigma: 24,
          surfaceOpacity: isDark ? .24 : .30,
          foregroundColor: scheme.onSurface,
          border: Border.all(
            color: _focused
                ? scheme.onSurface
                : isDark
                ? Colors.white.withValues(alpha: raised ? .50 : .24)
                : scheme.onSurface.withValues(alpha: raised ? .26 : .14),
            width: _focused ? 1.5 : StillMetrics.hairline(context),
          ),
          child: AnimatedContainer(
            duration: StillMotion.duration(context, StillMotion.fast),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: raised ? .12 : .10),
                  Colors.white.withValues(alpha: .02),
                ],
              ),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: ValueKey('open-plugin-${widget.id}'),
                borderRadius: BorderRadius.zero,
                hoverColor: Colors.transparent,
                focusColor: Colors.transparent,
                highlightColor: Colors.transparent,
                splashColor: scheme.onSurface.withValues(alpha: .06),
                onFocusChange: (focused) => setState(() => _focused = focused),
                onTap: widget.onOpen,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.busy)
                      const LinearProgressIndicator(minHeight: 2)
                    else
                      const SizedBox(height: 2),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(StillSpace.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                PluginIdentityMark(logo: widget.logo),
                                const SizedBox(width: StillSpace.sm),
                                Expanded(
                                  child: Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: PluginInstallStatus(
                                      label: widget.statusLabel,
                                      installed: widget.installed,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: StillSpace.md),
                            Text(
                              widget.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: StillSpace.xs),
                            Expanded(
                              child: Text(
                                widget.description,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurface,
                                  height: 1.5,
                                ),
                              ),
                            ),
                            const SizedBox(height: StillSpace.sm),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    [
                                      if (widget.categoryLabel.isNotEmpty)
                                        widget.categoryLabel,
                                      'v${widget.version}',
                                    ].join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: StillSpace.xs),
                                Icon(
                                  widget.installed
                                      ? Icons.open_in_full
                                      : Icons.download_outlined,
                                  size: 16,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
