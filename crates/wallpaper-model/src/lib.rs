//! Pure serializable domain models shared across Still crates without filesystem or UI dependencies.

use std::collections::BTreeMap;
use std::path::PathBuf;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AssetKind {
    Local,
    Remote,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ContentRating {
    #[default]
    Safe,
    Sketchy,
    Adult,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Attribution {
    pub author: Option<String>,
    pub author_url: Option<String>,
    pub license: Option<String>,
    pub license_url: Option<String>,
    pub text: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Asset {
    pub id: Uuid,
    pub kind: AssetKind,
    pub content_hash: Option<String>,
    pub local_path: Option<PathBuf>,
    pub source_plugin_id: Option<String>,
    pub source_item_id: Option<String>,
    pub source_page_url: Option<String>,
    pub title: Option<String>,
    pub description: Option<String>,
    pub width: u32,
    pub height: u32,
    pub mime_type: Option<String>,
    pub tags: Vec<String>,
    pub content_rating: ContentRating,
    pub attribution: Option<Attribution>,
    pub metadata: BTreeMap<String, serde_json::Value>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
    #[serde(default)]
    pub hidden_at: Option<DateTime<Utc>>,
}

impl Asset {
    pub fn aspect_ratio(&self) -> f64 {
        if self.height == 0 {
            return 0.0;
        }
        f64::from(self.width) / f64::from(self.height)
    }

    pub fn is_available(&self) -> bool {
        self.deleted_at.is_none()
            && self.hidden_at.is_none()
            && match &self.local_path {
                Some(path) => path.is_file(),
                None => self.kind == AssetKind::Remote,
            }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Placement {
    #[default]
    Fill,
    Fit,
    Stretch,
    Center,
    Tile,
}

impl std::str::FromStr for Placement {
    type Err = String;

    fn from_str(value: &str) -> Result<Self, Self::Err> {
        match value.to_ascii_lowercase().as_str() {
            "fill" => Ok(Self::Fill),
            "fit" => Ok(Self::Fit),
            "stretch" => Ok(Self::Stretch),
            "center" => Ok(Self::Center),
            "tile" => Ok(Self::Tile),
            _ => Err(format!("unsupported placement: {value}")),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DisplayProfile {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub is_primary: bool,
    pub connected: bool,
    pub placement: Placement,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LibraryFolder {
    pub id: Uuid,
    pub path: PathBuf,
    pub recursive: bool,
    pub enabled: bool,
    pub added_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub last_scanned_at: Option<DateTime<Utc>>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", content = "value", rename_all = "snake_case")]
pub enum RuleTrigger {
    IntervalSeconds(u64),
    DailyTime(String),
    OnStartup,
    OnWake,
    OnDisplayConnected,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", content = "value", rename_all = "snake_case")]
pub enum CandidateSource {
    LocalLibrary,
    Favorites,
    Subscription(String),
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SelectionMode {
    Sequential,
    #[default]
    Random,
}

fn default_favorite_weight() -> u32 {
    1
}

fn is_default_favorite_weight(value: &u32) -> bool {
    *value == 1
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RotationRule {
    pub id: Uuid,
    pub name: String,
    pub enabled: bool,
    pub priority: i32,
    pub target_display_ids: Vec<String>,
    pub triggers: Vec<RuleTrigger>,
    pub sources: Vec<CandidateSource>,
    pub selection_mode: SelectionMode,
    pub avoid_recent_count: usize,
    #[serde(
        default = "default_favorite_weight",
        skip_serializing_if = "is_default_favorite_weight"
    )]
    pub favorite_weight: u32,
    pub placement: Placement,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryEvent {
    pub id: Uuid,
    pub asset_id: Uuid,
    pub display_id: Option<String>,
    pub rule_id: Option<Uuid>,
    pub applied_at: DateTime<Utc>,
    pub succeeded: bool,
    pub error_code: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Favorite {
    pub asset_id: Uuid,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PluginInstallation {
    pub plugin_id: String,
    pub version: String,
    pub enabled: bool,
    pub config_schema_version: u32,
    /// Configuration values and secret references. Secret values themselves
    /// must never be stored here.
    pub config: BTreeMap<String, serde_json::Value>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SourceInstance {
    pub id: String,
    pub plugin_id: String,
    pub name: String,
    pub plugin_version: String,
    pub enabled: bool,
    pub use_proxy: bool,
    pub config_schema_version: u32,
    /// Instance-wide settings and database credential references only.
    pub config: BTreeMap<String, serde_json::Value>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SourceContent {
    pub id: String,
    pub source_instance_id: String,
    pub name: String,
    pub enabled: bool,
    pub position: i32,
    /// Plugin-defined content such as one search, feed, board, or collection.
    pub config: BTreeMap<String, serde_json::Value>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SyncEntityKind {
    Favorite,
    History,
    Rule,
    Setting,
    Plugin,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SyncChange {
    pub id: Uuid,
    pub entity_kind: SyncEntityKind,
    pub entity_id: String,
    pub device_id: String,
    pub version: u64,
    pub changed_at: DateTime<Utc>,
    pub deleted: bool,
    pub payload: serde_json::Value,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn placement_parsing_is_case_insensitive_and_rejects_unknown() {
        assert_eq!("FILL".parse::<Placement>(), Ok(Placement::Fill));
        assert_eq!("fit".parse::<Placement>(), Ok(Placement::Fit));
        assert!("mosaic".parse::<Placement>().is_err());
    }

    #[test]
    fn rotation_rule_omits_default_favorite_weight() {
        let now = Utc::now();
        let rule = RotationRule {
            id: Uuid::new_v4(),
            name: "Daily".into(),
            enabled: true,
            priority: 0,
            target_display_ids: Vec::new(),
            triggers: vec![RuleTrigger::OnStartup],
            sources: vec![CandidateSource::LocalLibrary],
            selection_mode: SelectionMode::Random,
            avoid_recent_count: 4,
            favorite_weight: 1,
            placement: Placement::Fill,
            updated_at: now,
            deleted_at: None,
        };
        let serialized = serde_json::to_value(&rule).unwrap();
        assert!(serialized.get("favorite_weight").is_none());
    }
}
