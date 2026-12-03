import 'package:flutter/foundation.dart';

enum WallpaperFit { cover, contain, center }

enum HistoryAction { desktop, lockScreen, rotation }

@immutable
class WallpaperHistoryEntry {
  const WallpaperHistoryEntry({
    required this.id,
    required this.wallpaperId,
    required this.action,
    required this.displayTarget,
    required this.occurredAt,
    this.success = true,
    this.error,
    this.title,
    this.assetPath,
    this.sourceUri,
    this.operationId,
    this.displayId,
    this.displayName,
  });

  final String id;
  final String wallpaperId;
  final HistoryAction action;
  final int? displayTarget;
  final DateTime occurredAt;
  final bool success;
  final String? error;
  final String? title;
  final String? assetPath;
  final String? sourceUri;

  /// Present for a projection of a durable native operation, never a new log.
  final String? operationId;
  final String? displayId;
  final String? displayName;

  /// Enrich a display snapshot without creating or changing an accounting event.
  WallpaperHistoryEntry withMetadata({
    String? title,
    String? assetPath,
    String? sourceUri,
  }) => WallpaperHistoryEntry(
    id: id,
    wallpaperId: wallpaperId,
    action: action,
    displayTarget: displayTarget,
    occurredAt: occurredAt,
    success: success,
    error: error,
    operationId: operationId,
    displayId: displayId,
    displayName: displayName,
    title: this.title ?? title,
    assetPath: this.assetPath ?? assetPath,
    sourceUri: this.sourceUri ?? sourceUri,
  );

  WallpaperHistoryEntry withDisplay({
    required int? displayTarget,
    required String? displayName,
  }) => WallpaperHistoryEntry(
    id: id,
    wallpaperId: wallpaperId,
    action: action,
    displayTarget: displayTarget,
    occurredAt: occurredAt,
    success: success,
    error: error,
    title: title,
    assetPath: assetPath,
    sourceUri: sourceUri,
    operationId: operationId,
    displayId: displayId,
    displayName: displayName,
  );
}

enum SyncCategory { favorites, history, rotation, sources, preferences }
