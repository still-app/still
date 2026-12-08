//! Source-item associations follow the selected download, not just an existing
//! file. Download and validation finish before a transaction replaces the link.

use serde::{Deserialize, Serialize};
use serde_json::json;
use sha2::{Digest, Sha256};
use uuid::Uuid;
use wallpaper_core::Asset;
use wallpaper_plugin_sdk::{WallpaperItem, WallpaperVariant};
use wallpaper_source_host::{DownloadQuality, HostError, choose_variant};
use wallpaper_storage::{Database, StorageError};

const SELECTION_KEY: &str = "download.selection";

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Selection {
    version: u8,
    // Query parameters can identify a rendition or contain credentials. Compare
    // the complete request without persisting it as plaintext metadata.
    url_sha256: String,
    quality: DownloadQuality,
    checksum: Option<String>,
    width: Option<u32>,
    height: Option<u32>,
    file_size: Option<u64>,
}

impl Selection {
    pub(super) fn new(variant: &WallpaperVariant, quality: DownloadQuality) -> Self {
        Self {
            version: 1,
            url_sha256: format!("{:x}", Sha256::digest(variant.url.as_str().as_bytes())),
            quality,
            checksum: variant.checksum.as_deref().map(normalize_checksum),
            width: variant.width,
            height: variant.height,
            file_size: variant.file_size,
        }
    }

    fn matches(&self, asset: &Asset, variant: &WallpaperVariant) -> bool {
        if is_legacy_low_res_unsplash(asset)
            && variant
                .width
                .or(variant.height)
                .is_some_and(|edge| edge > 1080)
        {
            return false;
        }
        if self.quality == DownloadQuality::Preview
            && asset
                .metadata
                .get("download.quality")
                .and_then(|v| serde_json::from_value::<DownloadQuality>(v.clone()).ok())
                == Some(DownloadQuality::Original)
            && asset
                .metadata
                .get("download.is_preview")
                .and_then(|v| v.as_bool())
                != Some(true)
        {
            return true;
        }
        if let Some(saved) = asset.metadata.get(SELECTION_KEY) {
            return serde_json::from_value::<Self>(saved.clone()).is_ok_and(|saved| saved == *self);
        }
        // Older imports recorded only the redacted, possibly provider-resolved
        // URL and quality. Use every known difference, but do not redownload
        // unchanged legacy files just because the new identity was absent.
        let mut url = variant.url.clone();
        url.set_query(None);
        url.set_fragment(None);
        !asset
            .metadata
            .get("download.url")
            .and_then(|v| v.as_str())
            .is_some_and(|saved| saved != url.as_str())
            && !asset
                .metadata
                .get("download.quality")
                .and_then(|v| serde_json::from_value::<DownloadQuality>(v.clone()).ok())
                .is_some_and(|saved| saved != self.quality)
            && !self.checksum.as_ref().is_some_and(|checksum| {
                asset
                    .content_hash
                    .as_deref()
                    .is_none_or(|hash| normalize_checksum(hash) != *checksum)
            })
    }

    pub(super) fn record(&self, asset: &mut Asset) {
        asset.metadata.insert(SELECTION_KEY.into(), json!(self));
    }
}

fn normalize_checksum(value: &str) -> String {
    value
        .strip_prefix("sha256:")
        .unwrap_or(value)
        .to_ascii_lowercase()
}

pub(super) fn is_legacy_low_res_unsplash(asset: &Asset) -> bool {
    asset.source_plugin_id.as_deref() == Some("org.wallpaper.source.unsplash")
        && asset.width.max(asset.height) <= 1080
        && asset
            .metadata
            .get("download.url")
            .and_then(|v| v.as_str())
            .is_some_and(|u| u.starts_with("https://images.unsplash.com/photo-"))
        && asset
            .metadata
            .get("download.unsplash_upgraded")
            .and_then(|v| v.as_bool())
            != Some(true)
}

pub(super) struct DownloadCache<'a> {
    pub database: &'a Database,
    pub instance_id: &'a str,
    pub content_id: &'a str,
    pub quality: DownloadQuality,
    pub max_bytes: u64,
}

pub(super) struct ImportOutcome {
    pub asset: Asset,
    #[cfg(test)]
    pub reused: bool,
}

#[derive(Debug)]
pub(super) enum ImportError {
    Download(HostError),
    Storage(StorageError),
}

impl From<StorageError> for ImportError {
    fn from(error: StorageError) -> Self {
        Self::Storage(error)
    }
}

