use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

use super::commands::PeerImportedAssetInput;
use super::credentials::DatabaseSecrets;
use super::download_cache;
use super::validation::{message, safe_component, validate_preview_identity};
use super::{Command, SourceContext};
use chrono::Utc;
use image::{ImageFormat, ImageReader};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::{BufReader, Read};
use std::path::Path;
use url::Url;
use uuid::Uuid;
use wallpaper_core::{Asset, AssetKind, Attribution, ContentRating, scan_path_with_existing};
use wallpaper_plugin_sdk::{
    SourceExecutionContext, SourceRequest, WallpaperItem, WallpaperPage, WallpaperVariant,
};
use wallpaper_source_host::{
    DownloadQuality, HostError, HttpTransport, ImportOptions, SourceHost, SourceOperation,
    UreqTransport,
};

#[derive(Clone, Copy)]
enum PreviewPurpose {
    Library,
    LibrarySearch,
    Diagnostic,
}
impl PreviewPurpose {
    fn diagnostic(self) -> bool {
        matches!(self, Self::Diagnostic)
    }
    fn key(self, instance: &str, content: &str) -> String {
        let kind = match self {
            Self::Library => "preview",
            Self::LibrarySearch => "search",
            Self::Diagnostic => "diagnostic",
        };
        format!("source.{kind}.{instance}.{content}")
    }
}

#[derive(Clone, Copy, Default)]
pub(super) struct ImportFilter {
    pub(super) landscape_only: bool,
    pub(super) min_width: Option<u32>,
    pub(super) min_height: Option<u32>,
}

fn dimensions_match_filter(width: u32, height: u32, filter: ImportFilter) -> bool {
    if filter.landscape_only && width <= height {
        return false;
    }
    if filter.min_width.is_some_and(|mw| mw > 0 && width < mw) {
        return false;
    }
    if filter.min_height.is_some_and(|mh| mh > 0 && height < mh) {
        return false;
    }
    true
}

pub(super) fn item_matches_import_filter(
    item: &wallpaper_plugin_sdk::WallpaperItem,
    max_bytes: u64,
    quality: DownloadQuality,
    filter: ImportFilter,
) -> bool {
    if quality == DownloadQuality::Preview {
        if let Some(original) = wallpaper_source_host::choose_variant(
            &item.variants,
            max_bytes,
            DownloadQuality::Original,
        ) && let (Some(w), Some(h)) = (original.width, original.height)
            && w > 0
            && h > 0
        {
            return dimensions_match_filter(w, h, filter);
        }
        if filter.landscape_only
            && let Some(preview) =
                wallpaper_source_host::choose_variant(&item.variants, max_bytes, quality)
            && let (Some(pw), Some(ph)) = (preview.width, preview.height)
            && pw > 0
            && ph > 0
            && pw <= ph
        {
            return false;
        }
        return true;
    }
    if let Some(variant) = wallpaper_source_host::choose_variant(&item.variants, max_bytes, quality)
        && let (Some(w), Some(h)) = (variant.width, variant.height)
        && w > 0
        && h > 0
    {
        return dimensions_match_filter(w, h, filter);
    }
    true
}

pub(super) fn asset_matches_import_filter(
    asset: &Asset,
    quality: DownloadQuality,
    filter: ImportFilter,
) -> bool {
    if quality == DownloadQuality::Preview
        && asset
            .metadata
            .get("download.is_preview")
            .and_then(|value| value.as_bool())
            == Some(true)
    {
        if filter.landscape_only && asset.width <= asset.height {
            return false;
        }
        if let Some(orig) = asset.metadata.get("download.original")
            && let (Some(orig_w), Some(orig_h)) = (
                orig.get("width")
                    .and_then(|v| v.as_u64())
                    .and_then(|w| u32::try_from(w).ok()),
                orig.get("height")
                    .and_then(|v| v.as_u64())
                    .and_then(|h| u32::try_from(h).ok()),
            )
            && orig_w > 0
            && orig_h > 0
        {
            return dimensions_match_filter(orig_w, orig_h, filter);
        }
        return true;
    }
    dimensions_match_filter(asset.width, asset.height, filter)
}

fn cleanup_unreferenced_import(database: &wallpaper_storage::Database, asset: &Asset) {
    let hash_referenced = asset.content_hash.as_deref().is_some_and(|hash| {
        database
            .asset_by_content_hash(hash)
            .ok()
            .flatten()
            .is_some()
    });
    if hash_referenced {
        return;
    }
    if let Some(local_path) = asset.local_path.as_deref()
        && database
            .asset_by_local_path(local_path)
            .ok()
            .flatten()
            .is_none()
    {
        let _ = fs::remove_file(local_path);
    }
    if let Some(thumb) = asset.metadata.get("thumbnail_path").and_then(Value::as_str) {
        let _ = fs::remove_file(thumb);
    }
}

enum FetchKind {
    Preview(PreviewPurpose),
    Import {
        purpose: PreviewPurpose,
        token: String,
        quality: DownloadQuality,
        filter: ImportFilter,
        offset: Option<usize>,
        batch_size: Option<usize>,
    },
}

pub(super) fn slice_wallpaper_page(
    page: &WallpaperPage,
    offset: Option<usize>,
    batch_size: Option<usize>,
) -> WallpaperPage {
    let start = offset.unwrap_or(0).min(page.items.len());
    let end = batch_size
        .map(|limit| start.saturating_add(limit).min(page.items.len()))
        .unwrap_or(page.items.len());
    WallpaperPage {
        items: page.items[start..end].to_vec(),
        next_cursor: page.next_cursor.clone(),
    }
}

