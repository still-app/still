import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// Package artwork without an extra host frame.
class PluginIdentityMark extends StatelessWidget {
  const PluginIdentityMark({super.key, this.logo, this.size = 36});
  final Uint8List? logo;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: logo?.isNotEmpty == true
        ? Image.memory(
            logo!,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => _fallback(context),
          )
        : _fallback(context),
  );

  Widget _fallback(BuildContext context) => Icon(
    Icons.extension_outlined,
    size: size * .75,
    color: Theme.of(context).colorScheme.onSurface,
  );
}

class PluginInstallStatus extends StatelessWidget {
  const PluginInstallStatus({
    super.key,
    required this.label,
    required this.installed,
  });
  final String label;
  final bool installed;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (installed) ...[
        const Icon(Icons.check_rounded, size: 14),
        const SizedBox(width: 4),
      ],
      Flexible(
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    ],
  );
}
