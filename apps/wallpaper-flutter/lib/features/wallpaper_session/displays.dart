import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/app_state_models.dart';
import '../../platform/wallpaper_platform.dart';

/// The display portion of saved state. Stable bindings also retain disconnected
/// screens; index maps exist solely for older profiles and presentation APIs.
@immutable
class WallpaperDisplayData {
  WallpaperDisplayData({
    this.targetIndex = 1,
    this.targetId,
    Map<int, String> indexBindings = const {},
    Map<String, String> stableBindings = const {},
    Map<int, WallpaperFit> indexFits = const {},
    Map<String, WallpaperFit> stableFits = const {},
    Map<String, String> aliases = const {},
    this.legacyMigrated,
  }) : indexBindings = Map.unmodifiable(indexBindings),
       stableBindings = Map.unmodifiable(stableBindings),
       indexFits = Map.unmodifiable(indexFits),
       stableFits = Map.unmodifiable(stableFits),
       aliases = Map.unmodifiable(aliases);

  final int targetIndex;
  final String? targetId;
  final Map<int, String> indexBindings;
  final Map<String, String> stableBindings;
  final Map<int, WallpaperFit> indexFits;
  final Map<String, WallpaperFit> stableFits;
  final Map<String, String> aliases;
  final bool? legacyMigrated;
}

@immutable
class WallpaperDisplaysView {
  WallpaperDisplaysView({
    required Iterable<DisplayDescriptor> displays,
    required this.capabilities,
    required this.targetIndex,
    required this.targetId,
    required this.rememberedTargetId,
    required this.previewDisplay,
    required Iterable<WallpaperFit> availableFits,
    this.error,
  }) : displays = List.unmodifiable(displays),
       availableFits = List.unmodifiable(availableFits);

  final List<DisplayDescriptor> displays;
  final WallpaperPlatformCapabilities? capabilities;
  final int targetIndex;
  final String? targetId;
  final String? rememberedTargetId;
  final DisplayDescriptor? previewDisplay;
  final List<WallpaperFit> availableFits;
  final String? error;
  int get displayCount => displays.length;
  DisplayDescriptor? get primaryDisplay =>
      displays.where((d) => d.isPrimary).firstOrNull ?? displays.firstOrNull;
  bool get canTargetIndividual =>
      displayCount > 1 && (capabilities?.perDisplay ?? false);
}

/// Preview and presentation receive physical dimensions without mutable
/// selection, persistence, driver or library access.
abstract interface class WallpaperDisplaySource implements Listenable {
  WallpaperDisplaysView get view;
  DisplayDescriptor? displayForTarget(String? targetId);
}

