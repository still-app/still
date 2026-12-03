use super::{
    BridgeRequest, CoreSnapshot, ScanResult, backups, content_policy, enhancement, has_automation,
    image_processing, leases, library_metadata, load_existing_automation, local_tls_identity,
    open_database, plan_rules, plan_rules_in_database, plugin_ui, record_wallpaper_result, sources,
    story_translation, validate_rule, validate_setting_key, wallpaper_transactions, widgets,
};
use image::ImageReader;
use serde_json::Value;
use std::collections::HashSet;
use std::path::Path;
use std::sync::{
    Mutex,
    atomic::{AtomicUsize, Ordering},
};
use uuid::Uuid;
use wallpaper_core::{PortablePaths, extract_palette, scan_path_with_existing};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_storage::Database;

const MAX_BACKFILL_BATCH: usize = 500;
const MAX_BACKFILL_WORKERS: usize = 2;

pub(super) fn execute(request: BridgeRequest) -> Result<Value, String> {
    execute_with_lease(request, None)
}

pub(super) fn execute_with_lease(
    request: BridgeRequest,
    token: Option<&str>,
) -> Result<Value, String> {
    if let BridgeRequest::AcquireRootLease {
        root,
        mode,
        timeout_ms,
        expected_epoch,
    } = &request
    {
        return leases::acquire(root, *mode, *timeout_ms, expected_epoch.as_deref());
    }
    if let BridgeRequest::ReleaseRootLease { root, lease_token } = &request {
        return leases::release(root, lease_token);
    }
    let root = match &request {
        BridgeRequest::ValidateAutomation { .. } | BridgeRequest::ResolveStoragePaths { .. } => {
            None
        }
        BridgeRequest::AcquireRootLease { root, .. }
        | BridgeRequest::LocalTlsIdentity { root }
        | BridgeRequest::PrepareStorageProfile { root, .. }
        | BridgeRequest::ContentPolicy { root, .. }
        | BridgeRequest::StoryTranslation { root, .. }
        | BridgeRequest::WallpaperTransactions { root, .. }
        | BridgeRequest::PluginUi { root, .. }
        | BridgeRequest::Widgets { root, .. }
        | BridgeRequest::LibraryMetadata { root, .. }
        | BridgeRequest::ImageEnhancement { root, .. }
        | BridgeRequest::ReleaseRootLease { root, .. }
        | BridgeRequest::GetAutomation { root, .. }
        | BridgeRequest::SaveAutomation { root, .. }
        | BridgeRequest::RestoreAutomation { root, .. }
        | BridgeRequest::PreviewAutomation { root, .. }
        | BridgeRequest::RenderImage { root, .. }
        | BridgeRequest::Backup { root, .. }
        | BridgeRequest::Sources { root, .. }
        | BridgeRequest::Ping { root }
        | BridgeRequest::Snapshot { root, .. }
        | BridgeRequest::ListSourcePlugins { root }
        | BridgeRequest::ListRules { root }
        | BridgeRequest::PlanRules { root, .. }
        | BridgeRequest::RecordRuleResult { root, .. }
        | BridgeRequest::RecordWallpaperResult { root, .. }
        | BridgeRequest::ScanPath { root, .. }
        | BridgeRequest::HashFiles { root, .. }
        | BridgeRequest::SetFavorite { root, .. }
        | BridgeRequest::ImportFavorites { root, .. }
        | BridgeRequest::SetFavoriteByPath { root, .. }
        | BridgeRequest::SetAssetHidden { root, .. }
        | BridgeRequest::ClearHiddenAssets { root }
        | BridgeRequest::ImportHiddenAssets { root, .. }
        | BridgeRequest::BackfillPalettes { root, .. }
        | BridgeRequest::BackfillThumbnails { root, .. }
        | BridgeRequest::UpsertRule { root, .. }
        | BridgeRequest::RemoveRule { root, .. }
        | BridgeRequest::ClearHistory { root }
        | BridgeRequest::Checkpoint { root }
        | BridgeRequest::GetSetting { root, .. }
        | BridgeRequest::SetSetting { root, .. } => Some(root),
    };
    let _lease = root
        .map(|root| {
            leases::enter(
                root,
                token,
                matches!(&request, BridgeRequest::PreviewAutomation { .. }),
                if matches!(
                    &request,
                    BridgeRequest::Backup { .. } | BridgeRequest::PrepareStorageProfile { .. }
                ) {
                    wallpaper_core::root_lease::LeaseMode::Exclusive
                } else {
                    wallpaper_core::root_lease::LeaseMode::Shared
                },
            )
        })
        .transpose()?;
    execute_unlocked(request)
}

