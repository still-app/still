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

struct StaticTransport(Result<Vec<u8>, String>);

impl wallpaper_source_host::HttpTransport for StaticTransport {
    fn execute(
        &self,
        _request: &wallpaper_plugin_sdk::HostHttpRequest,
        _timeout: std::time::Duration,
        _proxy: Option<&url::Url>,
    ) -> Result<wallpaper_source_host::TransportResponse, wallpaper_source_host::HostError> {
        match &self.0 {
            Ok(bytes) => Ok(wallpaper_source_host::TransportResponse {
                status: 200,
                content_type: Some("image/png".into()),
                body: bytes.clone(),
                retry_after: None,
                location: None,
            }),
            Err(reason) => Err(wallpaper_source_host::HostError::Transport(reason.clone())),
        }
    }
}

fn encode_test_png(width: u32, height: u32, rgba: [u8; 4]) -> (Vec<u8>, String) {
    use sha2::{Digest, Sha256};
    let img = image::RgbaImage::from_pixel(width, height, image::Rgba(rgba));
    let mut bytes = Vec::new();
    img.write_to(
        &mut std::io::Cursor::new(&mut bytes),
        image::ImageFormat::Png,
    )
    .unwrap();
    let sha = format!("{:x}", Sha256::digest(&bytes));
    (bytes, sha)
}

#[test]
fn ensure_original_asset_upgrades_preview_in_place_and_falls_back_when_offline() {
    let dir = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::open_root(dir.path().to_path_buf()).unwrap();
    paths.ensure_layout().unwrap();
    let db = Database::open(&paths.database).unwrap();
    let ctx = SourceContext {
        paths: paths.clone(),
        database: db,
    };
    let now = Utc::now();

    let (preview_bytes, preview_sha) = encode_test_png(64, 36, [10, 20, 30, 255]);
    let preview_file = dir.path().join("preview.png");
    std::fs::write(&preview_file, &preview_bytes).unwrap();

    let (original_bytes, original_sha) = encode_test_png(128, 72, [200, 80, 40, 255]);

    let asset_id = Uuid::new_v4();
    let mut metadata = std::collections::BTreeMap::new();
    metadata.insert("download.is_preview".into(), json!(true));
    metadata.insert(
        "download.original".into(),
        json!({
            "url": "https://cdn.example.com/photo-full.png",
            "width": 128,
            "height": 72,
            "mime_type": "image/png"
        }),
    );

    ctx.database
        .upsert_asset(&Asset {
            id: asset_id,
            kind: AssetKind::Remote,
            local_path: Some(preview_file.clone()),
            source_plugin_id: Some("unsplash".into()),
            source_item_id: Some("u-1".into()),
            source_page_url: Some("https://unsplash.com/photos/u-1".into()),
            content_hash: Some(preview_sha),
            width: 64,
            height: 36,
            mime_type: Some("image/png".into()),
            title: Some("Preview Photo".into()),
            description: None,
            tags: vec!["mountain".into()],
            content_rating: Default::default(),
            attribution: None,
            metadata,
            created_at: now,
            updated_at: now,
            deleted_at: None,
            hidden_at: None,
        })
        .unwrap();

    // Network failure gracefully falls back to preview local_path.
    let offline = ctx
        .ensure_original_asset_with_transport(asset_id, StaticTransport(Err("offline".into())))
        .unwrap();
    assert_eq!(offline["upgraded"], false);
    assert_eq!(offline["fallback"], true);
    assert_eq!(
        offline["localPath"],
        preview_file.to_string_lossy().as_ref()
    );

    // Online upgrade preserves asset ID, replaces file & metadata cleanly.
    let upgraded = ctx
        .ensure_original_asset_with_transport(asset_id, StaticTransport(Ok(original_bytes)))
        .unwrap();
    assert_eq!(upgraded["assetId"], asset_id.to_string());
    assert_eq!(upgraded["upgraded"], true);

    let refreshed = ctx.database.asset(asset_id).unwrap().unwrap();
    assert_eq!(refreshed.id, asset_id);
    assert_eq!(refreshed.width, 128);
    assert_eq!(refreshed.height, 72);
    assert_eq!(
        refreshed.content_hash.as_deref(),
        Some(original_sha.as_str())
    );
    assert!(!refreshed.metadata.contains_key("download.is_preview"));
    assert!(!refreshed.metadata.contains_key("download.original"));
    assert_eq!(
        refreshed
            .metadata
            .get("download.direct_url")
            .and_then(Value::as_str),
        Some("https://cdn.example.com/photo-full.png")
    );
    assert!(refreshed.metadata.contains_key("thumbnail_path"));

    // Calling again on non-preview asset is a no-op without hitting network.
    let noop = ctx
        .ensure_original_asset_with_transport(
            asset_id,
            StaticTransport(Err("should not dial".into())),
        )
        .unwrap();
    assert_eq!(noop["upgraded"], false);
    assert!(noop.get("fallback").is_none());
}

