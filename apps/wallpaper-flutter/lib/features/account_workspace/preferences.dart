import '../../models/app_state_models.dart';
import '../../services/sync_service.dart';

final class AccountSyncPreferences {
  AccountSyncPreferences({
    this.enabled = false,
    Map<SyncCategory, bool> categories = const {},
  }) : categories = Map.unmodifiable({
         for (final value in SyncCategory.values)
           value: categories[value] ?? true,
       });
  factory AccountSyncPreferences.fromPersisted({
    required bool enabled,
    required Map<String, bool> categories,
  }) => AccountSyncPreferences(
    enabled: enabled,
    categories: {
      for (final value in SyncCategory.values)
        value: categories[value.name] ?? true,
    },
  );

  /// User intent survives an unavailable session; explicit sign-out clears it.
  final bool enabled;
  final Map<SyncCategory, bool> categories;
  AccountSyncPreferences copyWith({
    bool? enabled,
    Map<SyncCategory, bool>? categories,
  }) => AccountSyncPreferences(
    enabled: enabled ?? this.enabled,
    categories: categories ?? this.categories,
  );
}

/// Public service addresses only. Tokens belong exclusively to SyncService.
final class AccountConfigurationDraft {
  String cloudBaseUrl = '', issuer = '', clientId = '';
  SyncAuthMode authMode = SyncAuthMode.oidc;
  bool allowInsecurePrivateNetwork = false;
  SyncServerInfo? detectedServerInfo;
  bool seededFromSaved = false;

  void seedFrom(SyncServiceConfiguration config) {
    if (seededFromSaved || cloudBaseUrl.isNotEmpty) return;
    seededFromSaved = true;
    cloudBaseUrl = config.cloudBaseUrl;
    authMode = config.authMode;
    issuer = config.issuer;
    clientId = config.clientId;
    allowInsecurePrivateNetwork = config.allowInsecurePrivateNetwork;
  }
}
