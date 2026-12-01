import 'dart:io';

/// Read-only files distributed with the application, independent of user data.
/// Resolving resources never creates directories or probes neighbouring paths.
class ApplicationResources {
  ApplicationResources._(this.root, this.pluginPackages);

  factory ApplicationResources.discover({
    String? executablePath,
    String? operatingSystem,
  }) {
    final system = operatingSystem ?? Platform.operatingSystem;
    final windows = system == 'windows';
    final executable = Uri.file(
      executablePath ?? Platform.resolvedExecutable,
      windows: windows,
    );
    var directory = executable.resolve('.');

    // The macOS release puts optional packages beside the .app, rather than
    // inside its signed contents. Only recognise that exact bundle structure.
    final segments = directory.pathSegments
        .where((part) => part.isNotEmpty)
        .toList();
    if (system == 'macos' &&
        segments.length >= 3 &&
        segments.last == 'MacOS' &&
        segments[segments.length - 2] == 'Contents' &&
        segments[segments.length - 3].endsWith('.app')) {
      directory = directory.resolve('../../../');
    }

    return ApplicationResources._(
      Directory(directory.toFilePath(windows: windows)),
      Directory(
        directory.resolve('plugin-packages').toFilePath(windows: windows),
      ),
    );
  }

  /// Release directory: executable parent on Windows/Linux, .app parent on Mac.
  final Directory root;
  final Directory pluginPackages;
}
