import 'dart:io';

class LaunchOptions {
  const LaunchOptions({
    required this.dataRoot,
    required this.contentArguments,
    this.background = false,
    this.storageMode,
  });

  final String? dataRoot;
  final String? storageMode;
  final List<String> contentArguments;
  final bool background;

  /// Resolve local image arguments in the launching process, before IPC can
  /// hand them to an owner with a different working directory. Unknown flags
  /// and URI schemes keep their meaning for future entry points.
  List<String> resolveContentArguments({String? workingDirectory}) {
    final image = RegExp(r'\.(?:jpe?g|png|webp)$', caseSensitive: false);
    final scheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:');
    return List.unmodifiable(
      contentArguments.map((argument) {
        final windowsDrive =
            Platform.isWindows && RegExp(r'^[A-Za-z]:').hasMatch(argument);
        if (!image.hasMatch(argument) ||
            (scheme.hasMatch(argument) && !windowsDrive))
          return argument;
        final file = File(argument);
        if (workingDirectory == null || file.isAbsolute || windowsDrive)
          return file.absolute.path;
        return File(
          '${Directory(workingDirectory).absolute.path}${Platform.pathSeparator}$argument',
        ).absolute.path;
      }),
    );
  }

  factory LaunchOptions.parse(List<String> arguments) {
    String? root;
    String? storageMode;
    var options = true;
    var background = false;
    final content = <String>[];
    for (var index = 0; index < arguments.length; index++) {
      final argument = arguments[index];
      if (options && argument == '--') {
        options = false;
      } else if (options &&
          (argument == '--portable-root' ||
              argument.startsWith('--portable-root='))) {
        if (root != null)
          throw const FormatException('Specify --portable-root only once.');
        if (argument == '--portable-root') {
          if (index + 1 >= arguments.length ||
              arguments[index + 1].startsWith('--')) {
            throw const FormatException(
              '--portable-root requires a directory path.',
            );
          }
          root = arguments[++index];
        } else {
          root = argument.substring('--portable-root='.length);
        }
        if (root.isEmpty || root.contains('\u0000')) {
          throw const FormatException(
            '--portable-root requires a valid directory path.',
          );
        }
      } else if (options &&
          (argument == '--storage-mode' ||
              argument.startsWith('--storage-mode='))) {
        if (storageMode != null)
          throw const FormatException('Specify --storage-mode only once.');
        if (argument == '--storage-mode') {
          if (++index >= arguments.length)
            throw const FormatException(
              '--storage-mode requires portable or installed.',
            );
          storageMode = arguments[index];
        } else {
          storageMode = argument.substring('--storage-mode='.length);
        }
        if (storageMode != 'portable' && storageMode != 'installed') {
          throw const FormatException(
            '--storage-mode requires portable or installed.',
          );
        }
      } else if (options && argument == '--background') {
        background = true;
      } else {
        content.add(argument);
      }
    }
    if (root != null && storageMode == 'installed') {
      throw const FormatException(
        'Choose either --portable-root or --storage-mode=installed.',
      );
    }
    return LaunchOptions(
      dataRoot: root,
      storageMode: storageMode,
      contentArguments: List.unmodifiable(content),
      background: background,
    );
  }
}
