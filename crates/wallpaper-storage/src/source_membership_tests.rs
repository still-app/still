use super::*;
use std::collections::BTreeMap;
use wallpaper_core::SourceInstance;

#[test]
fn membership_snapshot_keeps_all_live_instances_without_mutating_asset_provenance() {
    let database = Database::in_memory().unwrap();
    let directory = tempfile::tempdir().unwrap();
    let image = directory.path().join("shared.png");
    let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png");
    std::fs::copy(fixture, &image).unwrap();
    let asset = wallpaper_core::scan_path(&image).unwrap().remove(0).asset;
    database.upsert_asset(&asset).unwrap();
    for (id, enabled, deleted) in [
        ("local-a", true, false),
        ("local-b", false, false),
        ("removed", true, true),
    ] {
        database
            .upsert_source_instance(&SourceInstance {
                id: id.into(),
                plugin_id: "org.wallpaper.source.local".into(),
                name: id.into(),
                plugin_version: "0.1.0".into(),
                enabled,
                use_proxy: false,
                config_schema_version: 1,
                config: BTreeMap::new(),
                updated_at: Utc::now(),
                deleted_at: deleted.then(Utc::now),
            })
            .unwrap();
        database.link_source_asset(id, "shared", asset.id).unwrap();
        database
            .link_source_asset(id, "same-bytes", asset.id)
            .unwrap();
    }
    let memberships = database.source_memberships().unwrap();
    assert_eq!(
        memberships,
        vec![
            SourceMembership {
                asset_id: asset.id,
                source_instance_id: "local-a".into()
            },
            SourceMembership {
                asset_id: asset.id,
                source_instance_id: "local-b".into()
            },
        ]
    );
    assert_eq!(database.asset(asset.id).unwrap().unwrap(), asset);
    assert!(
        database
            .asset(asset.id)
            .unwrap()
            .unwrap()
            .source_plugin_id
            .is_none()
    );
    database
        .connection
        .execute(
            "UPDATE assets SET deleted_at = '2026-11-24T00:00:00Z' WHERE id = ?1",
            [asset.id.to_string()],
        )
        .unwrap();
    assert!(database.source_memberships().unwrap().is_empty());
}