impl SourceContext {
    pub(super) fn execute_source(&self, command: Command) -> Result<Value, String> {
        match command {
            Command::AddFolder { instance_id, path } => {
                let instance = self.instance(&instance_id)?;
                if !instance.enabled {
                    return Err("Source is disabled".into());
                }
                if !self
                    .admitted_plugin(&instance.plugin_id, false)?
                    .capabilities()
                    .local_folders
                {
                    return Err("This source does not support local folders".into());
                }
                if !path.is_absolute() || !path.is_dir() {
                    return Err("Choose an existing absolute folder path".into());
                }
                let discovered = scan_path_with_existing(&path, |canonical_path| {
                    self.database
                        .asset_by_local_path(canonical_path)
                        .ok()
                        .flatten()
                })
                .map_err(message)?;
                self.database
                    .with_transaction(|database| {
                        database.add_local_source_folder(&instance_id, &path)?;
                        for item in &discovered {
                            if !item.unchanged {
                                database.upsert_asset(&item.asset)?;
                            }
                            database.link_source_asset(
                                &instance_id,
                                &item.asset.id.to_string(),
                                item.asset.id,
                            )?;
                        }
                        Ok(())
                    })
                    .map_err(message)?;
                Ok(json!({"indexed": discovered.len()}))
            }
            Command::RemoveFolder { instance_id, path } => {
                self.instance(&instance_id)?;
                let folder = self
                    .database
                    .local_source_folders(&instance_id)
                    .map_err(message)?
                    .into_iter()
                    .find(|folder| folder.path == path)
                    .ok_or("Folder is not linked to this source")?;
                self.database
                    .remove_local_source_folder(&instance_id, folder.id)
                    .map_err(message)?;
                Ok(Value::Null)
            }
            Command::Preview {
                instance_id,
                content_id,
                cursor,
                limit,
                query,
            } => {
                let query = query.map(|v| v.trim().to_owned()).filter(|v| !v.is_empty());
                let purpose = if query.is_some() {
                    PreviewPurpose::LibrarySearch
                } else {
                    PreviewPurpose::Library
                };
                self.fetch(
                    &instance_id,
                    &content_id,
                    cursor,
                    limit,
                    query,
                    FetchKind::Preview(purpose),
                )
            }
            Command::DiagnosticPreview {
                instance_id,
                content_id,
                cursor,
                limit,
            } => self.fetch(
                &instance_id,
                &content_id,
                cursor,
                limit,
                None,
                FetchKind::Preview(PreviewPurpose::Diagnostic),
            ),
            Command::Import {
                instance_id,
                content_id,
                preview_token,
                quality,
                query,
                landscape_only,
                min_width,
                min_height,
                offset,
                batch_size,
            } => {
                let query = query.map(|v| v.trim().to_owned()).filter(|v| !v.is_empty());
                let purpose = if query.is_some() {
                    PreviewPurpose::LibrarySearch
                } else {
                    PreviewPurpose::Library
                };
                self.fetch(
                    &instance_id,
                    &content_id,
                    None,
                    None,
                    query,
                    FetchKind::Import {
                        purpose,
                        token: preview_token,
                        quality,
                        filter: ImportFilter {
                            landscape_only,
                            min_width,
                            min_height,
                        },
                        offset,
                        batch_size,
                    },
                )
            }
            Command::PreviewImage {
                instance_id,
                content_id,
                preview_token,
                item_id,
                quality,
            } => self.preview_image(
                instance_id,
                content_id,
                preview_token,
                item_id,
                quality,
                PreviewPurpose::Library,
            ),
            Command::DiagnosticPreviewImage {
                instance_id,
                content_id,
                preview_token,
                item_id,
                quality,
            } => self.preview_image(
                instance_id,
                content_id,
                preview_token,
                item_id,
                quality,
                PreviewPurpose::Diagnostic,
            ),
            Command::EnsureOriginalAsset { asset_id } => self.ensure_original_asset(asset_id),
            Command::ResolveAssetMetadata { asset_id } => self.resolve_asset_metadata(asset_id),
            Command::UpgradeLowResAssets {
                retire_unupgradable,
            } => self.upgrade_low_res_assets(retire_unupgradable),
            Command::ImportPeerSourceAssets { items } => self.import_peer_source_assets(items),
            _ => unreachable!("only execution commands are routed here"),
        }
    }

    fn preview_image(
        &self,
        instance_id: String,
        content_id: String,
        preview_token: String,
        item_id: String,
        quality: DownloadQuality,
        purpose: PreviewPurpose,
    ) -> Result<Value, String> {
        let instance = self.instance(&instance_id)?;
        if !instance.enabled || !safe_component(&instance_id) {
            return Err("Source is disabled or invalid".into());
        }
        let content = self
            .database
            .source_contents(&instance_id)
            .map_err(message)?
            .into_iter()
            .find(|content| content.id == content_id && content.enabled)
            .ok_or("Source content is disabled or missing")?;
        let plugin = self.admitted_plugin(&instance.plugin_id, purpose.diagnostic())?;
        let saved = self
            .database
            .setting(&purpose.key(&instance_id, &content_id))
            .map_err(message)?
            .ok_or("Check this source before requesting an image")?;
        let saved: Value = serde_json::from_str(&saved).map_err(message)?;
        validate_preview_identity(&saved, &preview_token, plugin.as_ref())?;
        let request: SourceRequest =
            serde_json::from_value(saved["request"].clone()).map_err(message)?;
        let mut config = instance.config;
        config.extend(content.config);
        if config != request.config
            || Utc::now()
                .signed_duration_since(request.context.requested_at)
                .num_minutes()
                > 30
        {
            return Err("Configuration changed or preview expired".into());
        }
        let page: WallpaperPage = serde_json::from_value(saved["page"].clone()).map_err(message)?;
        let item = page
            .items
            .iter()
            .find(|item| item.id == item_id)
            .ok_or("Preview image no longer exists")?;
        let host = SourceHost::new(
            UreqTransport,
            DatabaseSecrets {
                path: self.paths.database.clone(),
                instance_id: instance_id.clone(),
            },
        );
        let mut options = ImportOptions::new(
            self.paths
                .temporary
                .join("source-previews")
                .join(instance_id),
        );
        options.quality = quality;
        let asset = host
            .preview_item_with_proxy(
                plugin.as_ref(),
                &config,
                item,
                &options,
                self.proxy(instance.use_proxy)?.as_ref(),
            )
            .map_err(message)?;
        Ok(json!({"path": asset.local_path}))
    }

