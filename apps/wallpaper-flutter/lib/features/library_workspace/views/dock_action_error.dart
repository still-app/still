import 'package:material_ui/material_ui.dart';

/// Presents Dock wallpaper action errors cleanly inside a replacing SnackBar.
void showWallpaperActionError(BuildContext context, Object error) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(error.toString())));
}