#[test]
fn import_peer_source_assets_verifies_sha256_deduplicates_and_rejects_tampered_blobs() {
    let dir = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::open_root(dir.path().to_path_buf()).unwrap();
    paths.ensure_layout().unwrap();
    let db = Database::open(&paths.database).unwrap();
    let now = Utc::now();
    db.upsert_source_instance(&SourceInstance {
        id: "inst-mediarss".into(),
        plugin_id: "mediarss".into(),
        name: "Curated".into(),
        plugin_version: "0.1.3".into(),
        enabled: true,
        use_proxy: false,
        config_schema_version: 1,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    })
    .unwrap();
    let ctx = SourceContext {
        paths: paths.clone(),
        database: db,
    };

    let (png_bytes, sha) = encode_test_png(48, 48, [12, 180, 90, 255]);
    let valid_tmp = dir.path().join("peer-valid.tmp");
    std::fs::write(&valid_tmp, &png_bytes).unwrap();

    let tampered_tmp = dir.path().join("peer-tampered.tmp");
    std::fs::write(&tampered_tmp, b"not-a-valid-hash").unwrap();

    let result = ctx
        .execute_source(Command::ImportPeerSourceAssets {
            items: vec![
                commands::PeerImportedAssetInput {
                    temp_path: valid_tmp.clone(),
                    expected_sha256: sha.clone(),
                    source_plugin_id: "mediarss".into(),
                    source_instance_id: Some("inst-mediarss".into()),
                    source_content_id: Some("feed-1".into()),
                    source_item_id: Some("item-42".into()),
                    source_page_url: Some("https://feed.example/42".into()),
                    title: Some("Peer Cached".into()),
                    description: None,
                    author: Some("Alice".into()),
                    license: None,
                    attribution_text: None,
                    tags: vec!["nature".into()],
                    download_quality: Some(wallpaper_source_host::DownloadQuality::Preview),
                    download_original: Some(json!({"url": "https://cdn.example/42-orig.png"})),
                },
                commands::PeerImportedAssetInput {
                    temp_path: tampered_tmp,
                    expected_sha256: "f".repeat(64),
                    source_plugin_id: "mediarss".into(),
                    source_instance_id: None,
                    source_content_id: None,
                    source_item_id: None,
                    source_page_url: None,
                    title: None,
                    description: None,
                    author: None,
                    license: None,
                    attribution_text: None,
                    tags: Vec::new(),
                    download_quality: None,
                    download_original: None,
                },
            ],
        })
        .unwrap();

    assert_eq!(result["imported"], 1);
    assert_eq!(result["reused"], 0);
    assert_eq!(result["failed"].as_array().unwrap().len(), 1);
    let ids = result["assetIds"].as_array().unwrap();
    assert_eq!(ids.len(), 1);
    let imported_id = Uuid::parse_str(ids[0].as_str().unwrap()).unwrap();

    let saved = ctx.database.asset(imported_id).unwrap().unwrap();
    assert_eq!(
        saved.metadata.get("download.source_peer"),
        Some(&json!(true))
    );
    assert_eq!(
        saved.metadata.get("download.is_preview"),
        Some(&json!(true))
    );
    assert_eq!(
        saved.metadata.get("source_content_id"),
        Some(&json!("feed-1"))
    );
    assert_eq!(
        saved.metadata.get("source_instance_id"),
        Some(&json!("inst-mediarss"))
    );
    assert_eq!(saved.width, 48);
    assert!(saved.local_path.as_ref().unwrap().is_file());

    // Re-importing the exact hash reuses the existing asset without duplicating.
    let dup_tmp = dir.path().join("peer-dup.tmp");
    std::fs::write(&dup_tmp, &png_bytes).unwrap();
    let second = ctx
        .execute_source(Command::ImportPeerSourceAssets {
            items: vec![commands::PeerImportedAssetInput {
                temp_path: dup_tmp,
                expected_sha256: sha,
                source_plugin_id: "mediarss".into(),
                source_instance_id: Some("inst-mediarss".into()),
                source_content_id: Some("feed-1".into()),
                source_item_id: Some("item-42".into()),
                source_page_url: None,
                title: None,
                description: None,
                author: None,
                license: None,
                attribution_text: None,
                tags: Vec::new(),
                download_quality: None,
                download_original: None,
            }],
        })
        .unwrap();
    assert_eq!(second["imported"], 0);
    assert_eq!(second["reused"], 1);
    assert_eq!(second["assetIds"][0], imported_id.to_string());
}