    fn fetch(
        &self,
        instance_id: &str,
        content_id: &str,
        cursor: Option<String>,
        limit: Option<u16>,
        query: Option<String>,
        kind: FetchKind,
    ) -> Result<Value, String> {
        let (purpose, preview_token, quality, filter, offset, batch_size) = match kind {
            FetchKind::Preview(purpose) => (
                purpose,
                None,
                DownloadQuality::Original,
                ImportFilter::default(),
                None,
                None,
            ),
            FetchKind::Import {
                purpose,
                token,
                quality,
                filter,
                offset,
                batch_size,
            } => (purpose, Some(token), quality, filter, offset, batch_size),
        };
        let instance = self.instance(instance_id)?;
        let content = self
            .database
            .source_contents(instance_id)
            .map_err(message)?
            .into_iter()
            .find(|content| content.id == content_id)
            .ok_or("Source content no longer exists")?;
        if !instance.enabled || !content.enabled {
            return Err("Source or content is disabled".into());
        }
        if !safe_component(instance_id) {
            return Err("Invalid source identity".into());
        }
        let plugin = self.admitted_plugin(&instance.plugin_id, purpose.diagnostic())?;
        if plugin.capabilities().local_folders {
            return Err("Add a folder to index this source".into());
        }
        if instance.config_schema_version != plugin.config_schema().version {
            return Err("Source configuration requires migration before use".into());
        }
        let mut config = instance.config.clone();
        config.extend(content.config);
        let now = Utc::now();
        let mut request = SourceRequest {
            context: SourceExecutionContext {
                requested_at: now,
                random_seed: now.timestamp_nanos_opt().unwrap_or_default() as u64,
            },
            config,
            query,
            cursor,
            limit: limit.unwrap_or(12).clamp(1, 50),
        };
        let capabilities = plugin.capabilities();
        let operation = if request.query.is_some() {
            if !capabilities.search {
                return Err("This source does not support search".into());
            }
            SourceOperation::Search
        } else if capabilities.list {
            SourceOperation::List
        } else if capabilities.search {
            SourceOperation::Search
        } else if capabilities.random {
            SourceOperation::Random
        } else {
            return Err("Source has no discovery operation".into());
        };
        let proxy = self.proxy(instance.use_proxy)?;
        let host = SourceHost::new(
            UreqTransport,
            DatabaseSecrets {
                path: self.paths.database.clone(),
                instance_id: instance_id.to_owned(),
            },
        );
        self.prepare_authorization(
            &instance,
            plugin.as_ref(),
            &mut request.config,
            &host,
            proxy.as_ref(),
        )?;
        plugin.validate_config(&request.config).map_err(message)?;
        let preview_key = purpose.key(instance_id, content_id);
        let page = if let Some(token) = preview_token {
            let saved = self
                .database
                .setting(&preview_key)
                .map_err(message)?
                .ok_or("Preview this content before importing")?;
            let saved: Value = serde_json::from_str(&saved).map_err(message)?;
            validate_preview_identity(&saved, &token, plugin.as_ref())?;
            let previous: SourceRequest =
                serde_json::from_value(saved["request"].clone()).map_err(message)?;
            if previous.config != request.config
                || Utc::now()
                    .signed_duration_since(previous.context.requested_at)
                    .num_minutes()
                    > 30
            {
                return Err("Configuration changed or preview expired; refresh the content".into());
            }
            request = previous;
            serde_json::from_value::<WallpaperPage>(saved["page"].clone()).map_err(message)?
        } else {
            let page = host
                .discover_with_proxy(plugin.as_ref(), operation, &request, proxy.as_ref())
                .map_err(message)?;
            let token = Uuid::new_v4().to_string();
            let manifest = plugin.manifest();
            self.database
                .set_setting(
                    &preview_key,
                    &serde_json::to_string(&json!({"token":token,"request":request,"page":page,"plugin_id":manifest.id,"plugin_version":manifest.version}))
                        .map_err(message)?,
                )
                .map_err(message)?;
            return Ok(
                json!({"items":page.items,"next_cursor":page.next_cursor,"preview_token":token}),
            );
        };
        let sliced_page;
        let page_ref = if offset.is_some() || batch_size.is_some() {
            sliced_page = slice_wallpaper_page(&page, offset, batch_size);
            &sliced_page
        } else {
            &page
        };
        self.import_page_with_transport(
            plugin.as_ref(),
            &instance,
            content_id,
            &request.config,
            page_ref,
            quality,
            filter,
            UreqTransport,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn import_page_with_transport<T: HttpTransport>(
        &self,
        plugin: &dyn wallpaper_plugin_sdk::SourcePlugin,
        instance: &wallpaper_core::SourceInstance,
        content_id: &str,
        config: &BTreeMap<String, Value>,
        page: &WallpaperPage,
        quality: DownloadQuality,
        filter: ImportFilter,
        transport: T,
    ) -> Result<Value, String> {
        let instance_id = instance.id.as_str();
        let proxy = self.proxy(instance.use_proxy)?;
        let host = SourceHost::new(
            transport,
            DatabaseSecrets {
                path: self.paths.database.clone(),
                instance_id: instance_id.to_owned(),
            },
        );
        let mut options = ImportOptions::new(self.paths.source_files.join(instance_id));
        options.quality = quality;
        options.thumbnail_dir = Some(self.paths.thumbnail_cache.clone());
        options.thumbnail_max_edge = wallpaper_host_support::thumbnails::THUMBNAIL_MAX_EDGE;
        let cache = download_cache::DownloadCache {
            database: &self.database,
            instance_id,
            content_id,
            quality,
            max_bytes: options.max_download_bytes,
        };
        let mut imported = 0;
        let mut reused = 0;
        let mut skipped = 0;
        let mut failed = Vec::new();
        let mut retry_after_ms = 0;
        let mut asset_ids = Vec::new();
        let mut pending = Vec::new();
        for (index, item) in page.items.iter().enumerate() {
            if !item_matches_import_filter(item, options.max_download_bytes, quality, filter) {
                skipped += 1;
                continue;
            }
            match cache.lookup(item) {
                Ok(Ok(outcome)) => {
                    reused += 1;
                    asset_ids.push((index, outcome.asset.id));
                }
                Ok(Err(pending_item)) => {
                    pending.push((index, item, pending_item));
                }
                Err(download_cache::ImportError::Storage(error)) => return Err(message(error)),
                Err(download_cache::ImportError::Download(error)) => {
                    failed.push(format!("{}: {error}", item.id));
                }
            }
        }
        if !pending.is_empty() {
            let thumbnail_cache = self.paths.thumbnail_cache.as_path();
            let _ = std::fs::create_dir_all(thumbnail_cache);
            let workers = usize::from(plugin.manifest().network.max_concurrent_requests)
                .clamp(1, 6)
                .min(pending.len());
            let cursor = AtomicUsize::new(0);
            let downloads: Mutex<Vec<(usize, Result<wallpaper_core::Asset, HostError>)>> =
                Mutex::new(Vec::with_capacity(pending.len()));
            std::thread::scope(|scope| {
                for _ in 0..workers {
                    scope.spawn(|| {
                        loop {
                            let slot = cursor.fetch_add(1, Ordering::Relaxed);
                            if slot >= pending.len() {
                                break;
                            }
                            let item = pending[slot].1;
                            let mut outcome = host.import_item_with_proxy(
                                plugin,
                                config,
                                item,
                                &options,
                                proxy.as_ref(),
                            );
                            if let Ok(asset) = &mut outcome
                                && let Some(local_path) = asset.local_path.as_deref()
                                && (!wallpaper_host_support::thumbnails::has_valid_thumbnail(asset)
                                    || !asset.metadata.contains_key("palette"))
                            {
                                let key = asset.content_hash.as_deref().unwrap_or(item.id.as_str());
                                let need_palette = !asset.metadata.contains_key("palette");
                                let (thumb, palette) =
                                    wallpaper_host_support::thumbnails::ensure_thumbnail_and_palette(
                                        thumbnail_cache,
                                        local_path,
                                        key,
                                        wallpaper_core::extract_palette,
                                        need_palette,
                                    );
                                if let Some(thumb) = thumb {
                                    asset.metadata.insert(
                                        "thumbnail_path".into(),
                                        json!(thumb.to_string_lossy().to_string()),
                                    );
                                }
                                if let Some(palette) = palette {
                                    asset.metadata.insert("palette".into(), json!(palette));
                                }
                            }
                            downloads
                                .lock()
                                .expect("download results poisoned")
                                .push((slot, outcome));
                        }
                    });
                }
            });
            let mut results = downloads.into_inner().expect("download results poisoned");
            results.sort_by_key(|(slot, _)| *slot);
            let mut pending_slots: Vec<
                Option<(
                    usize,
                    &wallpaper_plugin_sdk::WallpaperItem,
                    download_cache::PendingImport<'_>,
                )>,
            > = pending.into_iter().map(Some).collect();
            let mut batch_to_commit = Vec::new();
            let mut batch_indices = Vec::new();
            for (slot, download_result) in results {
                let (index, item, pending_item) =
                    pending_slots[slot].take().expect("slot consumed once");
                match download_result {
                    Ok(asset) => {
                        if !asset_matches_import_filter(&asset, quality, filter) {
                            skipped += 1;
                            cleanup_unreferenced_import(&self.database, &asset);
                        } else {
                            batch_indices.push(index);
                            batch_to_commit.push((pending_item, asset));
                        }
                    }
                    Err(HostError::RequestDeferred {
                        retry_after_ms: delay,
                    }) => {
                        retry_after_ms = retry_after_ms.max(delay);
                    }
                    Err(error) => {
                        failed.push(format!("{}: {error}", item.id));
                    }
                }
            }
            if !batch_to_commit.is_empty() {
                match cache.commit_batch(batch_to_commit) {
                    Ok(outcomes) => {
                        for (index, outcome) in batch_indices.into_iter().zip(outcomes) {
                            imported += 1;
                            asset_ids.push((index, outcome.asset.id));
                        }
                    }
                    Err(download_cache::ImportError::Storage(error)) => {
                        return Err(message(error));
                    }
                    Err(download_cache::ImportError::Download(error)) => {
                        failed.push(error.to_string());
                    }
                }
            }
        }
        asset_ids.sort_by_key(|(index, _)| *index);
        let asset_ids: Vec<Uuid> = asset_ids.into_iter().map(|(_, id)| id).collect();
        Ok(
            json!({"imported": imported, "reused": reused, "skipped": skipped, "failed": failed, "assetIds": asset_ids, "nextCursor": page.next_cursor, "retryAfterMs": retry_after_ms}),
        )
    }

    fn ensure_original_asset(&self, asset_id: Uuid) -> Result<Value, String> {
        self.ensure_original_asset_with_transport(asset_id, UreqTransport)
    }

    pub(super) fn ensure_original_asset_with_transport<T: HttpTransport>(
        &self,
        asset_id: Uuid,
        transport: T,
    ) -> Result<Value, String> {
        match self.attempt_ensure_original_asset_with_transport(asset_id, transport)? {
            OriginalAssetAttempt::AlreadyOriginal(value)
            | OriginalAssetAttempt::Upgraded(value) => Ok(value),
            OriginalAssetAttempt::PermanentFailure {
                fallback_payload,
                error,
            }
            | OriginalAssetAttempt::TransientFailure {
                fallback_payload,
                error,
            } => match fallback_payload {
                Some(value) => Ok(value),
                None => Err(error),
            },
        }
    }

    fn attempt_ensure_original_asset_with_transport<T: HttpTransport>(
        &self,
        asset_id: Uuid,
        transport: T,
    ) -> Result<OriginalAssetAttempt, String> {
        let mut asset = self
            .database
            .asset(asset_id)
            .map_err(message)?
            .ok_or_else(|| "Wallpaper asset not found".to_string())?;
        let local_exists = asset.local_path.as_ref().is_some_and(|path| path.is_file());
        let is_preview = asset
            .metadata
            .get("download.is_preview")
            .and_then(|value| value.as_bool())
            == Some(true);
        if !is_preview && local_exists {
            return Ok(OriginalAssetAttempt::AlreadyOriginal(json!({
                "assetId": asset.id,
                "localPath": asset.local_path,
                "upgraded": false,
            })));
        }

        let Some(original) = asset
            .metadata
            .get("download.original")
            .and_then(|value| value.as_object())
            .cloned()
        else {
            return Ok(OriginalAssetAttempt::PermanentFailure {
                fallback_payload: local_exists.then(|| {
                    json!({
                        "assetId": asset.id,
                        "localPath": asset.local_path,
                        "upgraded": false,
                    })
                }),
                error:
                    "Original wallpaper download metadata is missing and local file is unavailable"
                        .into(),
            });
        };

        let Some(parsed_url) = original
            .get("url")
            .and_then(|value| value.as_str())
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .and_then(|value| Url::parse(value).ok())
        else {
            let err = if local_exists {
                "Original wallpaper URL is invalid"
            } else {
                "Original wallpaper URL is missing or invalid"
            };
            return Ok(OriginalAssetAttempt::PermanentFailure {
                fallback_payload: local_exists.then(|| {
                    json!({
                        "assetId": asset.id,
                        "localPath": asset.local_path,
                        "upgraded": false,
                        "fallback": true,
                        "error": err,
                    })
                }),
                error: err.into(),
            });
        };

        let variant = WallpaperVariant {
            url: parsed_url.clone(),
            mime_type: original
                .get("mime_type")
                .and_then(|value| value.as_str())
                .map(str::to_string),
            width: original
                .get("width")
                .and_then(|value| value.as_u64())
                .and_then(|value| u32::try_from(value).ok()),
            height: original
                .get("height")
                .and_then(|value| value.as_u64())
                .and_then(|value| u32::try_from(value).ok()),
            file_size: original.get("file_size").and_then(|value| value.as_u64()),
            checksum: original
                .get("checksum")
                .and_then(|value| value.as_str())
                .map(str::to_string),
        };
        let item = WallpaperItem {
            id: asset
                .source_item_id
                .clone()
                .unwrap_or_else(|| asset.id.to_string()),
            title: asset.title.clone(),
            description: asset.description.clone(),
            author: None,
            source_page_url: asset
                .source_page_url
                .as_deref()
                .and_then(|raw| Url::parse(raw).ok())
                .unwrap_or_else(|| parsed_url.clone()),
            license: None,
            attribution: asset.attribution.as_ref().and_then(|a| a.text.clone()),
            published_at: None,
            tags: asset.tags.clone(),
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            location: None,
            variants: vec![variant.clone()],
            metadata: BTreeMap::new(),
        };

        let plugin_id = asset
            .source_plugin_id
            .as_deref()
            .filter(|id| safe_component(id))
            .unwrap_or("peer-cache")
            .to_string();
        let instances = self
            .database
            .source_instances(asset.source_plugin_id.as_deref())
            .map_err(message)?;
        let matching_instance = instances.first();
        let use_proxy = matching_instance.is_some_and(|instance| instance.use_proxy);
        let cache_bucket = matching_instance
            .map(|instance| instance.id.as_str())
            .filter(|id| safe_component(id))
            .unwrap_or(plugin_id.as_str());
        let proxy = match self.proxy(use_proxy) {
            Ok(proxy) => proxy,
            Err(error) => {
                return Ok(OriginalAssetAttempt::TransientFailure {
                    fallback_payload: local_exists.then(|| {
                        json!({
                            "assetId": asset.id,
                            "localPath": asset.local_path,
                            "upgraded": false,
                            "fallback": true,
                            "error": error,
                        })
                    }),
                    error,
                });
            }
        };

        let mut options = ImportOptions::new(self.paths.source_files.join(cache_bucket));
        options.quality = DownloadQuality::Original;
        options.thumbnail_dir = Some(self.paths.thumbnail_cache.clone());
        options.thumbnail_max_edge = wallpaper_host_support::thumbnails::THUMBNAIL_MAX_EDGE;
        let host = SourceHost::new(
            transport,
            DatabaseSecrets {
                path: self.paths.database.clone(),
                instance_id: cache_bucket.to_string(),
            },
        );
        let downloaded = match host.download_public_image_with_proxy(
            &plugin_id,
            &item,
            &variant,
            &options,
            proxy.as_ref(),
        ) {
            Ok(downloaded) => downloaded,
            Err(error) => {
                let err_message = message(&error);
                let fallback_payload = local_exists.then(|| {
                    json!({
                        "assetId": asset.id,
                        "localPath": asset.local_path,
                        "upgraded": false,
                        "fallback": true,
                        "error": err_message,
                    })
                });
                return Ok(if is_permanent_host_error(&error) {
                    OriginalAssetAttempt::PermanentFailure {
                        fallback_payload,
                        error: err_message,
                    }
                } else {
                    OriginalAssetAttempt::TransientFailure {
                        fallback_payload,
                        error: err_message,
                    }
                });
            }
        };

        asset.local_path = downloaded.local_path;
        asset.content_hash = downloaded.content_hash;
        asset.width = downloaded.width;
        asset.height = downloaded.height;
        asset.mime_type = downloaded.mime_type;
        if let Some(bytes) = downloaded.metadata.get("download.bytes").cloned() {
            asset.metadata.insert("download.bytes".into(), bytes);
        } else if let Some(len) = asset
            .local_path
            .as_deref()
            .and_then(|path| std::fs::metadata(path).ok())
            .map(|meta| meta.len())
        {
            asset.metadata.insert("download.bytes".into(), json!(len));
        }
        if let Some(url) = downloaded.metadata.get("download.url").cloned() {
            asset.metadata.insert("download.url".into(), url);
        }
        if let Some(direct_url) = downloaded.metadata.get("download.direct_url").cloned() {
            asset
                .metadata
                .insert("download.direct_url".into(), direct_url);
        }
        asset
            .metadata
            .insert("download.quality".into(), json!(DownloadQuality::Original));
        asset.metadata.remove("download.is_preview");
        asset.metadata.remove("download.original");
        download_cache::Selection::new(&variant, DownloadQuality::Original).record(&mut asset);
        if let Some(local_path) = asset.local_path.as_deref() {
            let key = asset
                .content_hash
                .as_deref()
                .map(str::to_string)
                .unwrap_or_else(|| asset.id.to_string());
            let (thumb, palette) = wallpaper_host_support::thumbnails::ensure_thumbnail_and_palette(
                &self.paths.thumbnail_cache,
                local_path,
                &key,
                wallpaper_core::extract_palette,
                true,
            );
            if let Some(thumb) = thumb {
                asset.metadata.insert(
                    "thumbnail_path".into(),
                    json!(thumb.to_string_lossy().to_string()),
                );
            }
            if let Some(palette) = palette {
                asset.metadata.insert("palette".into(), json!(palette));
            }
        }
        asset.updated_at = Utc::now();
        self.database.upsert_asset(&asset).map_err(message)?;
        Ok(OriginalAssetAttempt::Upgraded(json!({
            "assetId": asset.id,
            "localPath": asset.local_path,
            "width": asset.width,
            "height": asset.height,
            "upgraded": true,
        })))
    }

    fn resolve_asset_metadata(&self, asset_id: Uuid) -> Result<Value, String> {
        self.resolve_asset_metadata_with_transport(asset_id, UreqTransport)
    }

    pub(super) fn resolve_asset_metadata_with_transport<T: HttpTransport>(
        &self,
        asset_id: Uuid,
        transport: T,
    ) -> Result<Value, String> {
        let mut asset = self
            .database
            .asset(asset_id)
            .map_err(message)?
            .ok_or_else(|| "Wallpaper asset not found".to_string())?;
        if asset.deleted_at.is_some() {
            return Err("Wallpaper asset has been deleted".to_string());
        }
        if asset
            .metadata
            .get("detail.resolved")
            .and_then(Value::as_bool)
            == Some(true)
        {
            return Ok(json!({
                "assetId": asset.id,
                "resolved": false,
            }));
        }
        let Some(plugin_id) = asset
            .source_plugin_id
            .as_deref()
            .filter(|id| safe_component(id))
            .map(str::to_string)
        else {
            return Ok(json!({
                "assetId": asset.id,
                "resolved": false,
            }));
        };
        let Some(item_id) = asset
            .source_item_id
            .as_deref()
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .map(str::to_string)
        else {
            return Ok(json!({
                "assetId": asset.id,
                "resolved": false,
            }));
        };
        let plugin = self.admitted_plugin(&plugin_id, true)?;
        if !plugin.capabilities().resolve {
            return Ok(json!({
                "assetId": asset.id,
                "resolved": false,
            }));
        }

        let instances = self
            .database
            .source_instances(Some(&plugin_id))
            .map_err(message)?;
        let preferred_instance_id = asset
            .metadata
            .get("source_instance_id")
            .and_then(Value::as_str);
        let matching_instance = preferred_instance_id
            .and_then(|id| instances.iter().find(|inst| inst.id == id))
            .or_else(|| instances.first());
        let config = matching_instance
            .map(|inst| inst.config.clone())
            .unwrap_or_default();
        let secret_bucket = matching_instance
            .map(|inst| inst.id.as_str())
            .filter(|id| safe_component(id))
            .unwrap_or(plugin_id.as_str());
        let use_proxy = matching_instance.is_some_and(|inst| inst.use_proxy);
        let proxy = self.proxy(use_proxy)?;
        let host = SourceHost::new(
            transport,
            DatabaseSecrets {
                path: self.paths.database.clone(),
                instance_id: secret_bucket.to_owned(),
            },
        );
        let resolved = host
            .resolve_item_with_proxy(plugin.as_ref(), &item_id, &config, proxy.as_ref())
            .map_err(message)?;

        if resolved.title.is_some() {
            asset.title = resolved.title;
        }
        if resolved.description.is_some() {
            asset.description = resolved.description;
        }
        if !resolved.tags.is_empty() {
            asset.tags = resolved.tags;
        }
        let resolved_attribution = if resolved.author.is_some()
            || resolved.license.is_some()
            || resolved.attribution.is_some()
        {
            Some(Attribution {
                author: resolved.author.as_ref().map(|author| author.name.clone()),
                author_url: resolved
                    .author
                    .as_ref()
                    .and_then(|author| author.url.as_ref().map(ToString::to_string)),
                license: resolved
                    .license
                    .as_ref()
                    .map(|license| license.name.clone()),
                license_url: resolved
                    .license
                    .as_ref()
                    .and_then(|license| license.url.as_ref().map(ToString::to_string)),
                text: resolved.attribution,
            })
        } else {
            None
        };
        if resolved_attribution.is_some() {
            asset.attribution = resolved_attribution;
        }
        for (key, value) in resolved.metadata {
            asset.metadata.insert(key, value);
        }
        asset.metadata.insert("detail.resolved".into(), json!(true));
        wallpaper_core::metadata_cleanup::sanitize_asset_metadata(&mut asset);
        asset.updated_at = Utc::now();
        self.database.upsert_asset(&asset).map_err(message)?;
        Ok(json!({
            "assetId": asset.id,
            "resolved": true,
            "title": asset.title,
            "tags": asset.tags,
        }))
    }

    fn upgrade_low_res_assets(&self, retire_unupgradable: bool) -> Result<Value, String> {
        self.upgrade_low_res_assets_with_transport(retire_unupgradable, || UreqTransport)
    }

    pub(super) fn upgrade_low_res_assets_with_transport<F, T>(
        &self,
        retire_unupgradable: bool,
        transport_factory: F,
    ) -> Result<Value, String>
    where
        F: Fn() -> T + Sync,
        T: HttpTransport,
    {
        let active_assets: Vec<wallpaper_core::Asset> = self
            .database
            .list_assets()
            .map_err(message)?
            .into_iter()
            .filter(|asset| asset.deleted_at.is_none())
            .collect();
        let favorites: HashSet<Uuid> = self
            .database
            .favorites()
            .map_err(message)?
            .into_iter()
            .filter(|favorite| favorite.deleted_at.is_none())
            .map(|favorite| favorite.asset_id)
            .collect();

        let candidates: Vec<Uuid> = active_assets
            .iter()
            .filter(|asset| {
                asset
                    .metadata
                    .get("download.is_preview")
                    .and_then(|value| value.as_bool())
                    == Some(true)
            })
            .map(|asset| asset.id)
            .collect();

        #[derive(Clone, Copy)]
        enum UpgradeOutcome {
            Upgraded,
            PermanentFailure,
            TransientFailure,
        }

        let mut upgraded = 0usize;
        let mut failed = 0usize;
        let mut transient_failed: HashSet<Uuid> = HashSet::new();
        if !candidates.is_empty() {
            let workers = 4.min(candidates.len());
            let cursor = AtomicUsize::new(0);
            let outcomes: Mutex<Vec<(Uuid, UpgradeOutcome)>> =
                Mutex::new(Vec::with_capacity(candidates.len()));
            let worker_error: Mutex<Option<String>> = Mutex::new(None);
            let paths = &self.paths;
            std::thread::scope(|scope| {
                for _ in 0..workers {
                    scope.spawn(|| {
                        let database = match wallpaper_storage::Database::open(&paths.database) {
                            Ok(database) => database,
                            Err(error) => {
                                let mut slot = worker_error.lock().expect("worker error poisoned");
                                if slot.is_none() {
                                    *slot = Some(message(error));
                                }
                                return;
                            }
                        };
                        let ctx = SourceContext {
                            paths: paths.clone(),
                            database,
                        };
                        loop {
                            let slot = cursor.fetch_add(1, Ordering::Relaxed);
                            if slot >= candidates.len() {
                                break;
                            }
                            let asset_id = candidates[slot];
                            let outcome = match ctx.attempt_ensure_original_asset_with_transport(
                                asset_id,
                                transport_factory(),
                            ) {
                                Ok(
                                    OriginalAssetAttempt::Upgraded(_)
                                    | OriginalAssetAttempt::AlreadyOriginal(_),
                                ) => UpgradeOutcome::Upgraded,
                                Ok(OriginalAssetAttempt::PermanentFailure { .. }) => {
                                    UpgradeOutcome::PermanentFailure
                                }
                                Ok(OriginalAssetAttempt::TransientFailure { .. }) | Err(_) => {
                                    UpgradeOutcome::TransientFailure
                                }
                            };
                            outcomes
                                .lock()
                                .expect("upgrade results poisoned")
                                .push((asset_id, outcome));
                        }
                    });
                }
            });
            if let Some(error) = worker_error.into_inner().expect("worker error poisoned") {
                return Err(error);
            }
            let results = outcomes.into_inner().expect("upgrade results poisoned");
            let mut recorded: HashSet<Uuid> = HashSet::with_capacity(results.len());
            for (asset_id, outcome) in results {
                recorded.insert(asset_id);
                match outcome {
                    UpgradeOutcome::Upgraded => upgraded += 1,
                    UpgradeOutcome::PermanentFailure => {}
                    UpgradeOutcome::TransientFailure => {
                        failed += 1;
                        transient_failed.insert(asset_id);
                    }
                }
            }
            for asset_id in &candidates {
                if !recorded.contains(asset_id) {
                    failed += 1;
                    transient_failed.insert(*asset_id);
                }
            }
        }

        // Re-read active assets after upgrades and deduplicate identical content or
        // source items while retaining favorites and highest-resolution originals.
        let mut remaining: Vec<wallpaper_core::Asset> = self
            .database
            .list_assets()
            .map_err(message)?
            .into_iter()
            .filter(|asset| asset.deleted_at.is_none())
            .collect();
        remaining.sort_by(|left, right| {
            let left_rank = (
                favorites.contains(&left.id),
                left.metadata
                    .get("download.is_preview")
                    .and_then(|v| v.as_bool())
                    != Some(true),
                u64::from(left.width) * u64::from(left.height),
                left.updated_at,
            );
            let right_rank = (
                favorites.contains(&right.id),
                right
                    .metadata
                    .get("download.is_preview")
                    .and_then(|v| v.as_bool())
                    != Some(true),
                u64::from(right.width) * u64::from(right.height),
                right.updated_at,
            );
            right_rank.cmp(&left_rank)
        });

        let mut seen_hashes: HashSet<String> = HashSet::new();
        let mut seen_sources: HashMap<(String, String), Uuid> = HashMap::new();
        let mut deduplicated = 0usize;
        let mut retired = 0usize;
        for asset in &remaining {
            let is_favorite = favorites.contains(&asset.id);
            let hash_dup = asset
                .content_hash
                .as_deref()
                .map(|h| h.trim().to_ascii_lowercase())
                .filter(|h| !h.is_empty())
                .is_some_and(|h| !seen_hashes.insert(h));
            let source_dup = match (
                asset.source_plugin_id.as_deref(),
                asset.source_item_id.as_deref(),
            ) {
                (Some(plugin_id), Some(item_id))
                    if !plugin_id.is_empty() && !item_id.is_empty() =>
                {
                    let key = (plugin_id.to_owned(), item_id.to_owned());
                    if let Some(&kept_id) = seen_sources.get(&key) {
                        kept_id != asset.id
                    } else {
                        seen_sources.insert(key, asset.id);
                        false
                    }
                }
                _ => false,
            };
            if !is_favorite && (hash_dup || source_dup) {
                if self.database.soft_delete_asset(asset.id).map_err(message)? {
                    deduplicated += 1;
                }
                continue;
            }
            if retire_unupgradable
                && !is_favorite
                && !transient_failed.contains(&asset.id)
                && asset.source_plugin_id.is_some()
                && asset.width.max(asset.height) < 1200
                && self.database.soft_delete_asset(asset.id).map_err(message)?
            {
                retired += 1;
            }
        }

        Ok(json!({
            "upgraded": upgraded,
            "deduplicated": deduplicated,
            "retired": retired,
            "failed": failed,
        }))
    }

    fn import_peer_source_assets(
        &self,
        items: Vec<PeerImportedAssetInput>,
    ) -> Result<Value, String> {
        let mut imported = 0usize;
        let mut reused = 0usize;
        let mut failed: Vec<String> = Vec::new();
        let mut asset_ids: Vec<Uuid> = Vec::new();

        for item in items {
            match self.import_single_peer_source_asset(item) {
                Ok((id, true)) => {
                    imported += 1;
                    asset_ids.push(id);
                }
                Ok((id, false)) => {
                    reused += 1;
                    asset_ids.push(id);
                }
                Err(error) => failed.push(error),
            }
        }

        Ok(json!({
            "imported": imported,
            "reused": reused,
            "failed": failed,
            "assetIds": asset_ids,
        }))
    }

    fn import_single_peer_source_asset(
        &self,
        item: PeerImportedAssetInput,
    ) -> Result<(Uuid, bool), String> {
        let expected_sha256 = normalize_sha256_hex(&item.expected_sha256)
            .ok_or_else(|| format!("Invalid expected sha256: {}", item.expected_sha256))?;
        if !item.temp_path.is_file() {
            return Err(format!(
                "Peer blob file does not exist: {}",
                item.temp_path.display()
            ));
        }

        let actual_sha256 = sha256_file(&item.temp_path)?;
        if actual_sha256 != expected_sha256 {
            return Err(format!(
                "SHA-256 mismatch for peer blob: expected {expected_sha256}, got {actual_sha256}"
            ));
        }

        if let Some(existing) = self
            .database
            .asset_by_content_hash(&expected_sha256)
            .map_err(message)?
            && existing.deleted_at.is_none()
            && existing
                .local_path
                .as_ref()
                .is_some_and(|path| path.is_file())
        {
            self.maybe_link_peer_source_asset(
                item.source_instance_id.as_deref(),
                item.source_item_id.as_deref(),
                existing.id,
            )?;
            let _ = fs::remove_file(&item.temp_path);
            return Ok((existing.id, false));
        }

        let reader = ImageReader::open(&item.temp_path)
            .map_err(|error| format!("Failed to open peer image: {error}"))?
            .with_guessed_format()
            .map_err(|error| format!("Failed to identify peer image format: {error}"))?;
        let format = reader
            .format()
            .ok_or_else(|| "Unsupported or unknown peer image format".to_string())?;
        let (extension, mime_type) = peer_image_format(format)?;
        let (width, height) = reader
            .into_dimensions()
            .map_err(|error| format!("Invalid peer image dimensions: {error}"))?;
        if width == 0 || height == 0 {
            return Err("Peer image has zero dimensions".into());
        }

        let cache_dir = self.paths.source_files.join("peer-cache");
        fs::create_dir_all(&cache_dir).map_err(message)?;
        let dest = cache_dir.join(format!("{expected_sha256}.{extension}"));
        if !dest.is_file() {
            let tmp_dest = cache_dir.join(format!("{expected_sha256}.{extension}.part"));
            fs::copy(&item.temp_path, &tmp_dest).map_err(message)?;
            if dest.exists() {
                let _ = fs::remove_file(&tmp_dest);
            } else {
                fs::rename(&tmp_dest, &dest).map_err(message)?;
            }
        }

        let (thumb, palette) = wallpaper_host_support::thumbnails::ensure_thumbnail_and_palette(
            &self.paths.thumbnail_cache,
            &dest,
            &expected_sha256,
            wallpaper_core::extract_palette,
            true,
        );
        let mut metadata = BTreeMap::new();
        metadata.insert("download.source_peer".into(), json!(true));
        if let Some(instance_id) = item
            .source_instance_id
            .as_deref()
            .map(str::trim)
            .filter(|id| !id.is_empty())
        {
            metadata.insert("source_instance_id".into(), json!(instance_id));
        }
        if let Some(content_id) = item
            .source_content_id
            .as_deref()
            .map(str::trim)
            .filter(|id| !id.is_empty())
        {
            metadata.insert("source_content_id".into(), json!(content_id));
        }
        if item.download_quality == Some(DownloadQuality::Preview) {
            metadata.insert("download.is_preview".into(), json!(true));
        }
        if let Some(original) = item.download_original {
            metadata.insert("download.original".into(), original);
        }
        if let Some(thumb) = thumb {
            metadata.insert(
                "thumbnail_path".into(),
                json!(thumb.to_string_lossy().to_string()),
            );
        }
        if let Some(palette) = palette {
            metadata.insert("palette".into(), json!(palette));
        }

        let attribution =
            if item.author.is_some() || item.license.is_some() || item.attribution_text.is_some() {
                Some(Attribution {
                    author: item.author,
                    author_url: None,
                    license: item.license,
                    license_url: None,
                    text: item.attribution_text,
                })
            } else {
                None
            };

        let now = Utc::now();
        let asset = Asset {
            id: Uuid::new_v4(),
            kind: AssetKind::Remote,
            content_hash: Some(expected_sha256),
            local_path: Some(dest),
            source_plugin_id: Some(item.source_plugin_id),
            source_item_id: item.source_item_id.clone(),
            source_page_url: item.source_page_url,
            title: item.title,
            description: item.description,
            width,
            height,
            mime_type: Some(mime_type.to_string()),
            tags: item.tags,
            content_rating: ContentRating::Safe,
            attribution,
            metadata,
            created_at: now,
            updated_at: now,
            deleted_at: None,
            hidden_at: None,
        };
        self.database.upsert_asset(&asset).map_err(message)?;
        self.maybe_link_peer_source_asset(
            item.source_instance_id.as_deref(),
            item.source_item_id.as_deref(),
            asset.id,
        )?;
        let _ = fs::remove_file(&item.temp_path);
        Ok((asset.id, true))
    }

    fn maybe_link_peer_source_asset(
        &self,
        source_instance_id: Option<&str>,
        source_item_id: Option<&str>,
        asset_id: Uuid,
    ) -> Result<(), String> {
        let (Some(instance_id), Some(item_id)) = (source_instance_id, source_item_id) else {
            return Ok(());
        };
        let instance_id = instance_id.trim();
        let item_id = item_id.trim();
        if instance_id.is_empty() || item_id.is_empty() {
            return Ok(());
        }
        if self
            .database
            .source_instance(instance_id)
            .map_err(message)?
            .is_some()
        {
            self.database
                .link_source_asset(instance_id, item_id, asset_id)
                .map_err(message)?;
        }
        Ok(())
    }
}

enum OriginalAssetAttempt {
    AlreadyOriginal(Value),
    Upgraded(Value),
    PermanentFailure {
        fallback_payload: Option<Value>,
        error: String,
    },
    TransientFailure {
        fallback_payload: Option<Value>,
        error: String,
    },
}

fn is_permanent_host_error(error: &HostError) -> bool {
    matches!(
        error,
        HostError::DownloadHttpStatus {
            status: 404 | 410,
            ..
        } | HostError::HttpStatus(404 | 410)
            | HostError::InvalidDownloadUrl(_)
            | HostError::InvalidImage(_)
            | HostError::NoUsableVariant
    )
}

fn normalize_sha256_hex(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let hex = trimmed.strip_prefix("sha256:").unwrap_or(trimmed);
    if hex.len() == 64 && hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        Some(hex.to_ascii_lowercase())
    } else {
        None
    }
}

fn sha256_file(path: &Path) -> Result<String, String> {
    let file = fs::File::open(path).map_err(message)?;
    let mut reader = BufReader::new(file);
    let mut hasher = Sha256::new();
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let count = reader.read(&mut buffer).map_err(message)?;
        if count == 0 {
            break;
        }
        hasher.update(&buffer[..count]);
    }
    Ok(format!("{:x}", hasher.finalize()))
}

fn peer_image_format(format: ImageFormat) -> Result<(&'static str, &'static str), String> {
    match format {
        ImageFormat::Png => Ok(("png", "image/png")),
        ImageFormat::Jpeg => Ok(("jpg", "image/jpeg")),
        ImageFormat::WebP => Ok(("webp", "image/webp")),
        ImageFormat::Gif => Ok(("gif", "image/gif")),
        ImageFormat::Avif => Ok(("avif", "image/avif")),
        ImageFormat::Bmp => Ok(("bmp", "image/bmp")),
        other => Err(format!("Unsupported peer image format: {other:?}")),
    }
}
