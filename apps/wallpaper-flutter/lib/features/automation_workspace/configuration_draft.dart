import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../services/automation_configuration_files.dart';
import '../../services/automation_controller.dart';

enum AutomationDraftStatus { saved, imported, exported, copied, restored }

/// Presentation state for the one automation document. It survives navigation
/// between its pages but owns no persisted configuration, scheduler or queue.
final class AutomationConfigurationDraft extends ChangeNotifier {
  AutomationConfigurationDraft({
    required this.controller,
    AutomationConfigurationFiles? files,
  }) : files =
           files ??
           NativeAutomationConfigurationFiles(
             canonicalPath: controller.configurationPath,
           ) {
    _observedRevision = controller.revision;
    controller.addListener(_controllerChanged);
  }

  final AutomationController controller;
  final AutomationConfigurationFiles files;
  String _source = '', _baseSource = '', _event = 'timer';
  String? _baseRevision, _observedRevision, _busyOperation, _exportedFilename;
  Object? _error;
  Map<String, Object?>? _preview;
  AutomationDraftStatus? _status;
  bool _loaded = false, _expanded = false, _externalChange = false;
  bool _accepting = true, _disposed = false, _listening = true;
  int _textVersion = 0, _generation = 0;
  Future<void>? _pending;

  String get source => _source;
  String get event => _event;
  String? get baseRevision => _baseRevision;
  String? get busyOperation => _busyOperation;
  String? get exportedFilename => _exportedFilename;
  String get configurationPath => controller.configurationPath;
  String get schemaVersion =>
      controller.config?.toJson()['schemaVersion']?.toString() ?? '—';
  Object? get error => _error ?? controller.error;
  Map<String, Object?>? get preview => _preview;
  AutomationDraftStatus? get status => _status;
  bool get loaded => _loaded;
  bool get expanded => _expanded;
  bool get dirty => _source != _baseSource;
  bool get externalChange => _externalChange;
  bool get busy => _busyOperation != null;
  bool get accepting => _accepting && !_disposed && controller.accepting;
  bool get canPerform => accepting && !busy;
  bool get textEditable => accepting && (!busy || _busyOperation == 'preview');

  void edit(String source) {
    if (_disposed || !textEditable || source == _source) return;
    _source = source;
    _textVersion++;
    _preview = null;
    _status = null;
    _error = null;
    _notify();
  }

  void setEvent(String value) {
    if (!canPerform || value == _event) return;
    _event = value;
    _preview = null;
    _notify();
  }

  void setExpanded(bool value) {
    if (_disposed) return;
    _expanded = value;
    _notify();
    if (value && !_loaded && canPerform) unawaited(load());
  }

  void _controllerChanged() {
    if (_disposed || !_accepting) return;
    final changed = _observedRevision != controller.revision;
    _observedRevision = controller.revision;
    if (changed && _loaded && dirty && _busyOperation != 'save')
      _externalChange = true;
    if (changed && !_expanded && !dirty && !busy) _loaded = false;
    if (changed && _expanded && !dirty && !busy) {
      unawaited(load());
    } else {
      _notify();
    }
  }

  /// At most one editor I/O is admitted; the existing runtime still owns all
  /// configuration serialization. A generation protects every late UI result.
  Future<void> _perform(
    String name,
    Future<void> Function(bool Function()) action,
  ) {
    if (!canPerform) return Future.value();
    final generation = _generation;
    final done = Completer<void>();
    _pending = done.future;
    _busyOperation = name;
    _error = null;
    _status = null;
    bool current() => accepting && generation == _generation;
    _notify();
    unawaited(() async {
      try {
        if (current()) await action(current);
      } catch (failure) {
        if (current()) _error = failure;
      } finally {
        _busyOperation = null;
        _pending = null;
        done.complete();
        _notify();
      }
    }());
    return done.future;
  }

  Future<void> _read(bool Function() current) async {
    if (!current()) return;
    final value = await controller.readEditingSource();
    if (!current()) return;
    _source = _baseSource = value.text;
    _baseRevision = value.revision;
    _observedRevision = controller.revision;
    _loaded = true;
    _externalChange = false;
    _preview = null;
    _textVersion++;
  }

  Future<void> load() => _perform('reload', (current) async {
    await controller.reload(schedule: false);
    // A malformed live document must remain readable for explicit repair.
    if (current()) await _read(current);
  });

  Future<void> save() => _perform('save', (current) async {
    final revision = _baseRevision;
    if (revision == null || !dirty) return;
    final saved = await controller.applyJson(
      _source,
      expectedRevision: revision,
    );
    if (!current()) return;
    if (!saved) {
      _error = controller.error ?? 'automation_operation_failed';
      final message = _error.toString();
      if (message.contains('changed since') ||
          message.contains('automation_revision_conflict'))
        _externalChange = true;
      return;
    }
    await _read(current);
    if (current()) _status = AutomationDraftStatus.saved;
  });

  Future<void> previewDraft() => _perform('preview', (current) async {
    final version = _textVersion;
    final result = await controller.previewJson(_source, event: _event);
    if (current() && version == _textVersion) _preview = result;
  });

  Future<void> importFile({required String title}) =>
      _perform('import', (current) async {
        final value = await files.importJson(title: title);
        if (!current() || value == null) return;
        _source = value.text;
        _textVersion++;
        _preview = null;
        _status = AutomationDraftStatus.imported;
      });

  Future<void> exportFile({required String title}) =>
      _perform('export', (current) async {
        final path = await files.exportJson(_source, title: title);
        if (!current() || path == null) return;
        _exportedFilename = File(path).uri.pathSegments.last;
        _status = AutomationDraftStatus.exported;
      });

  Future<void> copy() => _perform('copy', (current) async {
    await Clipboard.setData(ClipboardData(text: _source));
    if (current()) _status = AutomationDraftStatus.copied;
  });

  Future<void> restore() => _perform('restore', (current) async {
    final restored = await controller.restoreLastValid();
    if (!current()) return;
    if (!restored) {
      _error = controller.error ?? 'automation_operation_failed';
      return;
    }
    await _read(current);
    if (current()) _status = AutomationDraftStatus.restored;
  });

  Future<void> suspend() async {
    _accepting = false;
    _generation++;
    if (_listening) {
      controller.removeListener(_controllerChanged);
      _listening = false;
    }
    _notify();
    await _pending;
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
    if (!_listening) {
      controller.addListener(_controllerChanged);
      _listening = true;
    }
    _controllerChanged();
    if (_expanded && !_loaded && canPerform) unawaited(load());
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _accepting = false;
    _disposed = true;
    _generation++;
    if (_listening) controller.removeListener(_controllerChanged);
    _listening = false;
    super.dispose();
  }
}