#[test]
fn upgrade_low_res_assets_preserves_transient_failures_and_favorites() {
    let dir = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::open_root(dir.path().to_path_buf()).unwrap();
    paths.ensure_layout().unwrap();
    let db = Database::open(&paths.database).unwrap();
    let now = Utc::now();

    let (png_bytes, _) = encode_test_png(48, 48, [40, 80, 120, 255]);
    let write_img = |name: &str| {
        let p = paths.source_files.join(name);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, &png_bytes).unwrap();
        p
    };

    let transient_id = Uuid::new_v4();
    let permanent_missing_id = Uuid::new_v4();
    let permanent_404_id = Uuid::new_v4();
    let favorite_id = Uuid::new_v4();

    let make_asset =
        |id: Uuid, file_name: &str, hash: &str, original: Option<serde_json::Value>| Asset {
            id,
            kind: AssetKind::Remote,
            content_hash: Some(hash.into()),
            local_path: Some(write_img(file_name)),
            source_plugin_id: Some("unsplash".into()),
            source_item_id: Some(format!("item-{id}")),
            source_page_url: None,
            title: Some(format!("Title {file_name}")),
            description: None,
            width: 48,
            height: 48,
            mime_type: Some("image/png".into()),
            tags: Vec::new(),
            content_rating: wallpaper_core::ContentRating::Safe,
            attribution: None,
            metadata: {
                let mut m = std::collections::BTreeMap::new();
                m.insert("download.is_preview".into(), json!(true));
                if let Some(orig) = original {
                    m.insert("download.original".into(), orig);
                }
                m
            },
            created_at: now,
            updated_at: now,
            deleted_at: None,
            hidden_at: None,
        };

    // URL deliberately contains 404/410 digits to verify transient transport errors are
    // classified by typed HostError variant, never string substring matching.
    db.upsert_asset(&make_asset(
        transient_id,
        "transient.png",
        "hash-transient",
        Some(json!({ "url": "https://cdn.example.com/photo-40410-orig.png" })),
    ))
    .unwrap();
    db.upsert_asset(&make_asset(
        permanent_missing_id,
        "permanent.png",
        "hash-permanent",
        None,
    ))
    .unwrap();
    db.upsert_asset(&make_asset(
        permanent_404_id,
        "permanent-404.png",
        "hash-permanent-404",
        Some(json!({ "url": "https://cdn.example.com/missing-item.png" })),
    ))
    .unwrap();
    db.upsert_asset(&make_asset(
        favorite_id,
        "favorite.png",
        "hash-favorite",
        None,
    ))
    .unwrap();
    db.set_favorite(favorite_id, true).unwrap();

    struct UpgradeMockTransport;
    impl wallpaper_source_host::HttpTransport for UpgradeMockTransport {
        fn execute(
            &self,
            request: &wallpaper_plugin_sdk::HostHttpRequest,
            _timeout: std::time::Duration,
            _proxy: Option<&url::Url>,
        ) -> Result<wallpaper_source_host::TransportResponse, wallpaper_source_host::HostError>
        {
            if request.url.path().contains("missing-item") {
                Ok(wallpaper_source_host::TransportResponse {
                    status: 404,
                    content_type: Some("text/plain".into()),
                    body: b"not found".to_vec(),
                    retry_after: None,
                    location: None,
                })
            } else {
                Err(wallpaper_source_host::HostError::Transport(
                    "transient connection refused on photo-40410".into(),
                ))
            }
        }
    }

    let ctx = SourceContext {
        paths,
        database: db,
    };
    let outcome = ctx
        .upgrade_low_res_assets_with_transport(true, || UpgradeMockTransport)
        .unwrap();

    assert_eq!(outcome["upgraded"], 0);
    assert_eq!(outcome["failed"], 1);
    assert_eq!(outcome["retired"], 2);

    assert!(
        ctx.database
            .asset(transient_id)
            .unwrap()
            .unwrap()
            .deleted_at
            .is_none()
    );
    assert!(
        ctx.database
            .asset(permanent_missing_id)
            .unwrap()
            .unwrap()
            .deleted_at
            .is_some()
    );
    assert!(
        ctx.database
            .asset(permanent_404_id)
            .unwrap()
            .unwrap()
            .deleted_at
            .is_some()
    );
    assert!(
        ctx.database
            .asset(favorite_id)
            .unwrap()
            .unwrap()
            .deleted_at
            .is_none()
    );
}