fn execute_unlocked(request: BridgeRequest) -> Result<Value, String> {
    match request {
        BridgeRequest::HashFiles { paths, .. } => super::file_hashes::execute(paths),
        BridgeRequest::LocalTlsIdentity { root } => local_tls_identity::execute(root),
        BridgeRequest::ResolveStoragePaths { request } => {
            match wallpaper_core::storage_layout::resolve_storage(request) {
                Ok(resolution) => {
                    serde_json::to_value(resolution).map_err(|error| error.to_string())
                }
                Err(wallpaper_core::storage_layout::StorageLayoutError::Conflict {
                    preferred,
                    legacy,
                    reason,
                }) => Ok(
                    serde_json::json!({"conflict":{"preferredRoot":preferred,"legacyRoot":legacy,"reason":reason}}),
                ),
                Err(error) => Err(error.to_string()),
            }
        }
        BridgeRequest::PrepareStorageProfile { root, layout } => {
            if root != layout.root {
                return Err("Storage layout belongs to another data anchor".into());
            }
            layout.prepare().map_err(|error| error.to_string())?;
            Ok(Value::Null)
        }
        BridgeRequest::ContentPolicy { root, command } => content_policy::execute(root, command),
        BridgeRequest::StoryTranslation { root, command } => {
            story_translation::execute(root, command)
        }
        BridgeRequest::WallpaperTransactions { root, command } => {
            wallpaper_transactions::execute(root, command)
        }
        BridgeRequest::PluginUi { root, command } => plugin_ui::execute(root, command),
        BridgeRequest::Widgets { root, command } => widgets::execute(root, *command),
        BridgeRequest::LibraryMetadata { root, command } => {
            library_metadata::execute(root, command)
        }
        BridgeRequest::AcquireRootLease { .. } | BridgeRequest::ReleaseRootLease { .. } => {
            unreachable!("handled before ordinary root acquisition")
        }
        BridgeRequest::GetAutomation { root, legacy } => {
            let database = open_database(root.clone())?;
            serde_json::to_value(
                database
                    .load_automation(
                        &PortablePaths::open_root(&root)
                            .map_err(|error| error.to_string())?
                            .automation,
                        legacy,
                    )
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string())
        }
        BridgeRequest::SaveAutomation {
            root,
            config,
            expected_revision,
        } => {
            let database = open_database(root.clone())?;
            serde_json::to_value(
                database
                    .save_automation(
                        &PortablePaths::open_root(&root)
                            .map_err(|error| error.to_string())?
                            .automation,
                        config,
                        expected_revision.as_deref(),
                    )
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string())
        }
        BridgeRequest::RestoreAutomation {
            root,
            expected_revision,
        } => {
            let database = open_database(root.clone())?;
            serde_json::to_value(
                database
                    .restore_automation(
                        &PortablePaths::open_root(&root)
                            .map_err(|error| error.to_string())?
                            .automation,
                        expected_revision.as_deref(),
                    )
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string())
        }
        BridgeRequest::ValidateAutomation { config } => {
            config.validate().map_err(|error| error.to_string())?;
            Ok(serde_json::json!({"valid": true}))
        }
        BridgeRequest::PreviewAutomation {
            root,
            config,
            event,
            now,
            display_ids,
            force_rule_id,
        } => {
            config.validate().map_err(|error| error.to_string())?;
            if !root.is_absolute() {
                return Err("Portable root must be an absolute path".into());
            }
            let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
            let database = if paths.database.exists() {
                Database::open_read_only(&paths.database)
            } else {
                Database::in_memory()
            }
            .map_err(|error| error.to_string())?;
            plan_rules_in_database(
                &database,
                Some(&config),
                event,
                &now,
                &display_ids,
                force_rule_id,
            )
            .and_then(|plan| serde_json::to_value(plan).map_err(|error| error.to_string()))
        }
        BridgeRequest::ImageEnhancement {
            root,
            plugin_id,
            command,
        } => enhancement::execute(root, plugin_id, command),
        BridgeRequest::RenderImage {
            root,
            plugin_id,
            option,
            input,
            width,
            height,
            preview_max_edge,
        } => image_processing::render(
            root,
            plugin_id,
            option,
            input,
            width,
            height,
            preview_max_edge,
        ),
        BridgeRequest::Backup { root, command } => backups::execute(root, command),
        BridgeRequest::Sources { root, command } => sources::execute(root, command),
        BridgeRequest::Ping { root } => {
            open_database(root)?;
            Ok(serde_json::json!({ "apiVersion": 1 }))
        }
        BridgeRequest::Snapshot {
            root,
            history_limit,
        } => {
            let database = open_database(root)?;
            serde_json::to_value(CoreSnapshot {
                assets: database.list_assets().map_err(|error| error.to_string())?,
                hidden_asset_ids: database
                    .hidden_asset_ids()
                    .map_err(|error| error.to_string())?,
                favorites: database.favorites().map_err(|error| error.to_string())?,
                source_memberships: database
                    .source_memberships()
                    .map_err(|error| error.to_string())?,
                history: database
                    .history(history_limit.min(10_000))
                    .map_err(|error| error.to_string())?,
                rules: database.rules().map_err(|error| error.to_string())?,
            })
            .map_err(|error| error.to_string())
        }
        BridgeRequest::ListSourcePlugins { root } => {
            if !root.is_absolute() {
                return Err("Portable root must be an absolute path".into());
            }
            let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
            paths.ensure_layout().map_err(|error| error.to_string())?;
            let registry =
                PluginRegistry::discover(&paths.plugins).map_err(|error| error.to_string())?;
            let database = Database::open(&paths.database).map_err(|error| error.to_string())?;
            let mut plugins = registry
                .descriptors()
                .into_iter()
                .map(serde_json::to_value)
                .collect::<Result<Vec<_>, _>>()
                .map_err(|error| error.to_string())?;
            for descriptor in &mut plugins {
                let id = descriptor["manifest"]["id"]
                    .as_str()
                    .ok_or("Installed plugin has no identity")?;
                let enabled = sources::plugin_enabled(&database, id)?;
                descriptor["activation"] = serde_json::json!({ "enabled": enabled });
            }
            Ok(serde_json::json!({
                "plugins": plugins,
                "issues": registry.issues().iter().map(|issue| serde_json::json!({
                    "package": issue.package.file_name().unwrap_or_default().to_string_lossy(),
                    "error": issue.error,
                })).collect::<Vec<_>>(),
            }))
        }
        BridgeRequest::ListRules { root } => {
            let database = open_database(root.clone())?;
            load_existing_automation(&database, &root)?;
            serde_json::to_value(database.rules().map_err(|error| error.to_string())?)
                .map_err(|error| error.to_string())
        }
        BridgeRequest::PlanRules {
            root,
            event,
            now,
            display_ids,
            force_rule_id,
        } => plan_rules(root, event, &now, &display_ids, force_rule_id)
            .and_then(|value| serde_json::to_value(value).map_err(|error| error.to_string())),
        BridgeRequest::RecordRuleResult { root, result } => {
            record_wallpaper_result(root, result).map(|_| Value::Null)
        }
        BridgeRequest::RecordWallpaperResult { root, result } => {
            record_wallpaper_result(root, result).map(|id| serde_json::json!({"historyEventId":id}))
        }
        BridgeRequest::ScanPath {
            root,
            path,
            known_content_hashes,
        } => {
            let database = open_database(root)?;
            // The UI has already hashed files changed by directory notifications.
            // A differing hash invalidates the stat shortcut even when a writer
            // preserved the byte count and modification time.
            let known_content_hashes: std::collections::HashMap<_, _> = known_content_hashes
                .into_iter()
                .filter_map(|(path, hash)| {
                    path.canonicalize()
                        .ok()
                        .map(|path| (wallpaper_core::clean_windows_path(path), hash))
                })
                .collect();
            let discovered = scan_path_with_existing(&path, |canonical_path| {
                database
                    .asset_by_local_path(canonical_path)
                    .ok()
                    .flatten()
                    .filter(|asset| {
                        known_content_hashes
                            .get(canonical_path)
                            .is_none_or(|hash| asset.content_hash.as_ref() == Some(hash))
                    })
            })
            .map_err(|error| error.to_string())?;
            if discovered.iter().any(|item| !item.unchanged) {
                database
                    .with_transaction(|database| {
                        for item in discovered.iter().filter(|item| !item.unchanged) {
                            database.upsert_asset(&item.asset)?;
                        }
                        Ok(())
                    })
                    .map_err(|error| error.to_string())?;
            }
            serde_json::to_value(ScanResult {
                discovered: discovered.len(),
                asset_ids: discovered.into_iter().map(|item| item.asset.id).collect(),
            })
            .map_err(|error| error.to_string())
        }
        BridgeRequest::SetFavorite {
            root,
            asset_id,
            favorite,
        } => {
            let database = open_database(root)?;
            database
                .set_favorite(asset_id, favorite)
                .map_err(|error| error.to_string())?;
            Ok(Value::Null)
        }
        BridgeRequest::ImportFavorites { root, asset_ids } => {
            let database = open_database(root)?;
            database
                .with_transaction(|database| {
                    let existing: HashSet<_> = database
                        .favorites()?
                        .into_iter()
                        .map(|favorite| favorite.asset_id)
                        .collect();
                    for id in asset_ids {
                        if !existing.contains(&id) {
                            database.set_favorite(id, true)?;
                        }
                    }
                    Ok(())
                })
                .map_err(|error| error.to_string())?;
            serde_json::to_value(database.favorites().map_err(|error| error.to_string())?)
                .map_err(|error| error.to_string())
        }
        BridgeRequest::SetFavoriteByPath {
            root,
            path,
            favorite,
        } => {
            let database = open_database(root)?;
            let asset = database
                .asset_by_local_path(&path)
                .map_err(|error| error.to_string())?
                .ok_or_else(|| "Cannot favorite an unknown local asset".to_string())?;
            database
                .set_favorite(asset.id, favorite)
                .map_err(|error| error.to_string())?;
            Ok(Value::String(asset.id.to_string()))
        }
        BridgeRequest::SetAssetHidden {
            root,
            asset_id,
            hidden,
        } => {
            let updated = open_database(root)?
                .set_asset_hidden(asset_id, hidden)
                .map_err(|error| error.to_string())?;
            Ok(Value::Bool(updated))
        }
        BridgeRequest::ClearHiddenAssets { root } => {
            let removed = open_database(root)?
                .clear_hidden_assets()
                .map_err(|error| error.to_string())?;
            Ok(serde_json::json!({ "removed": removed }))
        }
        BridgeRequest::ImportHiddenAssets { root, asset_ids } => {
            let database = open_database(root)?;
            database
                .import_hidden_assets(&asset_ids)
                .map_err(|error| error.to_string())?;
            serde_json::to_value(
                database
                    .hidden_asset_ids()
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string())
        }
        BridgeRequest::BackfillPalettes { root, limit } => {
            let database = open_database(root)?;
            backfill_palettes(&database, limit)
        }
        BridgeRequest::BackfillThumbnails { root, limit } => {
            if !root.is_absolute() {
                return Err("Portable root must be an absolute path".into());
            }
            let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
            paths.ensure_layout().map_err(|error| error.to_string())?;
            let database = Database::open(&paths.database).map_err(|error| error.to_string())?;
            database
                .bind_portable_root(&paths.root)
                .map_err(|error| error.to_string())?;
            backfill_thumbnails(&paths, &database, limit)
        }
        BridgeRequest::UpsertRule { root, rule } => {
            validate_rule(&rule)?;
            let database = open_database(root.clone())?;
            if has_automation(&database, &root)? {
                database
                    .upsert_automation_rule(
                        &PortablePaths::open_root(&root)
                            .map_err(|error| error.to_string())?
                            .automation,
                        rule,
                    )
                    .map_err(|error| error.to_string())?;
            } else {
                database
                    .upsert_rule(&rule)
                    .map_err(|error| error.to_string())?;
            }
            Ok(Value::Null)
        }
        BridgeRequest::RemoveRule { root, rule_id } => {
            let database = open_database(root.clone())?;
            let removed = if has_automation(&database, &root)? {
                database.remove_automation_rule(
                    &PortablePaths::open_root(&root)
                        .map_err(|error| error.to_string())?
                        .automation,
                    rule_id,
                )
            } else {
                database.remove_rule(rule_id)
            }
            .map_err(|error| error.to_string())?;
            Ok(Value::Bool(removed))
        }
        BridgeRequest::ClearHistory { root } => {
            let removed = open_database(root)?
                .clear_history()
                .map_err(|error| error.to_string())?;
            Ok(serde_json::json!({ "removed": removed }))
        }
        BridgeRequest::Checkpoint { root } => {
            open_database(root)?
                .checkpoint()
                .map_err(|error| error.to_string())?;
            Ok(Value::Null)
        }
        BridgeRequest::GetSetting { root, key } => {
            validate_setting_key(&key)?;
            serde_json::to_value(
                open_database(root)?
                    .setting(&key)
                    .map_err(|error| error.to_string())?,
            )
            .map_err(|error| error.to_string())
        }
        BridgeRequest::SetSetting { root, key, value } => {
            validate_setting_key(&key)?;
            if value.len() > 64 * 1024 {
                return Err("Setting value exceeds 64 KiB".into());
            }
            open_database(root)?
                .set_setting(&key, &value)
                .map_err(|error| error.to_string())?;
            Ok(Value::Null)
        }
    }
}

