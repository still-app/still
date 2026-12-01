import 'package:material_ui/material_ui.dart';

import '../theme/still_design_system.dart';

/// Matches an action's visible surface to the labelled field beside it.
/// Validation/help text belongs below the field and never stretches the action.
class StillFormAction extends StatelessWidget {
  const StillFormAction({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final height =
        StillMetrics.formControlHeight +
        (MediaQuery.textScalerOf(context).scale(26) - 26).clamp(
          0,
          double.infinity,
        );
    final size = WidgetStatePropertyAll(
      Size(StillMetrics.controlHeight, height),
    );
    ButtonStyle style(ButtonStyle? current) =>
        (current ?? const ButtonStyle()).copyWith(
          minimumSize: size,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
        );
    return Theme(
      data: theme.copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: style(theme.filledButtonTheme.style),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: style(theme.elevatedButtonTheme.style),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: style(theme.outlinedButtonTheme.style),
        ),
        textButtonTheme: TextButtonThemeData(
          style: style(theme.textButtonTheme.style),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: style(theme.iconButtonTheme.style),
        ),
      ),
      child: child,
    );
  }
}
