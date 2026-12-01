use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::PathBuf;
use wallpaper_source_host::DownloadQuality;
type Config = BTreeMap<String, Value>;

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(crate) enum Command {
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
    },
    Import {
        instance_id: String,
        content_id: String,
        preview_token: String,
        #[serde(default)]
        quality: DownloadQuality,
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
}
