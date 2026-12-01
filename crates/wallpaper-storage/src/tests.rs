use std::collections::BTreeMap;

use uuid::Uuid;
use wallpaper_core::{
    Asset, AssetKind, ContentRating, HistoryEvent, PluginInstallation, SourceContent,
    SourceInstance,
};

use super::*;

#[test]
fn concurrent_preview_connections_open_bind_and_write_without_snapshot_upgrade_failures() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("wallpaper.db");
    let barrier = std::sync::Arc::new(std::sync::Barrier::new(8));
    std::thread::scope(|scope| {
        for worker in 0..8 {
            let barrier = barrier.clone();
            let path = path.clone();
            let root = root.path();
            scope.spawn(move || {
                barrier.wait();
                for iteration in 0..12 {
                    let database = Database::open(&path).unwrap();
                    database.bind_portable_root(root).unwrap();
                    database
                        .with_transaction(|db| {
                            let key = format!("preview.{worker}");
                            let _previous = db.setting(&key)?;
                            std::thread::yield_now();
                            db.set_setting(&key, &iteration.to_string())
                        })
                        .unwrap();
                }
            });
        }
    });
    let database = Database::open(&path).unwrap();
    for worker in 0..8 {
        assert_eq!(
            database
                .setting(&format!("preview.{worker}"))
                .unwrap()
                .as_deref(),
            Some("11")
        );
    }
    assert_eq!(schema_version(&database.connection).unwrap(), 11);
}

fn asset() -> Asset {
    let now = Utc::now();
    Asset {
        id: Uuid::new_v4(),
        kind: AssetKind::Local,
        content_hash: Some("abc".into()),
        local_path: Some("/tmp/test.jpg".into()),
        source_plugin_id: None,
        source_item_id: None,
        source_page_url: None,
        title: Some("Test".into()),
        description: None,
        width: 1920,
        height: 1080,
        mime_type: Some("image/jpeg".into()),
        tags: vec![],
        content_rating: ContentRating::Safe,
        attribution: None,
        metadata: BTreeMap::new(),
        created_at: now,
        updated_at: now,
        deleted_at: None,
        hidden_at: None,
    }
}

#[test]
fn moving_a_portable_snapshot_rebases_owned_paths_and_keeps_identity_and_secrets() {
    let original = tempfile::tempdir().unwrap();
    let moved = tempfile::tempdir().unwrap();
    let relative = Path::new("sources").join("instance").join("wallpaper.jpg");
    std::fs::create_dir_all(moved.path().join("sources/instance")).unwrap();
    std::fs::write(moved.path().join(&relative), b"owned image").unwrap();
    let database = Database::in_memory().unwrap();
    database.bind_portable_root(original.path()).unwrap();
    let mut owned = asset();
    owned.local_path = Some(original.path().join(&relative));
    owned.source_plugin_id = Some("org.wallpaper.source.bing".into());
    database.upsert_asset(&owned).unwrap();
    database.set_favorite(owned.id, true).unwrap();
    let mut external = asset();
    external.content_hash = Some("external".into());
    external.local_path = Some(original.path().with_extension("external").join("wall.jpg"));
    database.upsert_asset(&external).unwrap();
    let secret = original.path().to_string_lossy();
    database
        .set_setting("network.proxy_password", &secret)
        .unwrap();
    let snapshot = moved.path().join("wallpaper.db");
    database.export_backup(&snapshot, true).unwrap();
    let reopened = Database::open(&snapshot).unwrap();
    reopened.bind_portable_root(moved.path()).unwrap();
    assert_eq!(
        reopened.asset(owned.id).unwrap().unwrap().local_path,
        Some(moved.path().join(&relative))
    );
    assert_eq!(
        reopened
            .asset_by_local_path(&moved.path().join(&relative))
            .unwrap()
            .unwrap()
            .id,
        owned.id
    );
    assert_eq!(
        reopened.asset(external.id).unwrap().unwrap().local_path,
        external.local_path
    );
    assert_eq!(
        reopened
            .setting("network.proxy_password")
            .unwrap()
            .as_deref(),
        Some(secret.as_ref())
    );
    assert!(
        reopened
            .favorites()
            .unwrap()
            .iter()
            .any(|favorite| favorite.asset_id == owned.id)
    );

    // A legacy backup has no root marker: a real owned file at the new
    // location provides evidence for its original root.
    let legacy = Database::in_memory().unwrap();
    legacy.upsert_asset(&owned).unwrap();
    legacy.bind_portable_root(moved.path()).unwrap();
    assert_eq!(
        legacy.asset(owned.id).unwrap().unwrap().local_path,
        Some(moved.path().join(relative))
    );
}