#[test]
fn import_filters_portrait_and_undersized_items_pre_download_and_post_decode() {
    use std::collections::HashMap;
    use std::sync::{Arc, Mutex};
    use wallpaper_plugin_sdk::{ContentRating, WallpaperItem, WallpaperVariant};

    struct MapTransport {
        responses: HashMap<String, Vec<u8>>,
        dialed: Arc<Mutex<Vec<String>>>,
    }
    impl wallpaper_source_host::HttpTransport for MapTransport {
        fn execute(
            &self,
            request: &wallpaper_plugin_sdk::HostHttpRequest,
            _timeout: std::time::Duration,
            _proxy: Option<&url::Url>,
        ) -> Result<wallpaper_source_host::TransportResponse, wallpaper_source_host::HostError>
        {
            let key = request.url.as_str().to_owned();
            self.dialed.lock().unwrap().push(key.clone());
            match self.responses.get(&key) {
                Some(bytes) => Ok(wallpaper_source_host::TransportResponse {
                    status: 200,
                    content_type: Some("image/png".into()),
                    body: bytes.clone(),
                    retry_after: None,
                    location: None,
                }),
                None => Err(wallpaper_source_host::HostError::Transport(format!(
                    "unexpected URL: {key}"
                ))),
            }
        }
    }

    let dir = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::open_root(dir.path().to_path_buf()).unwrap();
    paths.ensure_layout().unwrap();
    let db = Database::open(&paths.database).unwrap();
    let now = Utc::now();
    let plugin = Plugin(PluginManifest::new(
        "org.example.source.photos",
        "Photos",
        "1.0.0",
        "Publisher",
        "Photos",
        ["photos.example"],
    ));
    let instance = SourceInstance {
        id: "inst-filter".into(),
        plugin_id: plugin.0.id.clone(),
        name: "Filtered".into(),
        plugin_version: "1.0.0".into(),
        enabled: true,
        use_proxy: false,
        config_schema_version: 1,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    };
    db.upsert_source_instance(&instance).unwrap();
    db.upsert_source_content(&SourceContent {
        id: "cnt-1".into(),
        source_instance_id: instance.id.clone(),
        name: "Feed".into(),
        enabled: true,
        position: 0,
        config: Config::new(),
        updated_at: now,
        deleted_at: None,
    })
    .unwrap();

    let ctx = SourceContext {
        paths: paths.clone(),
        database: db,
    };

    let (post_decode_portrait_bytes, portrait_sha) = encode_test_png(60, 120, [200, 10, 10, 255]);
    let (valid_landscape_bytes, _) = encode_test_png(200, 120, [10, 200, 10, 255]);
    let dialed = Arc::new(Mutex::new(Vec::new()));
    let transport = MapTransport {
        responses: HashMap::from([
            (
                "https://photos.example/unknown-portrait.png".into(),
                post_decode_portrait_bytes,
            ),
            (
                "https://photos.example/valid-landscape.png".into(),
                valid_landscape_bytes,
            ),
        ]),
        dialed: Arc::clone(&dialed),
    };

    let item = |id: &str, url: &str, dims: Option<(u32, u32)>| WallpaperItem {
        id: id.into(),
        title: Some(id.into()),
        description: None,
        author: None,
        source_page_url: url::Url::parse("https://photos.example/page").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: Vec::new(),
        content_rating: ContentRating::Safe,
        location: None,
        variants: vec![WallpaperVariant {
            url: url::Url::parse(url).unwrap(),
            mime_type: Some("image/png".into()),
            width: dims.map(|d| d.0),
            height: dims.map(|d| d.1),
            file_size: None,
            checksum: None,
        }],
        metadata: std::collections::BTreeMap::new(),
    };

    let page = wallpaper_plugin_sdk::WallpaperPage {
        items: vec![
            // Pre-download rejected: declared portrait
            item(
                "pre-portrait",
                "https://photos.example/pre-portrait.png",
                Some((100, 200)),
            ),
            // Pre-download rejected: declared undersized
            item(
                "pre-small",
                "https://photos.example/pre-small.png",
                Some((120, 90)),
            ),
            // Post-decode rejected: no declared dims, actual PNG is 60x120 portrait
            item(
                "post-portrait",
                "https://photos.example/unknown-portrait.png",
                None,
            ),
            // Accepted: no declared dims, actual PNG is 200x120 >= 160x100
            item(
                "accepted",
                "https://photos.example/valid-landscape.png",
                None,
            ),
        ],
        next_cursor: Some("2".into()),
    };

    let outcome = ctx
        .import_page_with_transport(
            &plugin,
            &instance,
            "cnt-1",
            &Config::new(),
            &page,
            wallpaper_source_host::DownloadQuality::Original,
            super::execution::ImportFilter {
                landscape_only: true,
                min_width: Some(160),
                min_height: Some(100),
            },
            transport,
        )
        .unwrap();

    assert_eq!(outcome["imported"], 1);
    assert_eq!(outcome["skipped"], 3);
    assert!(outcome["failed"].as_array().unwrap().is_empty());
    assert_eq!(outcome["assetIds"].as_array().unwrap().len(), 1);

    let urls = dialed.lock().unwrap();
    assert!(
        !urls
            .iter()
            .any(|u| u.contains("pre-portrait") || u.contains("pre-small"))
    );

    // Unreferenced rejected post-decode image file was cleaned up and not committed to DB.
    let kept = ctx.database.list_assets().unwrap();
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].source_item_id.as_deref(), Some("accepted"));
    let orphan_path = paths
        .source_files
        .join(&instance.id)
        .join(format!("{portrait_sha}.png"));
    assert!(!orphan_path.exists());
}