pub(super) struct PendingImport<'a> {
    item: &'a WallpaperItem,
    selection: Selection,
}

impl DownloadCache<'_> {
    pub fn lookup<'a>(
        &self,
        item: &'a WallpaperItem,
    ) -> Result<Result<ImportOutcome, PendingImport<'a>>, ImportError> {
        let variant = choose_variant(&item.variants, self.max_bytes, self.quality)
            .ok_or(ImportError::Download(HostError::NoUsableVariant))?;
        let selection = Selection::new(variant, self.quality);
        if let Some(mut asset) = self
            .database
            .asset_by_source_instance(self.instance_id, &item.id)?
            && asset.is_available()
            && selection.matches(&asset, variant)
        {
            let mut changed = false;
            if !asset.metadata.contains_key(SELECTION_KEY) {
                selection.record(&mut asset);
                changed = true;
            }
            if !asset.metadata.contains_key("download.direct_url")
                && let Some(direct_url) = wallpaper_source_host::sanitized_direct_url(&variant.url)
            {
                asset
                    .metadata
                    .insert("download.direct_url".into(), json!(direct_url));
                changed = true;
            }
            if reconcile_refreshed_item_metadata(&mut asset, item) {
                changed = true;
            }
            if changed {
                self.database.upsert_asset(&asset)?;
            }
            return Ok(Ok(ImportOutcome {
                asset,
                #[cfg(test)]
                reused: true,
            }));
        }
        Ok(Err(PendingImport { item, selection }))
    }

    #[cfg(test)]
    pub fn commit(
        &self,
        pending: PendingImport<'_>,
        asset: Asset,
    ) -> Result<ImportOutcome, ImportError> {
        let mut outcomes = self.commit_batch(vec![(pending, asset)])?;
        Ok(outcomes.pop().expect("single batch item produces outcome"))
    }

    pub fn commit_batch(
        &self,
        items: Vec<(PendingImport<'_>, Asset)>,
    ) -> Result<Vec<ImportOutcome>, ImportError> {
        if items.is_empty() {
            return Ok(Vec::new());
        }
        let mut prepared = Vec::with_capacity(items.len());
        for (pending, mut asset) in items {
            // Preserve the existing per-instance content identity and byte-hash
            // deduplication. Changed bytes get a new row; old files, favorites and
            // history remain valid even after the source item points to the new row.
            let identity = format!(
                "source-instance:{}:{}",
                self.instance_id,
                asset.content_hash.as_deref().unwrap_or(&pending.item.id)
            );
            asset.id = Uuid::new_v5(&Uuid::NAMESPACE_URL, identity.as_bytes());
            asset
                .metadata
                .insert("source_instance_id".into(), json!(self.instance_id));
            asset
                .metadata
                .insert("source_content_id".into(), json!(self.content_id));
            pending.selection.record(&mut asset);
            prepared.push((pending.item.id.as_str(), asset));
        }
        self.database.with_transaction(|database| {
            for (item_id, asset) in &prepared {
                database.upsert_asset(asset)?;
                database.link_source_asset(self.instance_id, item_id, asset.id)?;
            }
            Ok(())
        })?;
        Ok(prepared
            .into_iter()
            .map(|(_, asset)| ImportOutcome {
                asset,
                #[cfg(test)]
                reused: false,
            })
            .collect())
    }

    #[cfg(test)]
    pub fn import(
        &self,
        item: &WallpaperItem,
        download: impl FnOnce() -> Result<Asset, HostError>,
    ) -> Result<ImportOutcome, ImportError> {
        match self.lookup(item)? {
            Ok(reused) => Ok(reused),
            Err(pending) => {
                let asset = download().map_err(ImportError::Download)?;
                self.commit(pending, asset)
            }
        }
    }
}