#[test]
fn stores_assets_favorites_and_history() {
    let database = Database::in_memory().unwrap();
    let asset = asset();
    database.upsert_asset(&asset).unwrap();
    database.set_favorite(asset.id, true).unwrap();
    database
        .record_history(&HistoryEvent {
            id: Uuid::new_v4(),
            asset_id: asset.id,
            display_id: Some("primary".into()),
            rule_id: None,
            applied_at: Utc::now(),
            succeeded: true,
            error_code: None,
        })
        .unwrap();

    assert_eq!(database.list_assets().unwrap(), vec![asset]);
    assert!(database.favorites().unwrap()[0].deleted_at.is_none());
    assert_eq!(database.history(10).unwrap().len(), 1);
}

#[test]
fn favorite_removal_creates_tombstone() {
    let database = Database::in_memory().unwrap();
    let asset = asset();
    database.upsert_asset(&asset).unwrap();
    database.set_favorite(asset.id, true).unwrap();
    database.set_favorite(asset.id, false).unwrap();

    assert!(database.favorites().unwrap()[0].deleted_at.is_some());
}

#[test]
fn replaced_file_retires_its_previous_content_identity() {
    let database = Database::in_memory().unwrap();
    let previous = asset();
    database.upsert_asset(&previous).unwrap();
    let mut replacement = previous.clone();
    replacement.id = Uuid::new_v4();
    replacement.content_hash = Some("changed".into());
    database.upsert_asset(&replacement).unwrap();
    assert!(
        database
            .asset(previous.id)
            .unwrap()
            .unwrap()
            .deleted_at
            .is_some()
    );
    assert_eq!(database.list_assets().unwrap(), vec![replacement]);
}

#[test]
fn sanitized_backup_excludes_credentials_without_changing_the_live_database() {
    let database = Database::in_memory().unwrap();
    database
        .set_plugin_credential("test", "api_key", "PRIVATE-CREDENTIAL-MARKER")
        .unwrap();
    database
        .set_setting("network.proxy_password", "PRIVATE-PROXY-MARKER")
        .unwrap();
    let directory = tempfile::tempdir().unwrap();
    let target = directory.path().join("snapshot.db");
    database.export_backup(&target, false).unwrap();
    let restored = Database::open(&target).unwrap();
    assert!(
        restored
            .plugin_credential("test", "api_key")
            .unwrap()
            .is_none()
    );
    assert!(
        restored
            .setting("network.proxy_password")
            .unwrap()
            .is_none()
    );
    let bytes = std::fs::read(&target).unwrap();
    assert!(
        !bytes
            .windows(b"PRIVATE-CREDENTIAL-MARKER".len())
            .any(|part| part == b"PRIVATE-CREDENTIAL-MARKER")
    );
    assert_eq!(
        database
            .plugin_credential("test", "api_key")
            .unwrap()
            .as_deref(),
        Some("PRIVATE-CREDENTIAL-MARKER")
    );
}

#[test]
fn finds_cached_asset_by_source_identity() {
    let database = Database::in_memory().unwrap();
    let mut asset = asset();
    asset.source_plugin_id = Some("org.wallpaper.source.test".into());
    asset.source_item_id = Some("item-42".into());
    database.upsert_asset(&asset).unwrap();

    assert_eq!(
        database
            .asset_by_source("org.wallpaper.source.test", "item-42")
            .unwrap(),
        Some(asset)
    );
    assert!(
        database
            .asset_by_source("org.wallpaper.source.test", "missing")
            .unwrap()
            .is_none()
    );
}