#[test]
fn slice_wallpaper_page_splits_micro_batches_without_skipping_or_out_of_bounds() {
    let mk = |id: &str| wallpaper_plugin_sdk::WallpaperItem {
        id: id.into(),
        title: None,
        description: None,
        author: None,
        source_page_url: url::Url::parse("https://photos.example/page").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: Vec::new(),
        content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
        location: None,
        variants: Vec::new(),
        metadata: std::collections::BTreeMap::new(),
    };
    let page = wallpaper_plugin_sdk::WallpaperPage {
        items: (0..10).map(|i| mk(&format!("item-{i}"))).collect(),
        next_cursor: Some("2".into()),
    };

    let b0 = super::execution::slice_wallpaper_page(&page, Some(0), Some(4));
    let b1 = super::execution::slice_wallpaper_page(&page, Some(4), Some(4));
    let b2 = super::execution::slice_wallpaper_page(&page, Some(8), Some(4));
    let b3 = super::execution::slice_wallpaper_page(&page, Some(12), Some(4));
    let ids = |p: &wallpaper_plugin_sdk::WallpaperPage| -> Vec<String> {
        p.items.iter().map(|i| i.id.clone()).collect()
    };
    assert_eq!(ids(&b0), vec!["item-0", "item-1", "item-2", "item-3"]);
    assert_eq!(ids(&b1), vec!["item-4", "item-5", "item-6", "item-7"]);
    assert_eq!(ids(&b2), vec!["item-8", "item-9"]);
    assert!(ids(&b3).is_empty());
    assert_eq!(b0.next_cursor.as_deref(), Some("2"));
}

