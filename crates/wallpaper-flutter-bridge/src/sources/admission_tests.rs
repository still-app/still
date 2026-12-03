use std::fs;

use serde_json::json;
use tempfile::tempdir;
use wallpaper_storage::Database;

use super::fixtures::{command, install, instance, package, paths};
use super::plugin_enabled;

const ID: &str = "org.example.source.admission";

#[test]
fn fresh_install_master_is_off_without_changing_child_preferences() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let source = package(directory.path(), ID, "1.0.0", false, 1, false);
    install(&root, &source);
    let (id, content) = instance(&root, ID);
    let content = content.unwrap();
    let before = command(&root, json!({"command":"list_instances"})).unwrap();
    assert_eq!(before[0]["pluginEnabled"], false);
    assert_eq!(before[0]["instance"]["enabled"], true);
    assert_eq!(before[0]["contents"][0]["enabled"], true);
    for enabled in [true, false, true] {
        command(
            &root,
            json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":enabled}),
        )
        .unwrap();
        let after = command(&root, json!({"command":"list_instances"})).unwrap();
        assert_eq!(after[0]["pluginEnabled"], enabled);
        assert_eq!(after[0]["instance"], before[0]["instance"]);
        assert_eq!(after[0]["contents"], before[0]["contents"]);
    }
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":false}),
    )
    .unwrap();
    for action in [
        json!({"command":"preview","instance_id":id,"content_id":content}),
        json!({"command":"import","instance_id":id,"content_id":content,"preview_token":"invalid"}),
        json!({"command":"preview_image","instance_id":id,"content_id":content,"preview_token":"invalid","item_id":"missing"}),
    ] {
        assert_eq!(
            command(&root, action).unwrap_err(),
            "Source plugin is disabled"
        );
    }
    command(&root, json!({"command":"save_instance","id":id,"name":"Paused child","enabled":false,"use_proxy":false,"config":{}})).unwrap();
    command(&root, json!({"command":"save_content","instance_id":id,"id":content,"name":"Paused content","enabled":false,"config":{}})).unwrap();
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":true}),
    )
    .unwrap();
    let after = command(&root, json!({"command":"list_instances"})).unwrap();
    assert_eq!(after[0]["instance"]["enabled"], false);
    assert_eq!(after[0]["contents"][0]["enabled"], false);
}

#[test]
fn native_folder_indexing_checks_master_and_preserves_existing_library_on_disable() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let source = package(directory.path(), ID, "1.0.0", true, 1, false);
    install(&root, &source);
    let (id, _) = instance(&root, ID);
    let folder = directory.path().join("original pictures");
    fs::create_dir(&folder).unwrap();
    image::DynamicImage::new_rgb8(3, 2)
        .save(folder.join("one.png"))
        .unwrap();
    let add = json!({"command":"add_folder","instance_id":id,"path":folder});
    assert_eq!(
        command(&root, add.clone()).unwrap_err(),
        "Source plugin is disabled"
    );
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":true}),
    )
    .unwrap();
    assert_eq!(command(&root, add.clone()).unwrap()["indexed"], 1);
    let listed = command(&root, json!({"command":"list_instances"})).unwrap();
    let linked_path = &listed[0]["folders"][0]["path"];
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":false}),
    )
    .unwrap();
    assert_eq!(
        command(&root, add).unwrap_err(),
        "Source plugin is disabled"
    );
    command(
        &root,
        json!({"command":"remove_folder","instance_id":id,"path":linked_path}),
    )
    .unwrap();
    let database = Database::open(&paths(&root).database).unwrap();
    assert_eq!(database.list_assets().unwrap().len(), 1);
    assert!(folder.join("one.png").is_file());
}

#[test]
fn disabled_master_diagnostics_reach_the_real_host_without_bypassing_network_security() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let source = package(directory.path(), ID, "1.0.0", false, 1, false);
    install(&root, &source);
    let (id, content) = instance(&root, ID);
    let error = command(
        &root,
        json!({"command":"diagnostic_preview","instance_id":id,"content_id":content.unwrap()}),
    )
    .unwrap_err();
    assert_ne!(error, "Source plugin is disabled");
    assert!(
        error.contains("private") || error.contains("public"),
        "{error}"
    );
    let database = Database::open(&paths(&root).database).unwrap();
    assert!(!plugin_enabled(&database, ID).unwrap());
    assert!(database.list_assets().unwrap().is_empty());
}

#[test]
fn diagnostic_tokens_never_authorize_library_import_or_normal_preview_images() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let source = package(directory.path(), ID, "1.0.0", false, 1, false);
    install(&root, &source);
    let (id, content) = instance(&root, ID);
    let content = content.unwrap();
    let layout = paths(&root);
    let database = Database::open(&layout.database).unwrap();
    database.set_setting(&format!("source.diagnostic.{id}.{content}"), &json!({
        "token":"diagnostic-token", "plugin_id":ID, "plugin_version":"1.0.0",
        "request": {"context":{"requested_at":chrono::Utc::now(),"random_seed":0},"config":{},"query":null,"cursor":null,"limit":1},
        "page":{"items":[],"next_cursor":null},
    }).to_string()).unwrap();
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":true}),
    )
    .unwrap();
    let import = command(&root, json!({"command":"import","instance_id":id,"content_id":content,"preview_token":"diagnostic-token"})).unwrap_err();
    assert!(import.contains("Preview this content"), "{import}");
    let normal = command(&root, json!({"command":"preview_image","instance_id":id,"content_id":content,"preview_token":"diagnostic-token","item_id":"missing"})).unwrap_err();
    assert!(normal.contains("Check this source"), "{normal}");
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":false}),
    )
    .unwrap();
    let diagnostic = command(&root, json!({"command":"diagnostic_preview_image","instance_id":id,"content_id":content,"preview_token":"diagnostic-token","item_id":"missing"})).unwrap_err();
    assert_eq!(diagnostic, "Preview image no longer exists");
    assert!(database.list_assets().unwrap().is_empty());
}

