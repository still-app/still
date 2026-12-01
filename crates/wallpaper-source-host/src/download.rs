use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use chrono::Utc;
use image::{GenericImageView, ImageFormat};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;
use wallpaper_core::{Asset, AssetKind, Attribution, ContentRating};
use wallpaper_plugin_sdk::{WallpaperItem, WallpaperVariant};

use crate::HostError;

pub const DEFAULT_MAX_DOWNLOAD_BYTES: u64 = 50 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImportOptions {
    pub cache_dir: PathBuf,
    #[serde(default = "default_download_limit")]
    pub max_download_bytes: u64,
    #[serde(default)]
    pub quality: DownloadQuality,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadQuality {
    #[default]
    Original,
    Balanced,
    SpaceSaver,
}

fn default_download_limit() -> u64 {
    DEFAULT_MAX_DOWNLOAD_BYTES
}

impl ImportOptions {
    pub fn new(cache_dir: impl Into<PathBuf>) -> Self {
        Self {
            cache_dir: cache_dir.into(),
            max_download_bytes: DEFAULT_MAX_DOWNLOAD_BYTES,
            quality: DownloadQuality::Original,
        }
    }
}

/// Select the rendition an import would download, without network requests or
/// provider download events. Callers can use this identity to validate a cache.
pub fn choose_variant(
    variants: &[WallpaperVariant],
    max_bytes: u64,
    quality: DownloadQuality,
) -> Option<&WallpaperVariant> {
    let eligible = variants
        .iter()
        .filter(|variant| variant.url.scheme() == "https")
        .filter(|variant| variant.file_size.is_none_or(|size| size <= max_bytes))
        .collect::<Vec<_>>();
    if quality != DownloadQuality::Original {
        let target = if quality == DownloadQuality::Balanced {
            2560
        } else {
            1920
        };
        let known = eligible
            .iter()
            .copied()
            .filter(|variant| {
                matches!((variant.width, variant.height), (Some(w), Some(h)) if w > 0 && h > 0)
            })
            .collect::<Vec<_>>();
        // Prefer the smallest provided rendition that reaches the desired
        // long edge. Otherwise use the largest available known rendition.
        if let Some(variant) = known
            .iter()
            .copied()
            .filter(|variant| variant.width.unwrap().max(variant.height.unwrap()) >= target)
            .min_by_key(|variant| {
                (
                    variant.width.unwrap().max(variant.height.unwrap()),
                    variant_score(variant),
                )
            })
            .or_else(|| {
                known.into_iter().max_by_key(|variant| {
                    (
                        variant.width.unwrap().max(variant.height.unwrap()),
                        variant_score(variant),
                    )
                })
            })
        {
            return Some(variant);
        }
    }
    eligible.into_iter().fold(None, |best, candidate| {
        let candidate_score = variant_score(candidate);
        match best {
            Some(current) if variant_score(current) >= candidate_score => Some(current),
            _ => Some(candidate),
        }
    })
}

pub(crate) fn materialize_asset(
    manifest_id: String,
    item: &WallpaperItem,
    variant: &WallpaperVariant,
    download_url: &Url,
    options: &ImportOptions,
    body: &[u8],
) -> Result<Asset, HostError> {
    let format =
        image::guess_format(body).map_err(|error| HostError::InvalidImage(error.to_string()))?;
    let (extension, mime_type) = supported_format(format)?;
    let image = image::load_from_memory_with_format(body, format)
        .map_err(|error| HostError::InvalidImage(error.to_string()))?;
    let (width, height) = image.dimensions();
    if width == 0 || height == 0 {
        return Err(HostError::InvalidImage("zero-sized image".into()));
    }
    let palette = wallpaper_core::extract_palette(&image);

    let hash = hex::encode(Sha256::digest(body));
    verify_checksum(variant, &hash)?;
    fs::create_dir_all(&options.cache_dir).map_err(|source| HostError::Io {
        path: options.cache_dir.clone(),
        source,
    })?;
    let destination = options.cache_dir.join(format!("{hash}.{extension}"));
    if !destination.is_file() {
        atomic_write(&destination, body)?;
    }
    let destination =
        wallpaper_core::clean_windows_path(destination.canonicalize().map_err(|source| {
            HostError::Io {
                path: destination,
                source,
            }
        })?);
    let now = Utc::now();
    let mut metadata = item.metadata.clone();
    metadata.insert(
        "download.url".into(),
        serde_json::json!(redacted_url(download_url)),
    );
    metadata.insert(
        "download.quality".into(),
        serde_json::to_value(options.quality).unwrap_or_default(),
    );
    metadata.insert("download.bytes".into(), serde_json::json!(body.len()));
    if !palette.is_empty() {
        metadata.insert(
            "palette".into(),
            serde_json::Value::Array(palette.into_iter().map(serde_json::Value::String).collect()),
        );
    }
    if let Some(location) = &item.location {
        metadata.insert(
            "location".into(),
            serde_json::to_value(location).unwrap_or_default(),
        );
    }
    Ok(Asset {
        id: Uuid::new_v5(&Uuid::NAMESPACE_URL, hash.as_bytes()),
        kind: AssetKind::Local,
        content_hash: Some(hash),
        local_path: Some(destination),
        source_plugin_id: Some(manifest_id),
        source_item_id: Some(item.id.clone()),
        source_page_url: Some(item.source_page_url.to_string()),
        title: item.title.clone(),
        description: item.description.clone(),
        width,
        height,
        mime_type: Some(mime_type.into()),
        tags: item.tags.clone(),
        content_rating: map_rating(item.content_rating),
        attribution: Some(Attribution {
            author: item.author.as_ref().map(|author| author.name.clone()),
            author_url: item
                .author
                .as_ref()
                .and_then(|author| author.url.as_ref())
                .map(ToString::to_string),
            license: item.license.as_ref().map(|license| license.name.clone()),
            license_url: item
                .license
                .as_ref()
                .and_then(|license| license.url.as_ref())
                .map(ToString::to_string),
            text: item.attribution.clone(),
        }),
        metadata,
        created_at: now,
        updated_at: now,
        deleted_at: None,
        hidden_at: None,
    })
}

pub(crate) fn redacted_url(url: &Url) -> String {
    let mut redacted = url.clone();
    let _ = redacted.set_username("");
    let _ = redacted.set_password(None);
    redacted.set_query(None);
    redacted.set_fragment(None);
    redacted.to_string()
}

fn variant_score(variant: &WallpaperVariant) -> u64 {
    match (variant.width, variant.height) {
        (Some(width), Some(height)) => u64::from(width) * u64::from(height),
        // Plugins order variants by preference. An unbounded/original variant
        // therefore outranks known renditions while ties preserve source order.
        _ => u64::MAX,
    }
}

fn verify_checksum(variant: &WallpaperVariant, actual: &str) -> Result<(), HostError> {
    let Some(expected) = variant.checksum.as_deref() else {
        return Ok(());
    };
    let expected = expected.strip_prefix("sha256:").unwrap_or(expected);
    if expected.eq_ignore_ascii_case(actual) {
        Ok(())
    } else {
        Err(HostError::ChecksumMismatch)
    }
}

fn supported_format(format: ImageFormat) -> Result<(&'static str, &'static str), HostError> {
    match format {
        ImageFormat::Jpeg => Ok(("jpg", "image/jpeg")),
        ImageFormat::Png => Ok(("png", "image/png")),
        ImageFormat::WebP => Ok(("webp", "image/webp")),
        other => Err(HostError::InvalidImage(format!(
            "unsupported format {other:?}; expected JPEG, PNG, or WebP"
        ))),
    }
}

fn atomic_write(destination: &Path, bytes: &[u8]) -> Result<(), HostError> {
    let temporary = destination.with_extension(format!(
        "{}.part-{}",
        destination
            .extension()
            .and_then(|value| value.to_str())
            .unwrap_or("image"),
        Uuid::new_v4()
    ));
    let result = (|| {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)
            .map_err(|source| HostError::Io {
                path: temporary.clone(),
                source,
            })?;
        file.write_all(bytes).map_err(|source| HostError::Io {
            path: temporary.clone(),
            source,
        })?;
        file.sync_all().map_err(|source| HostError::Io {
            path: temporary.clone(),
            source,
        })?;
        fs::rename(&temporary, destination).map_err(|source| HostError::Io {
            path: destination.to_path_buf(),
            source,
        })
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

fn map_rating(rating: wallpaper_plugin_sdk::ContentRating) -> ContentRating {
    match rating {
        wallpaper_plugin_sdk::ContentRating::Safe => ContentRating::Safe,
        wallpaper_plugin_sdk::ContentRating::Sketchy => ContentRating::Sketchy,
        wallpaper_plugin_sdk::ContentRating::Adult => ContentRating::Adult,
        wallpaper_plugin_sdk::ContentRating::Unknown => ContentRating::Unknown,
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::io::Cursor;

    use image::{ImageBuffer, Rgb};
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn materialize_asset_extracts_hex_palette_into_metadata() {
        let dir = tempdir().unwrap();
        let mut png_bytes = Cursor::new(Vec::new());
        ImageBuffer::<Rgb<u8>, _>::from_pixel(12, 12, Rgb([48, 96, 160]))
            .write_to(&mut png_bytes, ImageFormat::Png)
            .unwrap();
        let url = Url::parse("https://example.com/photo.png").unwrap();
        let variant = WallpaperVariant {
            url: url.clone(),
            width: Some(12),
            height: Some(12),
            mime_type: Some("image/png".into()),
            file_size: None,
            checksum: None,
        };
        let item = WallpaperItem {
            id: "item-1".into(),
            title: Some("Sample".into()),
            description: None,
            source_page_url: url.clone(),
            published_at: None,
            variants: vec![variant.clone()],
            tags: Vec::new(),
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            author: None,
            license: None,
            attribution: None,
            location: None,
            metadata: BTreeMap::new(),
        };
        let asset = materialize_asset(
            "org.wallpaper.source.test".into(),
            &item,
            &variant,
            &url,
            &ImportOptions::new(dir.path()),
            png_bytes.get_ref(),
        )
        .unwrap();
        assert_eq!(
            asset.metadata.get("palette"),
            Some(&serde_json::json!(["#3060a0"]))
        );
    }
}