#[test]
fn preview_import_filter_evaluates_original_resolution_instead_of_downscaled_preview() {
    use wallpaper_core::{Asset, AssetKind, ContentRating};
    use wallpaper_plugin_sdk::{WallpaperItem, WallpaperVariant};
    use wallpaper_source_host::DownloadQuality;

    let filter = super::execution::ImportFilter {
        landscape_only: true,
        min_width: Some(2048),
        min_height: Some(1152),
    };
    let mk_item = |id: &str, variants: Vec<WallpaperVariant>| WallpaperItem {
        id: id.into(),
        title: None,
        description: None,
        author: None,
        source_page_url: url::Url::parse("https://photos.example/page").unwrap(),
        license: None,
        attribution: None,
        published_at: None,
        tags: Vec::new(),
        content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
        location: None,
        variants,
        metadata: std::collections::BTreeMap::new(),
    };
    let mk_variant = |url: &str, width: Option<u32>, height: Option<u32>| WallpaperVariant {
        url: url::Url::parse(url).unwrap(),
        mime_type: Some("image/jpeg".into()),
        width,
        height,
        file_size: None,
        checksum: None,
    };
    let mk_asset = |width: u32, height: u32, is_preview: bool, orig_dims: Option<(u32, u32)>| {
        let mut metadata = std::collections::BTreeMap::new();
        if is_preview {
            metadata.insert("download.is_preview".into(), serde_json::json!(true));
            metadata.insert(
                "download.original".into(),
                serde_json::json!({
                    "url": "https://photos.example/uhd.jpg",
                    "width": orig_dims.map(|(w, _)| w),
                    "height": orig_dims.map(|(_, h)| h),
                }),
            );
        }
        Asset {
            id: uuid::Uuid::new_v4(),
            kind: AssetKind::Local,
            content_hash: Some("hash".into()),
            local_path: None,
            source_plugin_id: Some("org.wallpaper.source.test".into()),
            source_item_id: Some("item".into()),
            source_page_url: None,
            title: None,
            description: None,
            width,
            height,
            mime_type: Some("image/jpeg".into()),
            tags: Vec::new(),
            content_rating: ContentRating::Safe,
            attribution: None,
            metadata,
            created_at: chrono::Utc::now(),
            updated_at: chrono::Utc::now(),
            deleted_at: None,
            hidden_at: None,
        }
    };

    // Bing-style: unbounded UHD original + 1920x1080 preview passes pre- and post-filter.
    let bing_item = mk_item(
        "bing-uhd",
        vec![
            mk_variant("https://www.bing.com/th?id=uhd.jpg", None, None),
            mk_variant(
                "https://www.bing.com/th?id=1920.jpg",
                Some(1920),
                Some(1080),
            ),
        ],
    );
    assert!(super::execution::item_matches_import_filter(
        &bing_item,
        50 * 1024 * 1024,
        DownloadQuality::Preview,
        filter,
    ));
    let bing_asset = mk_asset(1920, 1080, true, None);
    assert!(super::execution::asset_matches_import_filter(
        &bing_asset,
        DownloadQuality::Preview,
        filter,
    ));

    // Unsplash-style: 4000x3000 original + 1920x1280 preview passes pre- and post-filter.
    let unsplash_item = mk_item(
        "unsplash-4k",
        vec![
            mk_variant(
                "https://images.unsplash.com/photo?w=4000",
                Some(4000),
                Some(3000),
            ),
            mk_variant(
                "https://images.unsplash.com/photo?w=1920",
                Some(1920),
                Some(1280),
            ),
        ],
    );
    assert!(super::execution::item_matches_import_filter(
        &unsplash_item,
        50 * 1024 * 1024,
        DownloadQuality::Preview,
        filter,
    ));
    let unsplash_asset = mk_asset(1920, 1280, true, Some((4000, 3000)));
    assert!(super::execution::asset_matches_import_filter(
        &unsplash_asset,
        DownloadQuality::Preview,
        filter,
    ));

    // Portrait preview and genuinely low-res original are rejected.
    let portrait_item = mk_item(
        "portrait",
        vec![
            mk_variant(
                "https://images.unsplash.com/portrait?w=3000",
                Some(3000),
                Some(4000),
            ),
            mk_variant(
                "https://images.unsplash.com/portrait?w=1280",
                Some(1280),
                Some(1920),
            ),
        ],
    );
    assert!(!super::execution::item_matches_import_filter(
        &portrait_item,
        50 * 1024 * 1024,
        DownloadQuality::Preview,
        filter,
    ));
    let portrait_asset = mk_asset(1280, 1920, true, None);
    assert!(!super::execution::asset_matches_import_filter(
        &portrait_asset,
        DownloadQuality::Preview,
        filter,
    ));

    let low_res_item = mk_item(
        "low-res",
        vec![mk_variant(
            "https://photos.example/small.jpg",
            Some(1200),
            Some(800),
        )],
    );
    assert!(!super::execution::item_matches_import_filter(
        &low_res_item,
        50 * 1024 * 1024,
        DownloadQuality::Preview,
        filter,
    ));
    let low_res_asset = mk_asset(1200, 800, false, None);
    assert!(!super::execution::asset_matches_import_filter(
        &low_res_asset,
        DownloadQuality::Preview,
        filter,
    ));
}

