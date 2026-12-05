use super::{
    RuleEvent, WallpaperResult, app_update, backups, content_policy, default_history_limit,
    enhancement, library_metadata, plugin_ui, sources, story_translation, wallpaper_transactions,
    widgets,
};
use serde::Deserialize;
use std::path::PathBuf;
use uuid::Uuid;
use wallpaper_core::{
    RotationRule,
    automation::{AutomationConfig, LegacyRotationPreferences},
};

#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum NativeDesktopCommand {
    Capabilities,
    ListDisplays,
    CurrentDesktopWallpapers,
    CaptureDesktopState,
    RestoreDesktopState {
        snapshot: serde_json::Value,
    },
    SetDesktop {
        image: PathBuf,
        placement: wallpaper_core::Placement,
        #[serde(default)]
        display: Option<String>,
    },
}

#[derive(Debug, Deserialize)]
#[serde(tag = "operation", rename_all = "snake_case")]
pub(super) enum BridgeRequest {
    LocalTlsIdentity {
        root: PathBuf,
    },
    LibraryMetadata {
        root: PathBuf,
        #[serde(flatten)]
        command: library_metadata::Command,
    },
    ResolveStoragePaths {
        #[serde(flatten)]
        request: wallpaper_core::storage_layout::ResolveStorageRequest,
    },
    PrepareStorageProfile {
        root: PathBuf,
        layout: wallpaper_core::storage_layout::StorageLayout,
    },
    PluginUi {
        root: PathBuf,
        #[serde(flatten)]
        command: plugin_ui::Command,
    },
    Widgets {
        root: PathBuf,
        #[serde(flatten)]
        command: Box<widgets::Command>,
    },
    WallpaperTransactions {
        root: PathBuf,
        #[serde(flatten)]
        command: wallpaper_transactions::Command,
    },
    StoryTranslation {
        root: PathBuf,
        #[serde(flatten)]
        command: story_translation::Command,
    },
    ImageEnhancement {
        root: PathBuf,
        plugin_id: String,
        #[serde(flatten)]
        command: enhancement::Command,
    },
    ContentPolicy {
        root: PathBuf,
        #[serde(flatten)]
        command: content_policy::Command,
    },
    AcquireRootLease {
        root: PathBuf,
        #[serde(default)]
        mode: wallpaper_core::root_lease::LeaseMode,
        timeout_ms: Option<u64>,
        #[serde(default)]
        expected_epoch: Option<String>,
    },
    ReleaseRootLease {
        root: PathBuf,
        lease_token: String,
    },
    GetAutomation {
        root: PathBuf,
        #[serde(default)]
        legacy: LegacyRotationPreferences,
    },
    SaveAutomation {
        root: PathBuf,
        config: AutomationConfig,
        expected_revision: Option<String>,
    },
    RestoreAutomation {
        root: PathBuf,
        expected_revision: Option<String>,
    },
    ValidateAutomation {
        config: AutomationConfig,
    },
    PreviewAutomation {
        root: PathBuf,
        config: AutomationConfig,
        event: RuleEvent,
        now: String,
        #[serde(default)]
        display_ids: Vec<String>,
        #[serde(default)]
        force_rule_id: Option<Uuid>,
    },
    RenderImage {
        root: PathBuf,
        plugin_id: String,
        option: String,
        input: PathBuf,
        width: u32,
        height: u32,
        #[serde(default)]
        preview_max_edge: Option<u32>,
    },
    Backup {
        root: PathBuf,
        #[serde(flatten)]
        command: backups::Command,
    },
    Sources {
        root: PathBuf,
        #[serde(flatten)]
        command: sources::Command,
    },
    Ping {
        root: PathBuf,
    },
    Snapshot {
        root: PathBuf,
        #[serde(default = "default_history_limit")]
        history_limit: usize,
    },
    ListSourcePlugins {
        root: PathBuf,
    },
    ListRules {
        root: PathBuf,
    },
    PlanRules {
        root: PathBuf,
        event: RuleEvent,
        now: String,
        #[serde(default)]
        display_ids: Vec<String>,
        #[serde(default)]
        force_rule_id: Option<Uuid>,
    },
    RecordRuleResult {
        root: PathBuf,
        #[serde(flatten)]
        result: WallpaperResult,
    },
    RecordWallpaperResult {
        root: PathBuf,
        #[serde(flatten)]
        result: WallpaperResult,
    },
    ScanPath {
        root: PathBuf,
        path: PathBuf,
        #[serde(default)]
        known_content_hashes: std::collections::HashMap<PathBuf, String>,
    },
    HashFiles {
        root: PathBuf,
        paths: Vec<PathBuf>,
    },
    SetFavorite {
        root: PathBuf,
        asset_id: Uuid,
        favorite: bool,
    },
    ImportFavorites {
        root: PathBuf,
        asset_ids: Vec<Uuid>,
    },
    SetFavoriteByPath {
        root: PathBuf,
        path: PathBuf,
        favorite: bool,
    },
    SetAssetHidden {
        root: PathBuf,
        asset_id: Uuid,
        hidden: bool,
    },
    ClearHiddenAssets {
        root: PathBuf,
    },
    ImportHiddenAssets {
        root: PathBuf,
        asset_ids: Vec<Uuid>,
    },
    BackfillPalettes {
        root: PathBuf,
        #[serde(default = "default_backfill_palette_limit")]
        limit: usize,
    },
    BackfillThumbnails {
        root: PathBuf,
        #[serde(default = "default_backfill_palette_limit")]
        limit: usize,
    },
    UpsertRule {
        root: PathBuf,
        rule: RotationRule,
    },
    RemoveRule {
        root: PathBuf,
        rule_id: Uuid,
    },
    ClearHistory {
        root: PathBuf,
    },
    Checkpoint {
        root: PathBuf,
    },
    GetSetting {
        root: PathBuf,
        key: String,
    },
    SetSetting {
        root: PathBuf,
        key: String,
        value: String,
    },
    AppUpdate {
        root: PathBuf,
        #[serde(flatten)]
        command: app_update::Command,
    },
    NativeDesktop {
        #[serde(flatten)]
        command: NativeDesktopCommand,
    },
    TrimMemory,
}

fn default_backfill_palette_limit() -> usize {
    32
}
