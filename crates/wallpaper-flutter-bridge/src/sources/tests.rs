use super::installation::{cleanup_uninstalled_plugin, validate_update};
use super::validation::validate_preview_identity;
use super::*;
use chrono::Utc;
use serde_json::json;
use uuid::Uuid;
use wallpaper_core::{Asset, AssetKind, PluginInstallation, SourceContent, SourceInstance};
use wallpaper_plugin_sdk::ConfigSchema;
use wallpaper_plugin_sdk::{PluginError, PluginManifest, SourceCapabilities};

struct Plugin(PluginManifest);
impl SourcePlugin for Plugin {
    fn manifest(&self) -> PluginManifest {
        self.0.clone()
    }
    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities::default()
    }
    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema::default()
    }
    fn validate_config(&self, _: &Config) -> Result<(), PluginError> {
        Ok(())
    }
}

#[test]
fn automatic_updates_preserve_identity_publisher_license_and_network_access() {
    let old = Plugin(PluginManifest::new(
        "org.example.source.photos",
        "Photos",
        "1.0.0",
        "Publisher",
        "Photos",
        ["photos.example"],
    ));
    let mut next = Plugin(old.0.clone());
    next.0.version = "1.1.0".into();
    assert!(validate_update(&old, &next, &old.0.id, "1.1.0", false).is_ok());
    assert!(validate_update(&old, &next, "org.example.other", "1.1.0", false).is_err());
    assert!(validate_update(&old, &next, &old.0.id, "9.0.0", false).is_err());
    next.0.allowed_hosts.push("new.example".into());
    assert!(validate_update(&old, &next, &old.0.id, "1.1.0", false).is_err());
    // A trusted package shipped as part of an application update can carry
    // a provider's migrated API endpoints, but cannot replace its publisher.
    assert!(validate_update(&old, &next, &old.0.id, "1.1.0", true).is_ok());
    next.0.author = "Different publisher".into();
    assert!(validate_update(&old, &next, &old.0.id, "1.1.0", true).is_err());
    next.0.author = old.0.author.clone();
    next.0.license = "Different license".into();
    assert!(validate_update(&old, &next, &old.0.id, "1.1.0", true).is_err());
}

#[test]
fn previews_require_the_current_plugin_identity_and_version() {
    let plugin = Plugin(PluginManifest::new(
        "org.example.source.photos",
        "Photos",
        "2.0.0",
        "Publisher",
        "Photos",
        ["photos.example"],
    ));
    let current = json!({"token":"current","plugin_id":plugin.0.id,"plugin_version":"2.0.0"});
    assert!(validate_preview_identity(&current, "current", &plugin).is_ok());
    assert!(validate_preview_identity(&current, "other", &plugin).is_err());
    for stale in [
        json!({"token":"current"}),
        json!({"token":"current","plugin_id":plugin.0.id,"plugin_version":"1.0.0"}),
        json!({"token":"current","plugin_id":"org.example.other","plugin_version":"2.0.0"}),
    ] {
        assert!(validate_preview_identity(&stale, "current", &plugin).is_err());
    }
}

#[test]
fn uninstall_cleanup_removes_plugin_state_and_preserves_downloaded_assets_and_favorites() {
    let db = Database::in_memory().unwrap();
    let pid = "org.example.source.photos";
    let now = Utc::now();
    db.upsert_plugin_installation(&PluginInstallation {
        plugin_id: pid.into(),
        version: "1.0.0".into(),
        enabled: true,
        config_schema_version: 1,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    })
    .unwrap();
    db.set_plugin_credential(pid, "api_key", "secret-plugin")
        .unwrap();
    db.upsert_source_instance(&SourceInstance {
        id: "inst-1".into(),
        plugin_id: pid.into(),
        name: "My Photos".into(),
        plugin_version: "1.0.0".into(),
        enabled: true,
        use_proxy: false,
        config_schema_version: 1,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    })
    .unwrap();
    db.upsert_source_content(&SourceContent {
        id: "content-1".into(),
        source_instance_id: "inst-1".into(),
        name: "Feed 1".into(),
        enabled: true,
        position: 0,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    })
    .unwrap();
    db.set_source_credential("inst-1", "token", "secret-source", None, None)
        .unwrap();

    let asset_id = Uuid::new_v4();
    db.upsert_asset(&Asset {
        id: asset_id,
        kind: AssetKind::Remote,
        local_path: Some(PathBuf::from("/library/photo.png")),
        source_plugin_id: Some(pid.into()),
        source_item_id: Some("item-1".into()),
        source_page_url: None,
        content_hash: Some("abc".into()),
        width: 1920,
        height: 1080,
        mime_type: Some("image/png".into()),
        title: Some("Kept Photo".into()),
        description: None,
        tags: Vec::new(),
        content_rating: Default::default(),
        attribution: None,
        metadata: Config::new(),
        created_at: now,
        updated_at: now,
        deleted_at: None,
        hidden_at: None,
    })
    .unwrap();
    db.set_favorite(asset_id, true).unwrap();
    db.set_setting(
        "widgets.state",
        &json!({
            "enabled_plugins": { pid: true, "other.widget": true },
            "instances": [
                {"id": "w1", "plugin_id": pid, "name": "Mine"},
                {"id": "w2", "plugin_id": "other.widget", "name": "Other"}
            ],
            "revision": "r1"
        })
        .to_string(),
    )
    .unwrap();

    cleanup_uninstalled_plugin(&db, pid).unwrap();

    let inst_row = db.plugin_installation(pid).unwrap().unwrap();
    assert!(!inst_row.enabled);
    assert!(inst_row.deleted_at.is_some());
    assert!(db.plugin_credential_keys(pid).unwrap().is_empty());
    assert!(db.source_instances(Some(pid)).unwrap().is_empty());
    assert!(db.source_contents("inst-1").unwrap().is_empty());
    assert!(db.source_credential("inst-1", "token").unwrap().is_none());

    // Downloaded asset and favorite remain untouched.
    assert!(db.asset(asset_id).unwrap().is_some());
    assert_eq!(db.favorites().unwrap().len(), 1);

    // Other plugins' widget state remains intact while uninstalled plugin state is pruned.
    let widgets: Value =
        serde_json::from_str(&db.setting("widgets.state").unwrap().unwrap()).unwrap();
    assert!(widgets["enabled_plugins"].get(pid).is_none());
    assert_eq!(widgets["enabled_plugins"]["other.widget"], true);
    assert_eq!(widgets["instances"].as_array().unwrap().len(), 1);
    assert_eq!(widgets["instances"][0]["plugin_id"], "other.widget");
}
