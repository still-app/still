use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::PathBuf;
use uuid::Uuid;
use wallpaper_source_host::DownloadQuality;
type Config = BTreeMap<String, Value>;

#[derive(Debug, Deserialize)]
pub struct PeerImportedAssetInput {
    pub temp_path: PathBuf,
    pub expected_sha256: String,
    pub source_plugin_id: String,
    #[serde(default)]
    pub source_instance_id: Option<String>,
    #[serde(default)]
    pub source_content_id: Option<String>,
    #[serde(default)]
    pub source_item_id: Option<String>,
    #[serde(default)]
    pub source_page_url: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub author: Option<String>,
    #[serde(default)]
    pub license: Option<String>,
    #[serde(default)]
    pub attribution_text: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub download_quality: Option<DownloadQuality>,
    #[serde(default)]
    pub download_original: Option<Value>,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub enum Command {
    ListInstances,
    SetPluginEnabled {
        plugin_id: String,
        enabled: bool,
    },
    DiagnosticPreview {
        instance_id: String,
        content_id: String,
        cursor: Option<String>,
        limit: Option<u16>,
    },
    DiagnosticPreviewImage {
        instance_id: String,
        content_id: String,
        preview_token: String,
        item_id: String,
        #[serde(default)]
        quality: DownloadQuality,
    },
    InstallPlugin {
        package: PathBuf,
        #[serde(default)]
        id: Option<String>,
        #[serde(default)]
        version: Option<String>,
    },
    UpdatePlugin {
        package: PathBuf,
        id: String,
        previous_version: String,
        version: String,
        #[serde(default)]
        allow_new_permissions: bool,
    },
    UninstallPlugin {
        id: String,
    },
    CreateInstance {
        #[serde(default)]
        id: Option<String>,
        plugin_id: String,
        name: String,
        #[serde(default)]
        content_id: Option<String>,
        #[serde(default)]
        content_name: Option<String>,
        #[serde(default)]
        create_default_content: Option<bool>,
    },
    SaveInstance {
        id: String,
        name: String,
        enabled: bool,
        use_proxy: bool,
        config: Config,
        #[serde(default)]
        secret_values: BTreeMap<String, String>,
        #[serde(default)]
        cleared_secret_keys: Vec<String>,
    },
    RemoveInstance {
        id: String,
    },
    SaveContent {
        instance_id: String,
        id: Option<String>,
        name: String,
        enabled: bool,
        config: Config,
        #[serde(default)]
        allow_create: bool,
    },
    RemoveContent {
        instance_id: String,
        id: String,
    },
    AddFolder {
        instance_id: String,
        path: PathBuf,
    },
    RemoveFolder {
        instance_id: String,
        path: PathBuf,
    },
    Preview {
        instance_id: String,
        content_id: String,
        cursor: Option<String>,
        limit: Option<u16>,
        #[serde(default)]
        query: Option<String>,
    },
    Import {
        instance_id: String,
        content_id: String,
        preview_token: String,
        #[serde(default)]
        quality: DownloadQuality,
        #[serde(default)]
        query: Option<String>,
        #[serde(default)]
        landscape_only: bool,
        #[serde(default)]
        min_width: Option<u32>,
        #[serde(default)]
        min_height: Option<u32>,
        #[serde(default)]
        offset: Option<usize>,
        #[serde(default)]
        batch_size: Option<usize>,
    },
    PreviewImage {
        instance_id: String,
        content_id: String,
        preview_token: String,
        item_id: String,
        #[serde(default)]
        quality: DownloadQuality,
    },
    GetProxy,
    SaveProxy {
        url: String,
        username: String,
        password: Option<String>,
    },
    EnsureOriginalAsset {
        asset_id: Uuid,
    },
    ResolveAssetMetadata {
        asset_id: Uuid,
    },
    UpgradeLowResAssets {
        #[serde(default)]
        retire_unupgradable: bool,
    },
    ImportPeerSourceAssets {
        items: Vec<PeerImportedAssetInput>,
    },
}