#[test]
fn widget_only_plugin_without_ui_is_not_classified_as_source_plugin() {
    use wallpaper_plugin_sdk::{
        ConfigSchema, PluginManifest, SourceCapabilities, SourcePlugin, WidgetBindingKind,
        WidgetDescription, WidgetSize, WidgetSurface, WidgetUpdatePolicy,
    };

    struct WidgetOnlyPlugin;
    impl SourcePlugin for WidgetOnlyPlugin {
        fn manifest(&self) -> PluginManifest {
            PluginManifest::new(
                "org.example.widget",
                "Widget",
                "1.0.0",
                "Author",
                "",
                ["example.com"],
            )
        }
        fn config_schema(&self) -> ConfigSchema {
            ConfigSchema {
                version: 1,
                fields: vec![],
            }
        }
        fn capabilities(&self) -> SourceCapabilities {
            SourceCapabilities::default()
        }
        fn validate_config(
            &self,
            _config: &std::collections::BTreeMap<String, Value>,
        ) -> Result<(), wallpaper_plugin_sdk::PluginError> {
            Ok(())
        }
        fn widget(&self) -> Option<WidgetDescription> {
            Some(WidgetDescription {
                default_title: std::collections::BTreeMap::from([("en".into(), "Widget".into())]),
                supported_surfaces: vec![WidgetSurface::InApp],
                supported_bindings: vec![WidgetBindingKind::None],
                update_policy: WidgetUpdatePolicy::Static,
                default_size: WidgetSize {
                    width: 320,
                    height: 180,
                },
                supports_manual_refresh: false,
                max_blocks: 4,
                text_inputs: vec![],
            })
        }
    }

    let plugin = WidgetOnlyPlugin;
    assert!(!super::is_source_plugin(&plugin));
    assert!(!super::utility_plugin(&plugin));
}