#[test]
fn stores_and_removes_library_folder() {
    let directory = tempfile::tempdir().unwrap();
    let database = Database::in_memory().unwrap();
    let folder = database.add_library_folder(directory.path()).unwrap();

    assert_eq!(database.library_folders().unwrap(), vec![folder.clone()]);
    assert!(database.remove_library_folder(folder.id).unwrap());
    assert!(database.library_folders().unwrap().is_empty());
}

#[test]
fn stores_plugin_config_without_changing_its_schema_version() {
    let database = Database::in_memory().unwrap();
    let installation = PluginInstallation {
        plugin_id: "org.wallpaper.source.bing".into(),
        version: "0.1.0".into(),
        enabled: true,
        config_schema_version: 1,
        config: BTreeMap::from([("market".into(), serde_json::json!("zh-CN"))]),
        updated_at: Utc::now(),
        deleted_at: None,
    };
    database.upsert_plugin_installation(&installation).unwrap();
    assert_eq!(
        database
            .plugin_installation(&installation.plugin_id)
            .unwrap(),
        Some(installation)
    );
}

#[test]
fn stores_lists_and_deletes_plugin_credentials() {
    let database = Database::in_memory().unwrap();
    database
        .set_plugin_credential("org.wallpaper.source.test", "api_key", "secret-value")
        .unwrap();

    assert_eq!(
        database
            .plugin_credential("org.wallpaper.source.test", "api_key")
            .unwrap()
            .as_deref(),
        Some("secret-value")
    );
    assert_eq!(
        database
            .plugin_credential_keys("org.wallpaper.source.test")
            .unwrap(),
        vec!["api_key"]
    );

    database
        .delete_plugin_credential("org.wallpaper.source.test", "api_key")
        .unwrap();
    assert!(
        database
            .plugin_credential("org.wallpaper.source.test", "api_key")
            .unwrap()
            .is_none()
    );
}

#[test]
fn stores_multiple_instances_and_multiple_contents_per_plugin() {
    let database = Database::in_memory().unwrap();
    let now = Utc::now();
    for (id, name) in [
        ("wallhaven-1", "Wallhaven 1"),
        ("wallhaven-2", "Wallhaven 2"),
    ] {
        database
            .upsert_source_instance(&SourceInstance {
                id: id.into(),
                plugin_id: "org.wallpaper.source.wallhaven".into(),
                name: name.into(),
                plugin_version: "1.0.0".into(),
                enabled: true,
                use_proxy: false,
                config_schema_version: 1,
                config: BTreeMap::new(),
                updated_at: now,
                deleted_at: None,
            })
            .unwrap();
    }
    for (position, query) in ["搜索内容 1", "搜索内容 2"].into_iter().enumerate() {
        database
            .upsert_source_content(&SourceContent {
                id: format!("content-{position}"),
                source_instance_id: "wallhaven-1".into(),
                name: query.into(),
                enabled: true,
                position: position as i32,
                config: BTreeMap::from([("query".into(), serde_json::json!(query))]),
                updated_at: now,
                deleted_at: None,
            })
            .unwrap();
    }
    database
        .set_source_credential("wallhaven-1", "api_key", "one", None, None)
        .unwrap();
    database
        .set_source_credential("wallhaven-2", "api_key", "two", None, None)
        .unwrap();

    assert_eq!(
        database
            .source_instances(Some("org.wallpaper.source.wallhaven"))
            .unwrap()
            .len(),
        2
    );
    assert_eq!(database.source_contents("wallhaven-1").unwrap().len(), 2);
    assert_eq!(
        database
            .source_credential("wallhaven-1", "api_key")
            .unwrap()
            .as_deref(),
        Some("one")
    );
    assert_eq!(
        database
            .source_credential("wallhaven-2", "api_key")
            .unwrap()
            .as_deref(),
        Some("two")
    );
}

