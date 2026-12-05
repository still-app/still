use image::ImageReader;
use serde_json::Value;
use std::path::Path;
use std::sync::{
    Mutex,
    atomic::{AtomicUsize, Ordering},
};
use uuid::Uuid;
use wallpaper_core::{PortablePaths, extract_palette};
use wallpaper_host_support::thumbnails;
use wallpaper_storage::Database;

const MAX_BACKFILL_BATCH: usize = 500;
const MAX_BACKFILL_WORKERS: usize = 2;

pub(super) fn palettes(database: &Database, limit: usize) -> Result<Value, String> {
    let batch = database
        .list_assets_missing_palette(limit.min(MAX_BACKFILL_BATCH))
        .map_err(|error| error.to_string())?;
    let processed = batch.len();
    let mut updated = 0usize;
    if !batch.is_empty() {
        let cursor = AtomicUsize::new(0);
        let workers = batch.len().min(MAX_BACKFILL_WORKERS);
        let extracted: Mutex<Vec<(Uuid, Option<Vec<String>>)>> =
            Mutex::new(Vec::with_capacity(batch.len()));
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| {
                    loop {
                        let index = cursor.fetch_add(1, Ordering::Relaxed);
                        let Some(asset) = batch.get(index) else {
                            break;
                        };
                        let palette = asset
                            .metadata
                            .get("thumbnail_path")
                            .and_then(Value::as_str)
                            .map(Path::new)
                            .filter(|thumb| thumb.is_file())
                            .and_then(extract_palette_from_path)
                            .or_else(|| {
                                asset
                                    .local_path
                                    .as_deref()
                                    .and_then(extract_palette_from_path)
                            });
                        extracted
                            .lock()
                            .expect("palette backfill results poisoned")
                            .push((asset.id, palette));
                    }
                });
            }
        });
        let results = extracted
            .into_inner()
            .expect("palette backfill results poisoned");
        database
            .with_transaction(|db| {
                for (id, palette) in &results {
                    let changed = db.set_asset_palette(*id, palette.as_deref())?;
                    if changed && palette.is_some() {
                        updated += 1;
                    }
                }
                Ok(())
            })
            .map_err(|error| error.to_string())?;
    }
    let remaining = database
        .count_assets_missing_palette()
        .map_err(|error| error.to_string())?;
    Ok(serde_json::json!({
        "processed": processed,
        "updated": updated,
        "remaining": remaining,
    }))
}

pub(super) fn thumbnails(
    paths: &PortablePaths,
    database: &Database,
    limit: usize,
) -> Result<Value, String> {
    let candidates: Vec<_> = database
        .list_assets()
        .map_err(|error| error.to_string())?
        .into_iter()
        .filter(|asset| {
            asset.deleted_at.is_none()
                && asset
                    .metadata
                    .get("thumbnail_unavailable")
                    .and_then(Value::as_bool)
                    != Some(true)
                && !thumbnails::has_valid_thumbnail(asset)
                && asset.local_path.as_deref().is_some_and(Path::is_file)
        })
        .collect();
    let total_candidates = candidates.len();
    let batch_limit = limit.clamp(1, 32);
    let batch: Vec<_> = candidates.into_iter().take(batch_limit).collect();
    let processed = batch.len();
    let remaining = total_candidates.saturating_sub(processed);
    let mut updated = 0usize;
    if !batch.is_empty() {
        let cursor = AtomicUsize::new(0);
        let workers = batch.len().min(MAX_BACKFILL_WORKERS);
        let results: Mutex<Vec<wallpaper_core::Asset>> =
            Mutex::new(Vec::with_capacity(batch.len()));
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| {
                    loop {
                        let index = cursor.fetch_add(1, Ordering::Relaxed);
                        let Some(mut asset) = batch.get(index).cloned() else {
                            break;
                        };
                        let Some(local_path) = asset.local_path.clone() else {
                            continue;
                        };
                        let key = asset
                            .content_hash
                            .as_deref()
                            .map(str::to_owned)
                            .unwrap_or_else(|| asset.id.to_string());
                        let need_palette = !asset.metadata.contains_key("palette");
                        let (thumb, palette) = thumbnails::ensure_thumbnail_and_palette(
                            &paths.thumbnail_cache,
                            &local_path,
                            &key,
                            extract_palette,
                            need_palette,
                        );
                        if let Some(thumb) = thumb {
                            asset.metadata.insert(
                                "thumbnail_path".into(),
                                serde_json::json!(thumb.to_string_lossy().to_string()),
                            );
                            asset.metadata.remove("thumbnail_unavailable");
                            if let Some(palette) = palette {
                                asset
                                    .metadata
                                    .insert("palette".into(), serde_json::json!(palette));
                            }
                        } else {
                            asset
                                .metadata
                                .insert("thumbnail_unavailable".into(), Value::Bool(true));
                        }
                        results
                            .lock()
                            .expect("thumbnail backfill results poisoned")
                            .push(asset);
                    }
                });
            }
        });
        let updated_assets = results
            .into_inner()
            .expect("thumbnail backfill results poisoned");
        database
            .with_transaction(|db| {
                for asset in &updated_assets {
                    db.upsert_asset(asset)?;
                }
                Ok(())
            })
            .map_err(|error| error.to_string())?;
        updated = updated_assets
            .iter()
            .filter(|asset| {
                asset
                    .metadata
                    .get("thumbnail_unavailable")
                    .and_then(Value::as_bool)
                    != Some(true)
            })
            .count();
    }
    Ok(serde_json::json!({
        "processed": processed,
        "updated": updated,
        "remaining": remaining,
    }))
}

fn extract_palette_from_path(path: &Path) -> Option<Vec<String>> {
    let decoded = ImageReader::open(path)
        .ok()?
        .with_guessed_format()
        .ok()?
        .decode()
        .ok()?;
    let palette = extract_palette(&decoded);
    (!palette.is_empty()).then_some(palette)
}