#[test]
fn reinstall_update_and_failed_migration_preserve_the_master_and_package() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let one = package(directory.path(), ID, "1.0.0", false, 1, false);
    install(&root, &one);
    let (id, _) = instance(&root, ID);
    install(&root, &one);
    let layout = paths(&root);
    let database = Database::open(&layout.database).unwrap();
    assert!(!plugin_enabled(&database, ID).unwrap());
    let two = package(directory.path(), ID, "2.0.0", false, 1, false);
    command(&root, json!({"command":"update_plugin","package":two,"id":ID,"previous_version":"1.0.0","version":"2.0.0"})).unwrap();
    assert!(!plugin_enabled(&database, ID).unwrap());
    let rejected = package(directory.path(), ID, "3.0.0", false, 2, true);
    let before = database.source_instance(&id).unwrap().unwrap();
    let error = command(&root, json!({"command":"update_plugin","package":rejected,"id":ID,"previous_version":"2.0.0","version":"3.0.0"})).unwrap_err();
    assert!(error.contains("fixture migration rejected"), "{error}");
    assert!(!plugin_enabled(&database, ID).unwrap());
    assert_eq!(database.source_instance(&id).unwrap().unwrap(), before);
    assert_eq!(
        database.plugin_installation(ID).unwrap().unwrap().version,
        "2.0.0"
    );
    let registry = wallpaper_plugin_registry::PluginRegistry::discover(&layout.plugins).unwrap();
    assert_eq!(registry.find(ID).unwrap().manifest().version, "2.0.0");
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":true}),
    )
    .unwrap();
    install(&root, &one);
    assert!(plugin_enabled(&database, ID).unwrap());
}

#[test]
fn legacy_packages_without_an_activation_row_stay_enabled_across_update() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let one = package(directory.path(), ID, "1.0.0", false, 1, false);
    let layout = paths(&root);
    layout.ensure_layout().unwrap();
    let installed = layout.plugins.join(ID);
    fs::create_dir(&installed).unwrap();
    for file in ["plugin.toml", "plugin.wasm", "logo.png"] {
        fs::copy(one.join(file), installed.join(file)).unwrap();
    }
    let database = Database::open(&layout.database).unwrap();
    assert!(database.plugin_installation(ID).unwrap().is_none());
    assert!(plugin_enabled(&database, ID).unwrap());
    let _ = instance(&root, ID);
    let two = package(directory.path(), ID, "2.0.0", false, 1, false);
    command(&root, json!({"command":"update_plugin","package":two,"id":ID,"previous_version":"1.0.0","version":"2.0.0"})).unwrap();
    assert!(plugin_enabled(&database, ID).unwrap());
    assert!(database.plugin_installation(ID).unwrap().unwrap().enabled);
    let mut removed = database.plugin_installation(ID).unwrap().unwrap();
    removed.deleted_at = Some(chrono::Utc::now());
    database.upsert_plugin_installation(&removed).unwrap();
    assert!(!plugin_enabled(&database, ID).unwrap());
}

#[test]
fn search_query_requires_search_capability_and_uses_isolated_preview_key() {
    let directory = tempdir().unwrap();
    let root = directory.path().join("data");
    let source = package(directory.path(), ID, "1.0.0", false, 1, false);
    install(&root, &source);
    let (id, content) = instance(&root, ID);
    let content = content.unwrap();
    command(
        &root,
        json!({"command":"set_plugin_enabled","plugin_id":ID,"enabled":true}),
    )
    .unwrap();
    let err = command(
        &root,
        json!({"command":"preview","instance_id":id,"content_id":content,"query":"alpine"}),
    )
    .unwrap_err();
    assert_eq!(err, "This source does not support search");

    // A saved search token does not authorize an unqueried import (and vice versa).
    let layout = paths(&root);
    let database = Database::open(&layout.database).unwrap();
    database
        .set_setting(
            &format!("source.search.{id}.{content}"),
            &json!({
                "token": "search-token",
                "plugin_id": ID,
                "plugin_version": "1.0.0",
                "request": {
                    "context": {"requested_at": chrono::Utc::now(), "random_seed": 0},
                    "config": {},
                    "query": "alpine",
                    "cursor": null,
                    "limit": 1
                },
                "page": {"items": [], "next_cursor": null}
            })
            .to_string(),
        )
        .unwrap();
    let unqueried_import = command(
        &root,
        json!({"command":"import","instance_id":id,"content_id":content,"preview_token":"search-token"}),
    )
    .unwrap_err();
    assert!(
        unqueried_import.contains("Preview this content"),
        "{unqueried_import}"
    );
}