#[test]
fn upgrades_a_version_four_portable_database_with_proxy_state() {
    let connection = Connection::open_in_memory().unwrap();
    connection
        .execute_batch(
            "CREATE TABLE schema_version (
                version INTEGER PRIMARY KEY,
                applied_at TEXT NOT NULL
             );
             INSERT INTO schema_version VALUES (4, '2026-01-01T00:00:00Z');
             CREATE TABLE source_instances (
                id TEXT PRIMARY KEY,
                plugin_id TEXT NOT NULL,
                name TEXT NOT NULL,
                plugin_version TEXT NOT NULL,
                enabled INTEGER NOT NULL,
                config_schema_version INTEGER NOT NULL,
                config_json TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                deleted_at TEXT
             );",
        )
        .unwrap();

    let database = Database::from_connection(connection).unwrap();
    let columns = database
        .connection
        .prepare("PRAGMA table_info(source_instances)")
        .unwrap()
        .query_map([], |row| row.get::<_, String>(1))
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    assert!(columns.iter().any(|column| column == "use_proxy"));
    assert_eq!(schema_version(&database.connection).unwrap(), 11);
}

#[test]
fn allows_the_same_content_in_independent_source_instance_assets() {
    let database = Database::in_memory().unwrap();
    let first = asset();
    let mut second = first.clone();
    second.id = Uuid::new_v4();
    second.local_path = Some("/tmp/another-instance/test.jpg".into());

    database.upsert_asset(&first).unwrap();
    database.upsert_asset(&second).unwrap();

    assert_eq!(database.list_assets().unwrap().len(), 2);
}

#[test]
fn migration_creates_partial_asset_indexes_and_bind_root_uses_readonly_fast_path() {
    let root = tempfile::tempdir().unwrap();
    let db_path = root.path().join("wallpaper.db");
    let database = Database::open(&db_path).unwrap();
    database.bind_portable_root(root.path()).unwrap();

    let indexes: Vec<String> = database
        .connection
        .prepare(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'assets' ORDER BY name",
        )
        .unwrap()
        .query_map([], |row| row.get(0))
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    assert!(indexes.iter().any(|name| name == "idx_assets_local_path"));
    assert!(indexes.iter().any(|name| name == "idx_assets_content_hash"));
    assert!(indexes.iter().any(|name| name == "idx_assets_visible"));

    // Read-only connection verifies bind_portable_root returns immediately
    // without opening a write transaction when the root already matches.
    let readonly = Database::open_read_only(&db_path).unwrap();
    readonly.bind_portable_root(root.path()).unwrap();
}

#[test]
fn hidden_assets_persist_survive_rescan_upsert_and_filter_visible_queries() {
    let database = Database::in_memory().unwrap();
    let mut visible = asset();
    visible.local_path = Some("/tmp/visible.jpg".into());
    let mut hidden = asset();
    hidden.local_path = Some("/tmp/hidden.jpg".into());
    database.upsert_asset(&visible).unwrap();
    database.upsert_asset(&hidden).unwrap();

    assert!(database.set_asset_hidden(hidden.id, true).unwrap());
    let hidden_loaded = database.asset(hidden.id).unwrap().unwrap();
    assert!(hidden_loaded.hidden_at.is_some());
    assert_eq!(database.hidden_asset_ids().unwrap(), vec![hidden.id]);
    assert_eq!(
        database
            .list_visible_assets()
            .unwrap()
            .into_iter()
            .map(|item| item.id)
            .collect::<Vec<_>>(),
        vec![visible.id]
    );
    assert_eq!(database.list_assets().unwrap().len(), 2);

    // Re-scanning an already-hidden asset with `hidden_at: None` must keep it hidden.
    let mut rescanned = hidden.clone();
    rescanned.title = Some("Rescanned Title".into());
    rescanned.hidden_at = None;
    database.upsert_asset(&rescanned).unwrap();
    let after_rescan = database.asset(hidden.id).unwrap().unwrap();
    assert_eq!(after_rescan.title.as_deref(), Some("Rescanned Title"));
    assert_eq!(after_rescan.hidden_at, hidden_loaded.hidden_at);
    assert_eq!(database.hidden_asset_ids().unwrap(), vec![hidden.id]);

    // Importing hidden IDs is idempotent and unhiding/clearing restores visibility.
    assert_eq!(
        database
            .import_hidden_assets(&[hidden.id, visible.id, Uuid::new_v4()])
            .unwrap(),
        1
    );
    assert_eq!(database.hidden_asset_ids().unwrap().len(), 2);
    assert!(database.list_visible_assets().unwrap().is_empty());

    assert!(database.set_asset_hidden(visible.id, false).unwrap());
    assert!(
        database
            .asset(visible.id)
            .unwrap()
            .unwrap()
            .hidden_at
            .is_none()
    );
    assert_eq!(database.hidden_asset_ids().unwrap(), vec![hidden.id]);

    assert_eq!(database.clear_hidden_assets().unwrap(), 1);
    assert!(database.hidden_asset_ids().unwrap().is_empty());
    assert_eq!(database.list_visible_assets().unwrap().len(), 2);
}

