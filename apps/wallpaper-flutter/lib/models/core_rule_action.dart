import '../platform/wallpaper_platform.dart';

class CoreRuleAction {
  const CoreRuleAction({
    required this.ruleId,
    required this.assetId,
    required this.title,
    required this.imagePath,
    required this.sourcePageUrl,
    required this.displayIds,
    required this.placement,
    this.sequenceSlot,
    this.adaptation = const {},
  });

  factory CoreRuleAction.fromJson(Map<String, Object?> json) {
    final placementName = json['placement']?.toString() ?? 'fill';
    final placement = WallpaperPlacement.values
        .where((value) => value.name == placementName)
        .firstOrNull;
    if (json['ruleId'] is! String ||
        json['assetId'] is! String ||
        json['imagePath'] is! String) {
      throw const FormatException('Core returned an invalid rule action');
    }
    return CoreRuleAction(
      ruleId: json['ruleId']! as String,
      assetId: json['assetId']! as String,
      title: json['title']?.toString() ?? '',
      imagePath: json['imagePath']! as String,
      sourcePageUrl: json['sourcePageUrl'] as String?,
      displayIds: json['displayIds'] is List
          ? (json['displayIds'] as List).whereType<String>().toList(
              growable: false,
            )
          : const [],
      placement: placement ?? WallpaperPlacement.fill,
      sequenceSlot: (json['sequenceSlot'] as num?)?.toInt(),
      adaptation: json['adaptation'] is Map
          ? Map<String, Object?>.from(json['adaptation'] as Map)
          : const {},
    );
  }

  final String ruleId;
  final String assetId;
  final String title;
  final String imagePath;
  final String? sourcePageUrl;
  final List<String> displayIds;
  final WallpaperPlacement placement;
  final int? sequenceSlot;
  final Map<String, Object?> adaptation;
  bool get usesDisplayDefault => adaptation['type'] == 'display_default';
  String? get processorChoiceKey => adaptation['type'] == 'processor'
      ? '${adaptation['plugin_id']}::${adaptation['option_id']}'
      : null;
}
