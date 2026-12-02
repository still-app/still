use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

use super::credentials::DatabaseSecrets;
use super::download_cache;
use super::validation::{message, safe_component, validate_preview_identity};
use super::{Command, SourceContext};
use chrono::Utc;
use serde_json::{Value, json};
use uuid::Uuid;
use wallpaper_core::scan_path_with_existing;
use wallpaper_plugin_sdk::{SourceExecutionContext, SourceRequest, WallpaperPage};
use wallpaper_source_host::{
    DownloadQuality, HostError, ImportOptions, SourceHost, SourceOperation, UreqTransport,
};

#[derive(Clone, Copy)]
enum PreviewPurpose {
    Library,
    Diagnostic,
}
impl PreviewPurpose {
    fn diagnostic(self) -> bool {
        matches!(self, Self::Diagnostic)
    }
    fn key(self, instance: &str, content: &str) -> String {
        let kind = if self.diagnostic() {
            "diagnostic"
        } else {
            "preview"
        };
        format!("source.{kind}.{instance}.{content}")
    }
}

enum FetchKind {
    Preview(PreviewPurpose),
    Import {
        token: String,
        quality: DownloadQuality,
    },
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
            } => self.fetch(
                &instance_id,
                &content_id,
                cursor,
                limit,
                FetchKind::Preview(PreviewPurpose::Library),
            ),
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
                FetchKind::Preview(PreviewPurpose::Diagnostic),
            ),
            Command::Import {
                instance_id,
                content_id,
                preview_token,
                quality,
            } => self.fetch(
                &instance_id,
                &content_id,
                None,
                None,
                FetchKind::Import {
                    token: preview_token,
                    quality,
                },
            ),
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
        kind: FetchKind,
    ) -> Result<Value, String> {
        let (purpose, preview_token, quality) = match kind {
            FetchKind::Preview(purpose) => (purpose, None, DownloadQuality::Original),
            FetchKind::Import { token, quality } => (PreviewPurpose::Library, Some(token), quality),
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
            query: None,
            cursor,
            limit: limit.unwrap_or(12).clamp(1, 50),
        };
        let capabilities = plugin.capabilities();
        let operation = if capabilities.list {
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
        let mut options = ImportOptions::new(self.paths.source_files.join(instance_id));
        options.quality = quality;
        let cache = download_cache::DownloadCache {
            database: &self.database,
            instance_id,
            content_id,
            quality,
            max_bytes: options.max_download_bytes,
        };
        let mut imported = 0;
        let mut reused = 0;
        let mut failed = Vec::new();
        let mut retry_after_ms = 0;
        let mut asset_ids = Vec::new();
        let mut pending = Vec::new();
        for (index, item) in page.items.iter().enumerate() {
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
                .clamp(1, 4)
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
                                plugin.as_ref(),
                                &request.config,
                                item,
                                &options,
                                proxy.as_ref(),
                            );
                            if let Ok(asset) = &mut outcome
                                && let Some(local_path) = asset.local_path.as_deref()
                            {
                                let key = asset
                                    .content_hash
                                    .as_deref()
                                    .unwrap_or(item.id.as_str());
                                let need_palette = !asset.metadata.contains_key("palette");
                                let (thumb, palette) =
                                    crate::thumbnails::ensure_thumbnail_and_palette(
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
            for (slot, download_result) in results {
                let (index, item, pending_item) =
                    pending_slots[slot].take().expect("slot consumed once");
                match download_result {
                    Ok(asset) => match cache.commit(pending_item, asset) {
                        Ok(outcome) => {
                            imported += 1;
                            asset_ids.push((index, outcome.asset.id));
                        }
                        Err(download_cache::ImportError::Storage(error)) => {
                            return Err(message(error));
                        }
                        Err(download_cache::ImportError::Download(error)) => {
                            failed.push(format!("{}: {error}", item.id));
                        }
                    },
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
        }
        asset_ids.sort_by_key(|(index, _)| *index);
        let asset_ids: Vec<Uuid> = asset_ids.into_iter().map(|(_, id)| id).collect();
        Ok(
            json!({"imported": imported, "reused": reused, "failed": failed, "assetIds": asset_ids, "nextCursor": page.next_cursor, "retryAfterMs": retry_after_ms}),
        )
    }
}