#[test]
fn palette_backfill_queries_skip_populated_and_unavailable_assets() {
    let database = Database::in_memory().unwrap();
    let mut legacy = asset();
    legacy.local_path = Some("/tmp/legacy.jpg".into());
    let mut corrupt = asset();
    corrupt.local_path = Some("/tmp/corrupt.jpg".into());
    let mut populated = asset();
    populated.local_path = Some("/tmp/populated.jpg".into());
    populated
        .metadata
        .insert("palette".into(), serde_json::json!(["#112233"]));
    let mut remote_only = asset();
    remote_only.kind = AssetKind::Remote;
    remote_only.local_path = None;

    for item in [&legacy, &corrupt, &populated, &remote_only] {
        database.upsert_asset(item).unwrap();
    }

    assert_eq!(database.count_assets_missing_palette().unwrap(), 2);
    assert_eq!(database.list_assets_missing_palette(1).unwrap().len(), 1);
    assert_eq!(database.list_assets_missing_palette(10).unwrap().len(), 2);

    assert!(
        database
            .set_asset_palette(legacy.id, Some(&["#abcdef".into()]))
            .unwrap()
    );
    assert_eq!(
        database
            .asset(legacy.id)
            .unwrap()
            .unwrap()
            .metadata
            .get("palette"),
        Some(&serde_json::json!(["#abcdef"]))
    );
    assert_eq!(database.count_assets_missing_palette().unwrap(), 1);

    assert!(database.set_asset_palette(corrupt.id, None).unwrap());
    assert_eq!(
        database
            .asset(corrupt.id)
            .unwrap()
            .unwrap()
            .metadata
            .get("palette_unavailable"),
        Some(&serde_json::json!(true))
    );
    assert_eq!(database.count_assets_missing_palette().unwrap(), 0);
    assert!(database.list_assets_missing_palette(10).unwrap().is_empty());
}

#[test]
fn plugin_installations_lists_active_records_in_single_ordered_query() {
    let database = Database::in_memory().unwrap();
    let now = Utc::now();
    let entries = [
        PluginInstallation {
            plugin_id: "org.wallpaper.source.wallhaven".into(),
            version: "1.0.0".into(),
            enabled: true,
            config_schema_version: 2,
            config: BTreeMap::from([("purity".into(), serde_json::json!("100"))]),
            updated_at: now,
            deleted_at: None,
        },
        PluginInstallation {
            plugin_id: "org.wallpaper.source.bing".into(),
            version: "0.2.0".into(),
            enabled: false,
            config_schema_version: 1,
            config: BTreeMap::from([("market".into(), serde_json::json!("en-US"))]),
            updated_at: now,
            deleted_at: None,
        },
        PluginInstallation {
            plugin_id: "org.wallpaper.source.deleted".into(),
            version: "0.1.0".into(),
            enabled: false,
            config_schema_version: 1,
            config: BTreeMap::new(),
            updated_at: now,
            deleted_at: Some(now),
        },
    ];
    for entry in &entries {
        database.upsert_plugin_installation(entry).unwrap();
    }

    let listed = database.plugin_installations().unwrap();
    assert_eq!(listed, vec![entries[1].clone(), entries[0].clone()]);
}
