use serde_json::Value;
use std::io::Read;
use std::path::Path;
use std::sync::{
    Mutex,
    atomic::{AtomicUsize, Ordering},
};
use uuid::Uuid;
use wallpaper_core::{PortablePaths, extract_palette};
use wallpaper_host_support::{image_limits, thumbnails};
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
    let batch_limit = limit.clamp(1, 32);
    let candidates: Vec<_> = database
        .list_assets_missing_thumbnails(batch_limit.saturating_mul(4))
        .map_err(|error| error.to_string())?
        .into_iter()
        .filter(|asset| {
            !thumbnails::has_valid_thumbnail(asset)
                && asset.local_path.as_deref().is_some_and(Path::is_file)
        })
        .take(batch_limit)
        .collect();
    let processed = candidates.len();
    let mut updated = 0usize;
    if !candidates.is_empty() {
        let cursor = AtomicUsize::new(0);
        let workers = candidates.len().min(MAX_BACKFILL_WORKERS);
        type ThumbnailBackfillOutcome = (Uuid, Option<String>, Option<Vec<String>>);
        let results: Mutex<Vec<ThumbnailBackfillOutcome>> =
            Mutex::new(Vec::with_capacity(candidates.len()));
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| {
                    loop {
                        let index = cursor.fetch_add(1, Ordering::Relaxed);
                        let Some(asset) = candidates.get(index) else {
                            break;
                        };
                        let Some(local_path) = asset.local_path.as_deref() else {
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
                            local_path,
                            &key,
                            extract_palette,
                            need_palette,
                        );
                        results
                            .lock()
                            .expect("thumbnail backfill results poisoned")
                            .push((
                                asset.id,
                                thumb.map(|p| p.to_string_lossy().to_string()),
                                palette,
                            ));
                    }
                });
            }
        });
        let outcome_rows = results
            .into_inner()
            .expect("thumbnail backfill results poisoned");
        database
            .with_transaction(|db| {
                for (id, thumb, palette) in &outcome_rows {
                    let changed = db.set_asset_thumbnail_and_palette(
                        *id,
                        thumb.as_deref(),
                        palette.as_deref(),
                    )?;
                    if changed && thumb.is_some() {
                        updated += 1;
                    }
                }
                Ok(())
            })
            .map_err(|error| error.to_string())?;
    }
    let remaining = database
        .count_assets_missing_thumbnails()
        .map_err(|error| error.to_string())?;
    Ok(serde_json::json!({
        "processed": processed,
        "updated": updated,
        "remaining": remaining,
    }))
}

fn extract_palette_from_path(path: &Path) -> Option<Vec<String>> {
    let file = std::fs::File::open(path).ok()?;
    let cap = image_limits::MAX_INPUT_BYTES;
    let mut bytes = Vec::new();
    file.take(cap.saturating_add(1))
        .read_to_end(&mut bytes)
        .ok()?;
    if (bytes.len() as u64) > cap {
        return None;
    }
    let decoded = image_limits::image_reader(&bytes).ok()?.decode().ok()?;
    let palette = extract_palette(&decoded);
    (!palette.is_empty()).then_some(palette)
}
