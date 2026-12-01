//! Library text editing is a host concern. It does not invoke a utility plugin
//! or accept caller-supplied physical image attributes.

use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::Value;
use uuid::Uuid;
use wallpaper_storage::{Database, LibraryMetadataPatch};

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Command {
    List,
    Read {
        asset_id: Uuid,
        path: Option<PathBuf>,
    },
    Save {
        asset_id: Uuid,
        path: Option<PathBuf>,
        expected_revision: String,
        patch: LibraryMetadataPatch,
    },
    Clear {
        asset_id: Uuid,
        path: Option<PathBuf>,
        expected_revision: String,
    },
}

fn ensure_asset(database: &Database, id: Uuid, path: Option<&Path>) -> Result<(), String> {
    if database
        .asset(id)
        .map_err(|error| error.to_string())?
        .is_some()
    {
        return Ok(());
    }
    let path = path
        .filter(|path| path.is_absolute() && path.is_file())
        .ok_or("A local file is required to register this library image")?;
    let asset = wallpaper_core::scan_path(path)
        .map_err(|error| error.to_string())?
        .into_iter()
        .find(|item| item.asset.id == id)
        .ok_or("The file no longer matches this image; refresh the library before editing")?;
    database
        .upsert_asset(&asset.asset)
        .map_err(|error| error.to_string())
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    let database = super::open_database(root)?;
    let result = match command {
        Command::List => {
            return serde_json::to_value(
                database
                    .library_metadata_documents()
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string());
        }
        Command::Read { asset_id, path } => {
            ensure_asset(&database, asset_id, path.as_deref())?;
            database.library_metadata(asset_id)
        }
        Command::Save {
            asset_id,
            path,
            expected_revision,
            patch,
        } => {
            ensure_asset(&database, asset_id, path.as_deref())?;
            database.save_library_metadata(asset_id, &expected_revision, &patch)
        }
        Command::Clear {
            asset_id,
            path,
            expected_revision,
        } => {
            ensure_asset(&database, asset_id, path.as_deref())?;
            database.clear_library_metadata(asset_id, &expected_revision)
        }
    }
    .map_err(|error| error.to_string())?;
    serde_json::to_value(result).map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use sha2::{Digest, Sha256};

    #[test]
    fn real_local_image_is_registered_then_text_edited_without_changing_bytes() {
        let root = tempfile::tempdir().unwrap();
        let image = root.path().join("real-local.png");
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../apps/wallpaper-flutter/test/fixtures/images/iceland-coast.png");
        std::fs::copy(fixture, &image).unwrap();
        let before = Sha256::digest(std::fs::read(&image).unwrap());
        let id = wallpaper_core::scan_path(&image).unwrap()[0].asset.id;
        let read = execute(
            root.path().into(),
            Command::Read {
                asset_id: id,
                path: Some(image.clone()),
            },
        )
        .unwrap();
        let request = serde_json::from_value(json!({"command":"save","asset_id":id,
            "expected_revision":read["revision"],"patch":{"title":"My coast","description":"Personal description"}})).unwrap();
        let saved = execute(root.path().into(), request).unwrap();
        assert_eq!(saved["asset"]["title"], "My coast");
        assert_eq!(saved["original"]["title"], "real-local");
        assert_eq!(before, Sha256::digest(std::fs::read(&image).unwrap()));
        let reread = execute(
            root.path().into(),
            Command::Read {
                asset_id: id,
                path: None,
            },
        )
        .unwrap();
        assert_eq!(reread["asset"]["description"], "Personal description");
        assert!(
            serde_json::from_value::<Command>(json!({"command":"save","asset_id":id,
            "expected_revision":reread["revision"],"patch":{"width":"10000"}}))
            .is_err()
        );
        let cleared = execute(
            root.path().into(),
            Command::Clear {
                asset_id: id,
                path: None,
                expected_revision: reread["revision"].as_str().unwrap().into(),
            },
        )
        .unwrap();
        assert_eq!(cleared["asset"]["title"], "real-local");
        assert_eq!(cleared["asset"]["width"], read["asset"]["width"]);
    }

    #[test]
    fn public_request_accepts_the_shared_profile_and_rejects_physical_edits() {
        let root = tempfile::tempdir().unwrap();
        let request = serde_json::from_value::<crate::BridgeRequest>(json!({
            "operation":"library_metadata","root":root.path(),"command":"list"
        }))
        .unwrap();
        assert_eq!(crate::execute(request).unwrap(), json!([]));
        assert!(
            serde_json::from_value::<crate::BridgeRequest>(json!({
                "operation":"library_metadata","root":root.path(),"command":"save",
                "asset_id":Uuid::new_v4(),"expected_revision":"initial","patch":{"path":"other.png"}
            }))
            .is_err()
        );
    }
}