fn reconcile_refreshed_item_metadata(asset: &mut Asset, item: &WallpaperItem) -> bool {
    let mut candidate = asset.clone();
    candidate.source_page_url = Some(item.source_page_url.to_string());
    candidate.title = item.title.clone().or_else(|| asset.title.clone());
    candidate.description = item.description.clone();
    wallpaper_core::metadata_cleanup::sanitize_asset_metadata(&mut candidate);

    let mut changed = false;
    let current_title_dirty = asset
        .title
        .as_deref()
        .is_some_and(wallpaper_core::metadata_cleanup::is_dirty_technical_metadata);
    if (asset.title.is_none() || current_title_dirty) && candidate.title.is_some()
        || (candidate.title.is_some() && item.title.is_some() && candidate.title != asset.title)
    {
        asset.title = candidate.title.clone();
        changed = true;
    }
    let current_desc_dirty = asset
        .description
        .as_deref()
        .is_some_and(wallpaper_core::metadata_cleanup::is_dirty_technical_metadata);
    let current_desc_dup = match (&asset.title, &asset.description) {
        (Some(title), Some(desc)) => title.trim().eq_ignore_ascii_case(desc.trim()),
        _ => false,
    };
    if (current_desc_dirty || current_desc_dup || candidate.description != asset.description)
        && (item.description.is_some() || current_desc_dirty || current_desc_dup)
    {
        asset.description = candidate.description;
        changed = true;
    }
    if asset.source_plugin_id.as_deref() == Some("org.wallpaper.source.wallhaven") {
        if item.description.is_none()
            && asset
                .description
                .as_deref()
                .is_some_and(|desc| matches!(desc.trim(), "general" | "anime" | "people"))
        {
            asset.description = None;
            changed = true;
        }
        if item.attribution.is_none()
            && asset.attribution.as_ref().is_some_and(|attr| {
                attr.author.is_none()
                    && attr.license.is_none()
                    && attr.text.as_deref() == Some("Source: Wallhaven")
            })
        {
            asset.attribution = None;
            changed = true;
        }
    }
    if !item.tags.is_empty() && asset.tags != item.tags {
        asset.tags = item.tags.clone();
        changed = true;
    }
    if wallpaper_core::metadata_cleanup::sanitize_asset_metadata(asset) {
        changed = true;
    }
    changed
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Utc;
    use std::collections::BTreeMap;
    use tempfile::TempDir;
    use wallpaper_core::{AssetKind, ContentRating, HistoryEvent, SourceInstance};

    struct Fixture {
        dir: TempDir,
        database: Database,
    }

    impl Fixture {
        fn new() -> Self {
            let database = Database::in_memory().unwrap();
            database
                .upsert_source_instance(&SourceInstance {
                    id: "source".into(),
                    plugin_id: "org.example.source.photos".into(),
                    name: "Photos".into(),
                    plugin_version: "1.0.0".into(),
                    enabled: true,
                    use_proxy: false,
                    config_schema_version: 1,
                    config: BTreeMap::new(),
                    updated_at: Utc::now(),
                    deleted_at: None,
                })
                .unwrap();
            Self {
                dir: tempfile::tempdir().unwrap(),
                database,
            }
        }

        fn cache(&self, quality: DownloadQuality) -> DownloadCache<'_> {
            DownloadCache {
                database: &self.database,
                instance_id: "source",
                content_id: "content",
                quality,
                max_bytes: 100_000,
            }
        }

        fn asset(&self, hash: &str) -> Asset {
            let path = self.dir.path().join(format!("{hash}.png"));
            std::fs::write(&path, hash.as_bytes()).unwrap();
            Asset {
                id: Uuid::new_v4(),
                kind: AssetKind::Local,
                content_hash: Some(hash.into()),
                local_path: Some(path),
                source_plugin_id: Some("org.example.source.photos".into()),
                source_item_id: Some("photo".into()),
                source_page_url: None,
                title: Some("Photo".into()),
                description: None,
                width: 100,
                height: 100,
                mime_type: Some("image/png".into()),
                tags: vec![],
                content_rating: ContentRating::Safe,
                attribution: None,
                metadata: BTreeMap::new(),
                created_at: Utc::now(),
                updated_at: Utc::now(),
                deleted_at: None,
                hidden_at: None,
            }
        }
    }

    fn item(url: &str) -> WallpaperItem {
        WallpaperItem {
            id: "photo".into(),
            title: None,
            description: None,
            author: None,
            source_page_url: "https://photos.example/photo".parse().unwrap(),
            license: None,
            attribution: None,
            published_at: None,
            tags: vec![],
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            location: None,
            metadata: BTreeMap::new(),
            variants: vec![WallpaperVariant {
                url: url.parse().unwrap(),
                mime_type: None,
                width: None,
                height: None,
                file_size: None,
                checksum: None,
            }],
        }
    }

    #[test]
    fn identical_selection_hits_cache_even_when_provider_resolves_another_url() {
        let f = Fixture::new();
        let item = item("https://photos.example/original?size=full");
        let cache = f.cache(DownloadQuality::Original);
        let mut downloaded = f.asset("old");
        downloaded
            .metadata
            .insert("download.url".into(), json!("https://cdn.example/resolved"));
        let first = cache.import(&item, || Ok(downloaded)).unwrap();
        let hit = cache
            .import(&item, || panic!("unchanged selection must not download"))
            .unwrap();
        assert!(hit.reused);
        assert_eq!(hit.asset.id, first.asset.id);
        assert_eq!(
            hit.asset.metadata["download.url"],
            "https://cdn.example/resolved"
        );
        assert!(
            !hit.asset.metadata[SELECTION_KEY]
                .to_string()
                .contains("size=full")
        );
    }

    #[test]
    fn changed_url_replaces_only_source_link_and_preserves_old_favorite_and_history() {
        let f = Fixture::new();
        let cache = f.cache(DownloadQuality::Original);
        let old = cache
            .import(&item("https://photos.example/thumbnail.png"), || {
                Ok(f.asset("old"))
            })
            .unwrap()
            .asset;
        f.database.set_favorite(old.id, true).unwrap();
        f.database
            .record_history(&HistoryEvent {
                id: Uuid::new_v4(),
                asset_id: old.id,
                display_id: Some("primary".into()),
                rule_id: None,
                applied_at: Utc::now(),
                succeeded: true,
                error_code: None,
            })
            .unwrap();
        let refreshed = cache
            .import(&item("https://photos.example/original.jpg"), || {
                Ok(f.asset("new"))
            })
            .unwrap();
        assert!(!refreshed.reused);
        assert_ne!(refreshed.asset.id, old.id);
        assert_eq!(
            f.database
                .asset_by_source_instance("source", "photo")
                .unwrap()
                .unwrap()
                .id,
            refreshed.asset.id
        );
        assert!(f.database.asset(old.id).unwrap().unwrap().is_available());
        assert_eq!(f.database.favorites().unwrap()[0].asset_id, old.id);
        assert!(f.database.favorites().unwrap()[0].deleted_at.is_none());
        assert_eq!(f.database.history(10).unwrap()[0].asset_id, old.id);
        assert!(old.local_path.unwrap().is_file());
    }

    #[test]
    fn failed_refresh_leaves_original_source_association_and_bytes_available() {
        let f = Fixture::new();
        let cache = f.cache(DownloadQuality::Original);
        let old = cache
            .import(&item("https://photos.example/small.png"), || {
                Ok(f.asset("old"))
            })
            .unwrap()
            .asset;
        let result = cache.import(&item("https://photos.example/full.png"), || {
            Err(HostError::HttpStatus(503))
        });
        assert!(matches!(
            result,
            Err(ImportError::Download(HostError::HttpStatus(503)))
        ));
        assert_eq!(
            f.database
                .asset_by_source_instance("source", "photo")
                .unwrap()
                .unwrap(),
            old
        );
        assert!(old.local_path.unwrap().is_file());
    }

    #[test]
    fn quality_change_and_query_rendition_change_each_refresh_once() {
        let f = Fixture::new();
        let first = item("https://photos.example/image?w=100");
        f.cache(DownloadQuality::Original)
            .import(&first, || Ok(f.asset("original")))
            .unwrap();
        let balanced = f.cache(DownloadQuality::Balanced);
        assert!(
            !balanced
                .import(&first, || Ok(f.asset("balanced")))
                .unwrap()
                .reused
        );
        assert!(
            balanced
                .import(&first, || panic!("quality is now current"))
                .unwrap()
                .reused
        );
        let changed = item("https://photos.example/image?w=200");
        assert!(
            !balanced
                .import(&changed, || Ok(f.asset("larger")))
                .unwrap()
                .reused
        );
        assert!(
            balanced
                .import(&changed, || panic!("query identity is now current"))
                .unwrap()
                .reused
        );
    }

    #[test]
    fn legacy_same_url_missing_new_records_is_adopted_without_repeat_downloads() {
        let f = Fixture::new();
        let cache = f.cache(DownloadQuality::Original);
        let item = item("https://photos.example/original");
        let mut legacy = f.asset("legacy");
        legacy
            .metadata
            .insert("download.url".into(), json!(item.variants[0].url));
        f.database.upsert_asset(&legacy).unwrap();
        f.database
            .link_source_asset("source", &item.id, legacy.id)
            .unwrap();
        for _ in 0..2 {
            let hit = cache
                .import(&item, || {
                    panic!("missing identity/quality is not a changed URL")
                })
                .unwrap();
            assert!(hit.reused);
            assert_eq!(hit.asset.id, legacy.id);
            assert!(hit.asset.metadata.contains_key(SELECTION_KEY));
        }
    }

    #[test]
    fn legacy_known_url_quality_or_checksum_changes_cannot_hit_cache() {
        for field in ["url", "quality", "checksum"] {
            let f = Fixture::new();
            let mut item = item("https://photos.example/full");
            let mut legacy = f.asset("legacy");
            legacy.metadata.insert(
                "download.url".into(),
                json!(if field == "url" {
                    "https://photos.example/small"
                } else {
                    "https://photos.example/full"
                }),
            );
            if field == "quality" {
                legacy
                    .metadata
                    .insert("download.quality".into(), json!("space_saver"));
            }
            if field == "checksum" {
                item.variants[0].checksum = Some("sha256:different".into());
            }
            f.database.upsert_asset(&legacy).unwrap();
            f.database
                .link_source_asset("source", &item.id, legacy.id)
                .unwrap();
            let outcome = f
                .cache(DownloadQuality::Original)
                .import(&item, || Ok(f.asset("new")))
                .unwrap();
            assert!(!outcome.reused, "{field}");
        }
    }

    #[test]
    fn commit_batch_persists_multiple_assets_in_single_transaction() {
        let f = Fixture::new();
        let cache = f.cache(DownloadQuality::Original);
        let first = WallpaperItem {
            id: "batch-1".into(),
            title: None,
            description: None,
            source_page_url: url::Url::parse("https://photos.example/1").unwrap(),
            published_at: None,
            variants: vec![WallpaperVariant {
                url: url::Url::parse("https://photos.example/1.jpg").unwrap(),
                mime_type: Some("image/jpeg".into()),
                width: Some(1920),
                height: Some(1080),
                file_size: None,
                checksum: None,
            }],
            tags: Vec::new(),
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            author: None,
            license: None,
            attribution: None,
            location: None,
            metadata: Default::default(),
        };
        let mut second = first.clone();
        second.id = "batch-2".into();
        second.variants[0].url = url::Url::parse("https://photos.example/2.jpg").unwrap();

        let Err(p1) = cache.lookup(&first).unwrap() else {
            panic!("expected pending");
        };
        let Err(p2) = cache.lookup(&second).unwrap() else {
            panic!("expected pending");
        };
        let outcomes = cache
            .commit_batch(vec![(p1, f.asset("h1")), (p2, f.asset("h2"))])
            .unwrap();
        assert_eq!(outcomes.len(), 2);
        assert!(cache.lookup(&first).unwrap().is_ok());
        assert!(cache.lookup(&second).unwrap().is_ok());
    }

    #[test]
    fn lookup_reconciles_cleaner_refreshed_metadata_on_reused_asset() {
        let f = Fixture::new();
        let cache = f.cache(DownloadQuality::Original);
        let url_page =
            url::Url::parse("https://unsplash.com/photos/misty-alpine-valley-abc12345").unwrap();
        let mut item = WallpaperItem {
            id: "clean-1".into(),
            title: Some("SIMPLE = T / FITS header BITPIX = -32".into()),
            description: Some("SIMPLE = T / FITS header BITPIX = -32".into()),
            source_page_url: url_page.clone(),
            published_at: None,
            variants: vec![WallpaperVariant {
                url: url::Url::parse("https://photos.example/clean-1.jpg").unwrap(),
                mime_type: Some("image/jpeg".into()),
                width: Some(1920),
                height: Some(1080),
                file_size: None,
                checksum: None,
            }],
            tags: Vec::new(),
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            author: None,
            license: None,
            attribution: None,
            location: None,
            metadata: Default::default(),
        };
        let mut asset = f.asset("h-clean");
        asset.source_page_url = Some(url_page.to_string());
        cache.import(&item, || Ok(asset)).unwrap();

        item.title = Some("Misty Alpine Valley".into());
        item.description = Some("Soft morning fog over an alpine ridge.".into());
        let Ok(outcome) = cache.lookup(&item).unwrap() else {
            panic!("expected reused outcome");
        };
        assert!(outcome.reused);
        assert_eq!(outcome.asset.title.as_deref(), Some("Misty Alpine Valley"));
        assert_eq!(
            outcome.asset.description.as_deref(),
            Some("Soft morning fog over an alpine ridge.")
        );
    }
}