fn backfill_palettes(database: &Database, limit: usize) -> Result<Value, String> {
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

fn backfill_thumbnails(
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
                && !super::thumbnails::has_valid_thumbnail(asset)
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
                        let (thumb, palette) = super::thumbnails::ensure_thumbnail_and_palette(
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

#[cfg(test)]
mod tests {
    use std::fs;

    use image::{ImageBuffer, Rgb};
    use serde_json::json;
    use tempfile::tempdir;

    use super::super::response_json;
    use super::*;

    fn call(payload: Value) -> Value {
        serde_json::from_str(&response_json(&payload.to_string())).unwrap()
    }

    #[test]
    fn scan_path_revalidates_known_content_when_size_and_mtime_are_preserved() {
        use image::ImageEncoder;
        use image::codecs::png::{CompressionType, FilterType, PngEncoder};
        use sha2::{Digest, Sha256};

        let dir = tempdir().unwrap();
        let path = dir.path().join("same-stat.png");
        let write_image = |color: [u8; 3]| {
            let mut bytes = Vec::new();
            PngEncoder::new_with_quality(
                &mut bytes,
                CompressionType::Uncompressed,
                FilterType::NoFilter,
            )
            .write_image(&color.repeat(4), 2, 2, image::ExtendedColorType::Rgb8)
            .unwrap();
            fs::write(&path, &bytes).unwrap();
            bytes
        };
        let original = write_image([220, 40, 10]);
        let scanned = call(json!({"operation":"scan_path", "root":dir.path(), "path":path}));
        assert_eq!(scanned["ok"], true, "{scanned}");
        let original_id = scanned["value"]["assetIds"][0].as_str().unwrap();
        assert_eq!(
            call(json!({"operation":"set_favorite", "root":dir.path(),
            "asset_id":original_id, "favorite":true}))["ok"],
            true
        );
        let stamp = fs::metadata(&path).unwrap().modified().unwrap();
        let replacement = write_image([25, 40, 230]);
        assert_eq!(replacement.len(), original.len());
        fs::File::options()
            .write(true)
            .open(&path)
            .unwrap()
            .set_times(fs::FileTimes::new().set_modified(stamp))
            .unwrap();
        let hash = format!("{:x}", Sha256::digest(&replacement));
        // Use an uncanonicalized input path, as the desktop client does.
        let input_path = dir.path().join(".").join("same-stat.png");
        let payload = json!({"operation":"scan_path", "root":dir.path(), "path":dir.path(),
            "known_content_hashes":{input_path.to_string_lossy().to_string():hash}});
        let updated = call(payload.clone());
        assert_eq!(updated["ok"], true, "{updated}");
        assert_ne!(updated["value"]["assetIds"][0], original_id);
        let database = open_database(dir.path().to_path_buf()).unwrap();
        let assets = database.list_assets().unwrap();
        assert_eq!(assets.len(), 1);
        assert_eq!(assets[0].content_hash.as_deref(), Some(hash.as_str()));
        assert_eq!(assets[0].metadata["palette"], json!(["#1928e6"]));
        assert!(
            database
                .asset(Uuid::parse_str(original_id).unwrap())
                .unwrap()
                .unwrap()
                .deleted_at
                .is_some()
        );
        assert_eq!(
            database.favorites().unwrap()[0].asset_id.to_string(),
            original_id
        );
        let updated_at = assets[0].updated_at;
        drop(database);
        // Matching known content still takes the fast path without rewriting rows.
        assert_eq!(call(payload)["ok"], true);
        let database = open_database(dir.path().to_path_buf()).unwrap();
        assert_eq!(database.list_assets().unwrap()[0].updated_at, updated_at);
    }

    #[test]
    fn hidden_asset_operations_sync_snapshot_and_block_automation_selection() {
        let dir = tempdir().unwrap();
        let img = dir.path().join("only.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([10, 20, 30]))
            .save(&img)
            .unwrap();

        let scanned = call(json!({
            "operation": "scan_path",
            "root": dir.path(),
            "path": img
        }));
        let asset_id = scanned["value"]["assetIds"][0].as_str().unwrap().to_owned();

        let rule_id = Uuid::new_v4();
        let upserted = call(json!({
            "operation": "upsert_rule",
            "root": dir.path(),
            "rule": {
                "id": rule_id,
                "name": "Startup",
                "enabled": true,
                "priority": 10,
                "target_display_ids": [],
                "triggers": [{"type": "on_startup"}],
                "sources": [{"type": "local_library"}],
                "selection_mode": "random",
                "avoid_recent_count": 0,
                "placement": "fill",
                "updated_at": "2026-08-05T09:30:00Z",
                "deleted_at": null
            }
        }));
        assert_eq!(upserted["ok"], true);

        let hidden = call(json!({
            "operation": "set_asset_hidden",
            "root": dir.path(),
            "asset_id": asset_id,
            "hidden": true
        }));
        assert_eq!(hidden["ok"], true);
        assert_eq!(hidden["value"], true);

        let snapshot = call(json!({
            "operation": "snapshot",
            "root": dir.path(),
            "history_limit": 10
        }));
        assert_eq!(snapshot["value"]["hiddenAssetIds"], json!([asset_id]));

        let plan = call(json!({
            "operation": "plan_rules",
            "root": dir.path(),
            "event": "startup",
            "now": "2026-08-05T18:00:00+08:00",
            "display_ids": ["main"]
        }));
        assert_eq!(plan["ok"], true);
        assert!(plan["value"]["actions"].as_array().unwrap().is_empty());

        let cleared = call(json!({
            "operation": "clear_hidden_assets",
            "root": dir.path()
        }));
        assert_eq!(cleared["value"]["removed"], 1);

        let imported = call(json!({
            "operation": "import_hidden_assets",
            "root": dir.path(),
            "asset_ids": [asset_id]
        }));
        assert_eq!(imported["ok"], true);
        assert_eq!(imported["value"], json!([asset_id]));
    }

    #[test]
    fn backfill_palettes_processes_bounded_batches_and_marks_corrupt_files_unavailable() {
        let dir = tempdir().unwrap();
        let valid_a = dir.path().join("a.png");
        let valid_b = dir.path().join("b.png");
        let corrupt = dir.path().join("corrupt.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([16, 64, 128]))
            .save(&valid_a)
            .unwrap();
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([200, 100, 50]))
            .save(&valid_b)
            .unwrap();
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([90, 90, 90]))
            .save(&corrupt)
            .unwrap();

        let scanned = call(json!({
            "operation": "scan_path",
            "root": dir.path(),
            "path": dir.path()
        }));
        assert_eq!(scanned["value"]["discovered"], 3);

        // Simulate legacy rows without palettes and corrupt the third file on disk.
        let database = open_database(dir.path().to_path_buf()).unwrap();
        for mut asset in database.list_assets().unwrap() {
            asset.metadata.remove("palette");
            database.upsert_asset(&asset).unwrap();
        }
        drop(database);
        fs::write(&corrupt, b"not-a-valid-png").unwrap();

        let first = call(json!({
            "operation": "backfill_palettes",
            "root": dir.path(),
            "limit": 2
        }));
        assert_eq!(first["ok"], true);
        assert_eq!(first["value"]["processed"], 2);
        assert_eq!(first["value"]["remaining"], 1);

        let second = call(json!({
            "operation": "backfill_palettes",
            "root": dir.path(),
            "limit": 10
        }));
        assert_eq!(second["ok"], true);
        assert_eq!(second["value"]["processed"], 1);
        assert_eq!(second["value"]["remaining"], 0);
        let total_updated = first["value"]["updated"].as_u64().unwrap()
            + second["value"]["updated"].as_u64().unwrap();
        assert_eq!(total_updated, 2);

        // Subsequent call does zero work — corrupt file never loops.
        let third = call(json!({
            "operation": "backfill_palettes",
            "root": dir.path(),
            "limit": 10
        }));
        assert_eq!(
            third["value"],
            json!({ "processed": 0, "updated": 0, "remaining": 0 })
        );
    }

    #[test]
    fn backfill_thumbnails_generates_bounded_jpegs_and_skips_corrupt_files() {
        let dir = tempdir().unwrap();
        let valid_wide = dir.path().join("wide.png");
        let valid_small = dir.path().join("small.png");
        let corrupt = dir.path().join("corrupt.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(1600, 1200, Rgb([20, 80, 140]))
            .save(&valid_wide)
            .unwrap();
        ImageBuffer::<Rgb<u8>, _>::from_pixel(64, 48, Rgb([210, 110, 40]))
            .save(&valid_small)
            .unwrap();
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([50, 50, 50]))
            .save(&corrupt)
            .unwrap();

        let scanned = call(json!({
            "operation": "scan_path",
            "root": dir.path(),
            "path": dir.path()
        }));
        assert_eq!(scanned["value"]["discovered"], 3);

        // Simulate source assets cached without thumbnails and corrupt the third file.
        let database = open_database(dir.path().to_path_buf()).unwrap();
        for mut asset in database.list_assets().unwrap() {
            asset.source_plugin_id = Some("org.wallpaper.source.test".into());
            asset.metadata.remove("thumbnail_path");
            database.upsert_asset(&asset).unwrap();
        }
        drop(database);
        fs::write(&corrupt, b"not-an-image").unwrap();

        let first = call(json!({
            "operation": "backfill_thumbnails",
            "root": dir.path(),
            "limit": 2
        }));
        assert_eq!(first["ok"], true);
        assert_eq!(first["value"]["processed"], 2);
        assert_eq!(first["value"]["remaining"], 1);

        let second = call(json!({
            "operation": "backfill_thumbnails",
            "root": dir.path(),
            "limit": 10
        }));
        assert_eq!(second["ok"], true);
        assert_eq!(second["value"]["processed"], 1);
        assert_eq!(second["value"]["remaining"], 0);
        let total_updated = first["value"]["updated"].as_u64().unwrap()
            + second["value"]["updated"].as_u64().unwrap();
        assert_eq!(total_updated, 2);

        let database = open_database(dir.path().to_path_buf()).unwrap();
        let assets = database.list_assets().unwrap();
        let expected_wide = fs::canonicalize(&valid_wide).unwrap();
        let wide_asset = assets
            .iter()
            .find(|a| {
                a.local_path
                    .as_deref()
                    .and_then(|path| fs::canonicalize(path).ok())
                    .as_deref()
                    == Some(expected_wide.as_path())
            })
            .unwrap();
        let thumb_path = std::path::PathBuf::from(
            wide_asset
                .metadata
                .get("thumbnail_path")
                .and_then(|v| v.as_str())
                .unwrap(),
        );
        assert!(thumb_path.is_file());
        let (tw, th) = image::image_dimensions(&thumb_path).unwrap();
        assert_eq!((tw, th), (1280, 960));

        // Subsequent call does zero work — valid rows already have thumbnails and corrupt is skipped.
        let third = call(json!({
            "operation": "backfill_thumbnails",
            "root": dir.path(),
            "limit": 10
        }));
        assert_eq!(
            third["value"],
            json!({ "processed": 0, "updated": 0, "remaining": 0 })
        );
    }

    #[test]
    fn backfill_thumbnails_also_generates_thumbnails_for_local_folder_assets() {
        let dir = tempdir().unwrap();
        let local_pic = dir.path().join("local-folder-pic.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(1600, 900, Rgb([90, 130, 170]))
            .save(&local_pic)
            .unwrap();
        let scanned = call(json!({
            "operation": "scan_path",
            "root": dir.path(),
            "path": dir.path()
        }));
        assert_eq!(scanned["value"]["discovered"], 1);

        let result = call(json!({
            "operation": "backfill_thumbnails",
            "root": dir.path(),
            "limit": 10
        }));
        assert_eq!(result["ok"], true);
        assert_eq!(result["value"]["processed"], 1);
        assert_eq!(result["value"]["updated"], 1);
        let database = open_database(dir.path().to_path_buf()).unwrap();
        let asset = database.list_assets().unwrap().pop().unwrap();
        assert!(asset.source_plugin_id.is_none());
        let thumb_path = std::path::PathBuf::from(
            asset
                .metadata
                .get("thumbnail_path")
                .and_then(|v| v.as_str())
                .unwrap(),
        );
        assert!(thumb_path.is_file());
        assert_eq!(image::image_dimensions(&thumb_path).unwrap(), (1280, 720));
    }
}
