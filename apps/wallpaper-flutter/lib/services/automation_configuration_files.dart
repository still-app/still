import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'window_control.dart';

const maximumAutomationFileBytes = 1024 * 1024;

class ImportedAutomationSource {
  const ImportedAutomationSource({required this.path, required this.text});
  final String path;
  final String text;
}

class AutomationConfigurationFileException implements Exception {
  const AutomationConfigurationFileException(this.code);
  final String code;
  @override
  String toString() => code;
}

abstract interface class AutomationConfigurationFiles {
  Future<ImportedAutomationSource?> importJson({required String title});
  Future<String?> exportJson(String source, {required String title});
}

class NativeAutomationConfigurationFiles
    implements AutomationConfigurationFiles {
  const NativeAutomationConfigurationFiles({required this.canonicalPath});
  final String canonicalPath;

  @override
  Future<ImportedAutomationSource?> importJson({required String title}) async {
    final path = await WindowControl.pickFile(
      extensions: const ['json'],
      title: title,
    );
    if (path == null) return null;
    final file = File(path);
    if (await file.length() > maximumAutomationFileBytes) {
      throw const AutomationConfigurationFileException('file_too_large');
    }
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final block in file.openRead()) {
      length += block.length;
      if (length > maximumAutomationFileBytes) {
        throw const AutomationConfigurationFileException('file_too_large');
      }
      bytes.add(block);
    }
    final source = utf8.decode(bytes.takeBytes());
    if (jsonDecode(source) is! Map) {
      throw const AutomationConfigurationFileException('json_object_required');
    }
    return ImportedAutomationSource(path: path, text: source);
  }

  @override
  Future<String?> exportJson(String source, {required String title}) async {
    final bytes = utf8.encode(source);
    if (bytes.length > maximumAutomationFileBytes) {
      throw const AutomationConfigurationFileException('file_too_large');
    }
    final path = await WindowControl.saveFile(
      suggestedName: 'automation.json',
      extensions: const ['json'],
      title: title,
    );
    if (path == null) return null;
    final target = File(path), canonical = File(canonicalPath);
    var targetIdentity = target.absolute.path,
        canonicalIdentity = canonical.absolute.path;
    if (await target.exists())
      targetIdentity = await target.resolveSymbolicLinks();
    if (await canonical.exists())
      canonicalIdentity = await canonical.resolveSymbolicLinks();
    if (Platform.isWindows) {
      targetIdentity = targetIdentity.toLowerCase();
      canonicalIdentity = canonicalIdentity.toLowerCase();
    }
    if (targetIdentity == canonicalIdentity) {
      throw const AutomationConfigurationFileException(
        'canonical_export_forbidden',
      );
    }
    final staging = await target.parent.createTemp('.still-automation-export-');
    final pending = File(
      '${staging.path}${Platform.pathSeparator}pending.json',
    );
    final backup = File(
      '${staging.path}${Platform.pathSeparator}previous.json',
    );
    var preserveBackup = false;
    try {
      await pending.writeAsBytes(bytes, flush: true);
      if (await target.exists()) await target.rename(backup.path);
      try {
        await pending.rename(target.path);
      } on Object {
        if (await backup.exists()) {
          try {
            await backup.rename(target.path);
          } on Object {
            preserveBackup = true;
            throw FileSystemException(
              'The previous export is preserved at ${backup.path}',
              target.path,
            );
          }
        }
        rethrow;
      }
    } finally {
      if (!preserveBackup) await staging.delete(recursive: true);
    }
    return target.path;
  }
}