/// Identity and preference owner. Probing is called inside the session's one
/// execution queue; this class does not create a second scheduler.
final class WallpaperDisplays extends ChangeNotifier
    implements WallpaperDisplaySource {
  WallpaperDisplays({
    required this.platform,
    required this.checkpointSettings,
    required this.migrateIdentities,
    required this.invalidateUndo,
    this.onDataChanged,
    this.onStateChanged,
  });

  final WallpaperPlatform platform;
  final Future<void> Function(WallpaperDisplayData) checkpointSettings;
  final Future<void> Function(Map<String, String>) migrateIdentities;
  final VoidCallback invalidateUndo;
  final void Function(WallpaperDisplayData)? onDataChanged;
  final void Function(WallpaperDisplayData)? onStateChanged;
  List<DisplayDescriptor> _displays = const [];
  WallpaperPlatformCapabilities? _capabilities;
  // These retain the last ordinal snapshot while enumeration is unavailable.
  // Only !_migrated permits interpreting them as stable identities.
  Map<int, String> _ordinalBindings = {};
  Map<String, String> _bindings = {};
  Map<int, WallpaperFit> _ordinalFits = {};
  Map<String, WallpaperFit> _fits = {};
  Map<String, String> _aliases = {};
  int _targetIndex = 1;
  String? _rememberedTargetId;
  bool _all = false, _migrated = false, _accepting = true, _disposed = false;
  Future<void>? _probe;
  String? _error;

  Map<int, String> get legacyBindings => Map.unmodifiable(_ordinalBindings);
  Future<void> get pending async {
    try {
      await _probe;
    } catch (_) {
      /* Probe errors remain in the view. */
    }
  }

  WallpaperDisplayData get data => WallpaperDisplayData(
    targetIndex: _targetIndex,
    targetId: _rememberedTargetId,
    indexBindings: {
      if (_displays.isEmpty) ..._ordinalBindings,
      for (var i = 0; i < _displays.length; i++)
        if (_bindings[_displays[i].id] case final id?) i + 1: id,
    },
    stableBindings: _bindings,
    indexFits: {
      if (_displays.isEmpty) ..._ordinalFits,
      for (var i = 0; i < _displays.length; i++) i + 1: fitForIndex(i + 1),
    },
    stableFits: _fits,
    aliases: _aliases,
    legacyMigrated: _migrated,
  );

  @override
  WallpaperDisplaysView get view {
    final activeId = _targetIndex == 0 ? null : idForIndex(_targetIndex);
    return WallpaperDisplaysView(
      displays: _displays,
      capabilities: _capabilities,
      targetIndex: _targetIndex,
      targetId: activeId,
      rememberedTargetId: _rememberedTargetId,
      previewDisplay: displayForTarget(activeId) ?? displayForTarget(null),
      availableFits: _availableFits,
      error: _error,
    );
  }

  List<WallpaperFit> get _availableFits {
    final placements = _capabilities?.placements ?? const {};
    return [
      if (placements.contains(WallpaperPlacement.fill)) WallpaperFit.cover,
      if (placements.contains(WallpaperPlacement.fit)) WallpaperFit.contain,
      if (placements.contains(WallpaperPlacement.center)) WallpaperFit.center,
    ];
  }

  void restore(WallpaperDisplayData saved) {
    _ordinalBindings = Map.of(saved.indexBindings);
    _bindings = Map.of(saved.stableBindings);
    _ordinalFits = Map.of(saved.indexFits);
    _fits = Map.of(saved.stableFits);
    _aliases = Map.of(saved.aliases);
    _targetIndex = saved.targetIndex;
    _rememberedTargetId = saved.targetId;
    _all = saved.targetIndex == 0 && saved.targetId == null;
    _migrated =
        saved.legacyMigrated ??
        (_bindings.isNotEmpty || _fits.isNotEmpty || saved.targetId != null);
    _resolveTarget();
    _notify();
  }

  String? idForIndex(int index) =>
      index > 0 && index <= _displays.length ? _displays[index - 1].id : null;
  int indexForId(String id) => _displays.indexWhere((d) => d.id == id) + 1;

  @override
  DisplayDescriptor? displayForTarget(String? targetId) => targetId == null
      ? _displays.where((d) => d.isPrimary).firstOrNull ?? _displays.firstOrNull
      : _displays.where((d) => d.id == targetId).firstOrNull;

  void selectTargetIndex(int index) {
    if (!_accepting || _disposed || index < 0 || index > _displays.length)
      return;
    if (index != 0 && !view.canTargetIndividual) return;
    if (_targetIndex == index &&
        (index == 0 || _rememberedTargetId == idForIndex(index)))
      return;
    _all = index == 0;
    _targetIndex = index;
    _rememberedTargetId = idForIndex(index);
    invalidateUndo();
    _changed();
  }

  void selectTargetId(String? id) {
    if (id == null) return selectTargetIndex(0);
    final index = indexForId(id);
    if (index > 0) selectTargetIndex(index);
  }

  WallpaperFit fitForIndex(int index) {
    final desired =
        _fits[idForIndex(index)] ??
        (!_migrated || _displays.isEmpty ? _ordinalFits[index] : null) ??
        WallpaperFit.cover;
    final available = _availableFits;
    return available.isEmpty || available.contains(desired)
        ? desired
        : available.first;
  }

  void setFit(int index, WallpaperFit fit) {
    final id = idForIndex(index);
    if (!_accepting || _disposed || id == null || !_availableFits.contains(fit))
      return;
    _fits[id] = fit;
    _changed();
  }

  WallpaperPlacement placementForTarget(int index) {
    final desired = switch (fitForIndex(index == 0 ? 1 : index)) {
      WallpaperFit.cover => WallpaperPlacement.fill,
      WallpaperFit.contain => WallpaperPlacement.fit,
      WallpaperFit.center => WallpaperPlacement.center,
    };
    final available = _capabilities?.placements ?? const {};
    return available.contains(desired)
        ? desired
        : [
                WallpaperPlacement.fill,
                WallpaperPlacement.fit,
                WallpaperPlacement.center,
                WallpaperPlacement.stretch,
                WallpaperPlacement.tile,
              ].where(available.contains).firstOrNull ??
              desired;
  }

  void rememberWallpaper(
    String? targetId,
    String assetId, {
    bool notifyPersistence = true,
  }) {
    final ids = targetId == null ? _displays.map((d) => d.id) : [targetId];
    for (final id in ids) _bindings[id] = assetId;
    _stateChanged(notifyPersistence: notifyPersistence);
  }

  void restoreBindings(
    Map<String, String> bindings, {
    String? targetId,
    bool notifyPersistence = true,
  }) {
    final ids = targetId == null
        ? {..._displays.map((d) => d.id), ...bindings.keys}
        : {targetId};
    for (final id in ids) {
      final value = bindings[id];
      if (value == null) {
        _bindings.remove(id);
      } else {
        _bindings[id] = value;
      }
    }
    _stateChanged(notifyPersistence: notifyPersistence);
  }

  void replaceWallpaperBindings(Map<String, String> bindings) {
    _bindings = Map.of(bindings);
    _stateChanged();
  }

  void applyRemoteStableFits(Map<String, WallpaperFit> fits) {
    _fits = {
      for (final entry in fits.entries)
        if (entry.key.isNotEmpty) entry.key: entry.value,
    };
    _changed();
  }

  void removeAssets(Set<String> ids) {
    _bindings.removeWhere((_, asset) => ids.contains(asset));
    _ordinalBindings.removeWhere((_, asset) => ids.contains(asset));
    _changed();
  }

  void migrateAssets(Map<String, String> identities) {
    _bindings.updateAll((_, asset) => identities[asset] ?? asset);
    _ordinalBindings.updateAll((_, asset) => identities[asset] ?? asset);
    _changed();
  }

  Future<void> probe() {
    if (!_accepting || _disposed) return Future.value();
    if (_probe case final existing?) return existing;
    final operation = _readPlatform();
    _probe = operation;
    return operation.whenComplete(() {
      if (identical(_probe, operation)) _probe = null;
    });
  }

  Future<void> _readPlatform() async {
    try {
      final capabilities = await platform.capabilities();
      final displays = await platform.listDisplays();
      if (_disposed || !_accepting) return;
      if (displays.any((d) => d.id.isEmpty) ||
          displays.map((d) => d.id).toSet().length != displays.length) {
        throw StateError('Invalid or duplicate display identity');
      }
      if (_aliases.isEmpty) {
        final aliases = <String, String>{};
        for (final display in displays) {
          for (final old in display.legacyIds.where((id) => id != display.id)) {
            if (aliases[old] case final known? when known != display.id) {
              throw StateError('Ambiguous legacy display identity: $old');
            }
            aliases[old] = display.id;
          }
        }
        if (aliases.isNotEmpty) {
          final previous = _aliases;
          _aliases = aliases;
          try {
            await checkpointSettings(data);
          } catch (_) {
            _aliases = previous;
            rethrow;
          }
        }
      }
      if (_disposed || !_accepting) return;
      if (_aliases.isNotEmpty)
        await migrateIdentities(Map.unmodifiable(_aliases));
      if (_disposed || !_accepting) return;
      void migrate<T>(Map<String, T> values) {
        for (final entry in _aliases.entries) {
          final old = values.remove(entry.key);
          if (old != null) values.putIfAbsent(entry.value, () => old);
        }
      }

      migrate(_bindings);
      migrate(_fits);
      _rememberedTargetId =
          _aliases[_rememberedTargetId] ?? _rememberedTargetId;
      if (!listEquals(
        _displays.map((d) => d.id).toList(),
        displays.map((d) => d.id).toList(),
      ))
        invalidateUndo();
      _capabilities = capabilities;
      _displays = List.unmodifiable(displays);
      if (!_migrated && displays.isNotEmpty) {
        for (var i = 0; i < displays.length; i++) {
          if (_ordinalBindings[i + 1] case final asset?)
            _bindings.putIfAbsent(displays[i].id, () => asset);
          if (_ordinalFits[i + 1] case final fit?)
            _fits.putIfAbsent(displays[i].id, () => fit);
        }
        if (!_all && _rememberedTargetId == null)
          _rememberedTargetId = idForIndex(_targetIndex);
        _migrated = true;
      }
      _resolveTarget();
      _error = null;
      _changed();
    } catch (error) {
      if (!_disposed) {
        _error = error.toString();
        _notify();
      }
      rethrow;
    }
  }

  void _resolveTarget() {
    if (_displays.isEmpty) return;
    if (_all || !(_capabilities?.perDisplay ?? false)) {
      _targetIndex = 0;
      return;
    }
    final remembered = _rememberedTargetId == null
        ? 0
        : indexForId(_rememberedTargetId!);
    _targetIndex = remembered > 0
        ? remembered
        : indexForId(displayForTarget(null)!.id);
  }

  void _syncOrdinalMaps() {
    if (_displays.isNotEmpty) {
      _ordinalBindings = {
        for (var i = 0; i < _displays.length; i++)
          if (_bindings[_displays[i].id] case final id?) i + 1: id,
      };
      _ordinalFits = {
        for (var i = 0; i < _displays.length; i++) i + 1: fitForIndex(i + 1),
      };
    }
  }

  void _stateChanged({bool notifyPersistence = true}) {
    _syncOrdinalMaps();
    if (notifyPersistence) (onStateChanged ?? onDataChanged)?.call(data);
    _notify();
  }

  void _changed() {
    _syncOrdinalMaps();
    onDataChanged?.call(data);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> suspend() async {
    _accepting = false;
    await pending;
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    super.dispose();
  }
}
