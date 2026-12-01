use super::*;
use chrono::Utc;
use wallpaper_core::{AssetKind, ContentRating};

fn source_asset() -> Asset {
    let now = Utc::now();
    Asset {
        id: Uuid::new_v4(),
        kind: AssetKind::Remote,
        content_hash: Some("physical hash".into()),
        local_path: Some("/image.jpg".into()),
        source_plugin_id: Some("community.source".into()),
        source_item_id: Some("item-1".into()),
        source_page_url: Some("https://example.com/photo".into()),
        title: Some("Source title".into()),
        description: Some("Source story".into()),
        width: 1920,
        height: 1080,
        mime_type: Some("image/jpeg".into()),
        tags: vec![],
        content_rating: ContentRating::Safe,
        attribution: Some(Attribution {
            author: Some("Photographer".into()),
            author_url: Some("https://example.com/artist".into()),
            license: Some("CC BY".into()),
            license_url: Some("https://example.com/license".into()),
            text: Some("Original credit".into()),
        }),
        metadata: BTreeMap::new(),
        created_at: now,
        updated_at: now,
        deleted_at: None,
        hidden_at: None,
    }
}

#[test]
fn editing_projects_text_without_modifying_source_or_physical_attributes() {
    let db = Database::in_memory().unwrap();
    let mut asset = source_asset();
    db.upsert_asset(&asset).unwrap();
    let saved = db
        .save_library_metadata(
            asset.id,
            "initial",
            &BTreeMap::from([
                (LibraryMetadataField::Title, Some("Personal title".into())),
                (LibraryMetadataField::Description, Some(String::new())),
                (LibraryMetadataField::Author, Some("Personal credit".into())),
            ]),
        )
        .unwrap();
    assert_eq!(saved.asset.title.as_deref(), Some("Personal title"));
    assert_eq!(saved.asset.description.as_deref(), Some(""));
    assert_eq!(db.asset(asset.id).unwrap().unwrap(), asset);
    assert_eq!(saved.asset.width, asset.width);
    assert_eq!(saved.asset.content_hash, asset.content_hash);
    assert_eq!(
        saved.asset.attribution.unwrap().author_url,
        asset.attribution.as_ref().unwrap().author_url
    );
    // Source refresh updates the retained original while personal edits remain.
    asset.title = Some("Updated source title".into());
    asset.description = Some("Updated source story".into());
    db.upsert_asset(&asset).unwrap();
    let loaded = db.library_metadata(asset.id).unwrap();
    assert_eq!(
        loaded.original.title.as_deref(),
        Some("Updated source title")
    );
    assert_eq!(loaded.asset.title.as_deref(), Some("Personal title"));
    let cleared = db
        .clear_library_metadata(asset.id, &loaded.revision)
        .unwrap();
    assert_eq!(cleared.asset, asset);
    assert!(cleared.overrides.is_empty());
    assert_ne!(cleared.revision, "initial");
}

#[test]
fn metadata_is_durable_conflict_checked_and_kept_in_database_backups() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("library.db");
    let asset = source_asset();
    let db = Database::open(&path).unwrap();
    db.upsert_asset(&asset).unwrap();
    let saved = db
        .save_library_metadata(
            asset.id,
            "initial",
            &BTreeMap::from([(
                LibraryMetadataField::License,
                Some("Personal license note".into()),
            )]),
        )
        .unwrap();
    assert!(
        db.clear_library_metadata(asset.id, "initial")
            .unwrap_err()
            .to_string()
            .contains("metadata_conflict:")
    );
    let snapshot = directory.path().join("snapshot.db");
    db.export_backup(&snapshot, false).unwrap();
    drop(db);
    for location in [&path, &snapshot] {
        let reopened = Database::open(location).unwrap();
        let document = reopened.library_metadata(asset.id).unwrap();
        assert_eq!(document.revision, saved.revision);
        assert_eq!(
            document.asset.attribution.unwrap().license.as_deref(),
            Some("Personal license note")
        );
        assert_eq!(reopened.library_metadata_documents().unwrap().len(), 1);
    }
}

#[test]
fn invalid_or_physical_fields_have_no_write_path_and_patch_reset_is_precise() {
    assert!(serde_json::from_str::<LibraryMetadataPatch>(r#"{"width":"4000"}"#).is_err());
    let db = Database::in_memory().unwrap();
    let asset = source_asset();
    db.upsert_asset(&asset).unwrap();
    assert!(
        db.save_library_metadata(
            asset.id,
            "initial",
            &BTreeMap::from([(
                LibraryMetadataField::SourceUri,
                Some("javascript:alert(1)".into())
            )])
        )
        .is_err()
    );
    assert_eq!(db.library_metadata(asset.id).unwrap().revision, "initial");
    let saved = db
        .save_library_metadata(
            asset.id,
            "initial",
            &BTreeMap::from([
                (LibraryMetadataField::Title, Some("Personal".into())),
                (LibraryMetadataField::Author, Some(String::new())),
            ]),
        )
        .unwrap();
    let reset = db
        .save_library_metadata(
            asset.id,
            &saved.revision,
            &BTreeMap::from([(LibraryMetadataField::Title, None)]),
        )
        .unwrap();
    assert_eq!(reset.asset.title, asset.title);
    assert_eq!(reset.asset.attribution.unwrap().author.as_deref(), Some(""));
}

#[test]
fn remote_catalog_entries_must_be_materialized_before_metadata_can_be_edited() {
    let db = Database::in_memory().unwrap();
    let mut asset = source_asset();
    asset.local_path = None;
    db.upsert_asset(&asset).unwrap();
    assert!(db.library_metadata(asset.id).is_err());
    assert!(
        db.save_library_metadata(asset.id, "initial", &BTreeMap::new())
            .is_err()
    );
    assert!(db.library_metadata_documents().unwrap().is_empty());
}
