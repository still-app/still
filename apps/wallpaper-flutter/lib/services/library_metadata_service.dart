import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/library_metadata.dart';
import '../models/wallpaper_asset.dart';
import 'core_bridge.dart';
import 'library_metadata_repository.dart';

export '../models/library_metadata.dart';
export 'library_metadata_repository.dart';

/// Owns the editor lifecycle and a synchronous overlay projection. Native
/// requests finish before data maintenance resumes, with errors kept for forms.
class LibraryMetadataService extends ChangeNotifier {
  LibraryMetadataService(
    CoreBridge bridge, {
    LibraryMetadataRepository? repository,
  }) : repository = repository ?? CoreLibraryMetadataRepository(bridge);

  final LibraryMetadataRepository repository;
  final Map<String, LibraryMetadataDocument> _documents = {};
  final Map<String, LibraryMetadataValues> _originals = {};
  final Map<String, int> _originalVersions = {};
  final Map<String, String> _errors = {};
  final Set<String> _conflicts = {}, _busy = {};
  final Set<Future<void>> _pending = {};
  bool _accepting = true, _disposed = false;
  int _generation = 0;
  String? loadError;

  bool get available =>
      repository.available && _accepting && !_disposed && loadError == null;
  bool busy(String id) => _busy.contains(id);
  String? errorFor(String id) => _errors[id];
  bool hasConflict(String id) => _conflicts.contains(id);
  LibraryMetadataDocument? document(String id) => _documents[id];
  Iterable<LibraryMetadataDocument> get documents => _documents.values;

  /// Fresh disk/source records are the only non-native inputs allowed to
  /// replace the original text. Reprojecting edited assets never does so.
  WallpaperAsset projectOriginal(WallpaperAsset asset) {
    _originals[asset.id] = LibraryMetadataValues.fromAsset(asset);
    _originalVersions.update(asset.id, (value) => value + 1, ifAbsent: () => 1);
    return project(asset);
  }

  List<WallpaperAsset> projectOriginals(Iterable<WallpaperAsset> assets) =>
      List.unmodifiable(assets.map(projectOriginal));

  WallpaperAsset project(WallpaperAsset asset) {
    final document = _documents[asset.id];
    final original = _originals[asset.id] ?? document?.original;
    if (original == null) return asset;
    return LibraryMetadataValues({
      for (final field in LibraryMetadataField.values)
        field: document?.overrides[field] ?? original[field],
    }).applyTo(asset);
  }

  List<WallpaperAsset> projectAssets(Iterable<WallpaperAsset> assets) =>
      List.unmodifiable(assets.map(project));

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _requireAccepting() {
    if (!_accepting || _disposed)
      throw StateError('Image metadata is suspended for data maintenance');
  }

  Future<T> _track<T>(Future<T> Function() action) {
    _requireAccepting();
    final result = Future<T>.sync(action);
    // Callers still receive the original failure; the drain future merely
    // waits for settlement and must not emit a second unhandled exception.
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _pending.add(settled);
    unawaited(settled.then((_) => _pending.remove(settled)));
    return result;
  }

  Future<void> load() => _track(() async {
    if (!repository.available) {
      _documents.clear();
      _notify();
      return;
    }
    final generation = ++_generation;
    try {
      final documents = await repository.load();
      if (_disposed || generation != _generation) return;
      _documents
        ..clear()
        ..addEntries(documents.map((value) => MapEntry(value.assetId, value)));
      for (final document in documents) {
        _originals.putIfAbsent(document.assetId, () => document.original);
      }
      loadError = null;
      _notify();
    } on Object catch (error) {
      if (!_disposed && generation == _generation) {
        loadError = error.toString();
        _notify();
      }
      rethrow;
    }
  });

  Future<LibraryMetadataDocument> _edit(
    WallpaperAsset asset,
    Future<LibraryMetadataDocument> Function() action,
  ) => _track(() async {
    final id = asset.id;
    if (_busy.contains(id))
      throw StateError('This image already has a metadata request in progress');
    ++_generation;
    _busy.add(id);
    final originalVersion = _originalVersions[id];
    _errors.remove(id);
    _conflicts.remove(id);
    _notify();
    try {
      final document = await action();
      if (document.assetId != id)
        throw const FormatException('Metadata belongs to another image');
      if (!_disposed) {
        ++_generation;
        _documents[id] = document;
        if (_originalVersions[id] == originalVersion) {
          _originals[id] = document.original;
        }
        _notify();
      }
      return document;
    } on Object catch (error) {
      if (!_disposed) {
        _errors[id] = error.toString();
        if (error is LibraryMetadataConflictException) _conflicts.add(id);
        _notify();
      }
      rethrow;
    } finally {
      _busy.remove(id);
      _notify();
    }
  });

  Future<LibraryMetadataDocument> read(WallpaperAsset asset) =>
      _edit(asset, () => repository.read(asset));

  Future<WallpaperAsset> save(
    WallpaperAsset asset, {
    required Map<LibraryMetadataField, String?> patch,
    required String expectedRevision,
  }) async {
    await _edit(
      asset,
      () => repository.save(
        asset,
        expectedRevision: expectedRevision,
        patch: patch,
      ),
    );
    return project(asset);
  }

  Future<WallpaperAsset> clear(
    WallpaperAsset asset, {
    required String expectedRevision,
  }) async {
    await _edit(
      asset,
      () => repository.clear(asset, expectedRevision: expectedRevision),
    );
    return project(asset);
  }

  Future<void> suspend() async {
    _accepting = false;
    await Future.wait(_pending.toList());
  }

  Future<void> resume() async {
    if (_disposed) return;
    _accepting = true;
    _originals.clear();
    _originalVersions.clear();
    await load();
  }

  @override
  void dispose() {
    _accepting = false;
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
