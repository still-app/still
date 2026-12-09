use std::fs::{self, OpenOptions};
use std::io::{BufWriter, Cursor, Write};
use std::path::{Path, PathBuf};

use chrono::Utc;
use image::{
    DynamicImage, GenericImageView, ImageFormat, ImageReader, codecs::jpeg::JpegEncoder,
    imageops::FilterType,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;
use wallpaper_core::{Asset, AssetKind, Attribution, ContentRating};
use wallpaper_plugin_sdk::{WallpaperItem, WallpaperVariant};

use crate::HostError;

pub const DEFAULT_MAX_DOWNLOAD_BYTES: u64 = 50 * 1024 * 1024;
pub const DEFAULT_THUMBNAIL_MAX_EDGE: u32 = 1280;
const THUMBNAIL_JPEG_QUALITY: u8 = 88;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImportOptions {
    pub cache_dir: PathBuf,
    #[serde(default = "default_download_limit")]
    pub max_download_bytes: u64,
    #[serde(default)]
    pub quality: DownloadQuality,
    #[serde(default)]
    pub thumbnail_dir: Option<PathBuf>,
    #[serde(default = "default_thumbnail_max_edge")]
    pub thumbnail_max_edge: u32,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DownloadQuality {
    #[default]
    Original,
    Balanced,
    SpaceSaver,
    Preview,
}

fn default_download_limit() -> u64 {
    DEFAULT_MAX_DOWNLOAD_BYTES
}

fn default_thumbnail_max_edge() -> u32 {
    DEFAULT_THUMBNAIL_MAX_EDGE
}

impl ImportOptions {
    pub fn new(cache_dir: impl Into<PathBuf>) -> Self {
        Self {
            cache_dir: cache_dir.into(),
            max_download_bytes: DEFAULT_MAX_DOWNLOAD_BYTES,
            quality: DownloadQuality::Original,
            thumbnail_dir: None,
            thumbnail_max_edge: DEFAULT_THUMBNAIL_MAX_EDGE,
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
    if quality == DownloadQuality::Preview {
        let known = eligible
            .iter()
            .copied()
            .filter_map(|variant| {
                variant_long_edge(variant).map(|edge| (variant, edge, variant_score(variant)))
            })
            .collect::<Vec<_>>();
        let picked = known
            .iter()
            .filter(|(_, edge, _)| *edge >= 1920)
            .min_by_key(|(_, edge, score)| (*edge, *score))
            .map(|(variant, _, _)| *variant)
            .or_else(|| {
                known
                    .into_iter()
                    .max_by_key(|(_, edge, score)| (*edge, *score))
                    .map(|(variant, _, _)| variant)
            });
        if let Some(variant) = picked {
            return Some(variant);
        }
        return eligible.last().copied();
    }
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
        let has_unbounded = eligible
            .iter()
            .any(|variant| variant.width.is_none() && variant.height.is_none());
        // Prefer the smallest provided rendition that reaches the desired
        // long edge. Only fall back to a smaller known rendition when no
        // unbounded/original variant is offered (e.g. Bing UHD has unknown dims).
        let picked = known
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
                (!has_unbounded)
                    .then(|| {
                        known.into_iter().max_by_key(|variant| {
                            (
                                variant.width.unwrap().max(variant.height.unwrap()),
                                variant_score(variant),
                            )
                        })
                    })
                    .flatten()
            });
        if let Some(variant) = picked {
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
    let mut reader = ImageReader::with_format(Cursor::new(body), format);
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(32_768);
    limits.max_image_height = Some(32_768);
    limits.max_alloc = Some(768 * 1024 * 1024);
    reader.limits(limits);
    let image = reader
        .decode()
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
    if let Some(direct_url) = sanitized_direct_url(download_url) {
        metadata.insert("download.direct_url".into(), serde_json::json!(direct_url));
    }
    metadata.insert(
        "download.quality".into(),
        serde_json::to_value(options.quality).unwrap_or_default(),
    );
    metadata.insert("download.bytes".into(), serde_json::json!(body.len()));
    if let Some(best_original) = choose_variant(
        &item.variants,
        options.max_download_bytes,
        DownloadQuality::Original,
    ) && best_original.url != variant.url
        && (options.quality != DownloadQuality::Original
            || variant_score(best_original) > variant_score(variant))
    {
        metadata.insert("download.is_preview".into(), serde_json::Value::Bool(true));
        metadata.insert(
            "download.original".into(),
            serde_json::json!({
                "url": best_original.url.as_str(),
                "width": best_original.width,
                "height": best_original.height,
                "mime_type": best_original.mime_type,
                "file_size": best_original.file_size,
                "checksum": best_original.checksum,
            }),
        );
    }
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
    if let Some(thumbnail_dir) = &options.thumbnail_dir
        && let Some(thumb) = write_thumbnail_from_image(
            thumbnail_dir,
            &hash,
            &image,
            options.thumbnail_max_edge.max(1),
        )
    {
        metadata.insert(
            "thumbnail_path".into(),
            serde_json::json!(thumb.to_string_lossy().to_string()),
        );
    }
    Ok(Asset {
        id: Uuid::new_v5(&Uuid::NAMESPACE_URL, hash.as_bytes()),
        kind: AssetKind::Remote,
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

const SENSITIVE_QUERY_KEYS: &[&str] = &[
    "api_key",
    "apikey",
    "token",
    "access_token",
    "auth",
    "authorization",
    "key",
    "secret",
    "password",
    "pass",
    "sig",
    "signature",
    "client_secret",
    "x-amz-signature",
    "x-amz-credential",
    "x-amz-security-token",
    "ixid",
    "ixlib",
];

/// Returns a sanitized direct download URL preserving non-sensitive rendition
/// query parameters (e.g. Bing `id=..._UHD.jpg` or Unsplash `fm`/`w`/`fit`)
/// while stripping credentials and fragment identifiers.
pub fn sanitized_direct_url(url: &Url) -> Option<String> {
    if !matches!(url.scheme(), "http" | "https") {
        return None;
    }
    let host = url.host_str()?.trim();
    if host.is_empty() {
        return None;
    }
    let mut cleaned = url.clone();
    let _ = cleaned.set_username("");
    let _ = cleaned.set_password(None);
    cleaned.set_fragment(None);
    let safe_pairs: Vec<(String, String)> = cleaned
        .query_pairs()
        .filter(|(k, _)| {
            let lower = k.to_ascii_lowercase();
            !SENSITIVE_QUERY_KEYS.contains(&lower.as_str())
        })
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    if safe_pairs.is_empty() {
        cleaned.set_query(None);
    } else {
        let mut qp = cleaned.query_pairs_mut();
        qp.clear();
        for (k, v) in safe_pairs {
            qp.append_pair(&k, &v);
        }
    }
    Some(cleaned.to_string())
}

fn variant_long_edge(variant: &WallpaperVariant) -> Option<u32> {
    match (variant.width, variant.height) {
        (Some(w), Some(h)) if w > 0 && h > 0 => Some(w.max(h)),
        (Some(edge), None) | (None, Some(edge)) if edge > 0 => Some(edge),
        _ => None,
    }
}

pub fn variant_score(variant: &WallpaperVariant) -> u64 {
    match (variant.width, variant.height) {
        (Some(width), Some(height)) if width > 0 && height > 0 => {
            u64::from(width) * u64::from(height)
        }
        // Only truly unbounded (unknown-dimension) variants represent an
        // unscaled original (e.g. Bing UHD, NASA APOD, ArtStation /large/).
        (None, None) => u64::MAX,
        // Partially-known single-axis renditions (e.g. width=Some(1080), height=None)
        // estimate pixel area rather than beating known 4K originals.
        (Some(edge), None) | (None, Some(edge)) if edge > 0 => u64::from(edge) * u64::from(edge),
        _ => 0,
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
        file.flush().map_err(|source| HostError::Io {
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

fn write_thumbnail_from_image(
    thumbnails_dir: &Path,
    key: &str,
    decoded: &DynamicImage,
    max_edge: u32,
) -> Option<PathBuf> {
    let trimmed = key.trim();
    let safe = if !trimmed.is_empty()
        && trimmed.len() <= 64
        && trimmed
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        trimmed.to_ascii_lowercase()
    } else {
        format!("{:x}", Sha256::digest(trimmed.as_bytes()))
    };
    let target = thumbnails_dir.join(format!("src-{safe}.jpg"));
    if fs::metadata(&target).is_ok_and(|meta| meta.is_file() && meta.len() > 0) {
        return Some(target);
    }
    if fs::create_dir_all(thumbnails_dir).is_err() {
        return None;
    }
    let rgb = if decoded.width() > max_edge || decoded.height() > max_edge {
        decoded
            .resize(max_edge, max_edge, FilterType::CatmullRom)
            .into_rgb8()
    } else {
        decoded.to_rgb8()
    };
    let temp_path = thumbnails_dir.join(format!(".tmp-{}.jpg", Uuid::new_v4()));
    let encoded = fs::File::create(&temp_path).ok().is_some_and(|file| {
        let mut writer = BufWriter::new(file);
        JpegEncoder::new_with_quality(&mut writer, THUMBNAIL_JPEG_QUALITY)
            .encode(
                rgb.as_raw(),
                rgb.width(),
                rgb.height(),
                image::ExtendedColorType::Rgb8,
            )
            .is_ok()
            && writer.flush().is_ok()
    });
    if !encoded {
        let _ = fs::remove_file(&temp_path);
        return None;
    }
    if fs::rename(&temp_path, &target).is_err() {
        let _ = fs::remove_file(&temp_path);
        return fs::metadata(&target)
            .is_ok_and(|meta| meta.is_file() && meta.len() > 0)
            .then_some(target);
    }
    Some(target)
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

    #[test]
    fn choose_variant_retains_unbounded_original_under_balanced_when_known_is_smaller() {
        let uhd = WallpaperVariant {
            url: Url::parse("https://www.bing.com/photo_UHD.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: None,
            height: None,
            file_size: None,
            checksum: None,
        };
        let hd = WallpaperVariant {
            url: Url::parse("https://www.bing.com/photo_1920x1080.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(1920),
            height: Some(1080),
            file_size: None,
            checksum: None,
        };
        let variants = [uhd.clone(), hd.clone()];
        let balanced = choose_variant(
            &variants,
            DEFAULT_MAX_DOWNLOAD_BYTES,
            DownloadQuality::Balanced,
        )
        .unwrap();
        assert_eq!(balanced.url, uhd.url);
        let saver = choose_variant(
            &variants,
            DEFAULT_MAX_DOWNLOAD_BYTES,
            DownloadQuality::SpaceSaver,
        )
        .unwrap();
        assert_eq!(saver.url, hd.url);
    }

    #[test]
    fn materialize_asset_writes_thumbnail_in_single_pass_when_configured() {
        let dir = tempdir().unwrap();
        let thumb_dir = dir.path().join("thumbs");
        let mut png_bytes = Cursor::new(Vec::new());
        ImageBuffer::<Rgb<u8>, _>::from_pixel(16, 12, Rgb([20, 40, 80]))
            .write_to(&mut png_bytes, ImageFormat::Png)
            .unwrap();
        let url = Url::parse("https://example.com/photo.png").unwrap();
        let variant = WallpaperVariant {
            url: url.clone(),
            width: Some(16),
            height: Some(12),
            mime_type: Some("image/png".into()),
            file_size: None,
            checksum: None,
        };
        let item = WallpaperItem {
            id: "item-thumb".into(),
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
        let mut options = ImportOptions::new(dir.path().join("cache"));
        options.thumbnail_dir = Some(thumb_dir.clone());
        let asset = materialize_asset(
            "org.wallpaper.source.test".into(),
            &item,
            &variant,
            &url,
            &options,
            png_bytes.get_ref(),
        )
        .unwrap();
        let thumb_path = asset
            .metadata
            .get("thumbnail_path")
            .and_then(|v| v.as_str())
            .expect("thumbnail_path should be populated");
        assert!(Path::new(thumb_path).is_file());
        assert!(Path::new(thumb_path).starts_with(&thumb_dir));
    }

    #[test]
    fn choose_variant_prevents_partial_preview_from_beating_full_original_and_supports_preview_mode()
     {
        let raw = WallpaperVariant {
            url: Url::parse("https://images.unsplash.com/photo-1?raw=1").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(4000),
            height: Some(3000),
            file_size: None,
            checksum: None,
        };
        let full = WallpaperVariant {
            url: Url::parse("https://images.unsplash.com/photo-1?full=1").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(4000),
            height: Some(3000),
            file_size: None,
            checksum: None,
        };
        let fhd = WallpaperVariant {
            url: Url::parse("https://images.unsplash.com/photo-1?w=1920").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(1920),
            height: Some(1280),
            file_size: None,
            checksum: None,
        };
        let regular = WallpaperVariant {
            url: Url::parse("https://images.unsplash.com/photo-1?w=1080").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(1080),
            height: None,
            file_size: None,
            checksum: None,
        };
        let variants = [raw.clone(), full, fhd.clone(), regular];
        let orig = choose_variant(
            &variants,
            DEFAULT_MAX_DOWNLOAD_BYTES,
            DownloadQuality::Original,
        )
        .unwrap();
        assert_eq!(orig.url, raw.url);

        let prev = choose_variant(
            &variants,
            DEFAULT_MAX_DOWNLOAD_BYTES,
            DownloadQuality::Preview,
        )
        .unwrap();
        assert_eq!(prev.url, fhd.url);

        // Bing UHD + HD under Preview picks HD 1920x1080.
        let uhd = WallpaperVariant {
            url: Url::parse("https://www.bing.com/photo_UHD.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: None,
            height: None,
            file_size: None,
            checksum: None,
        };
        let hd = WallpaperVariant {
            url: Url::parse("https://www.bing.com/photo_1920x1080.jpg").unwrap(),
            mime_type: Some("image/jpeg".into()),
            width: Some(1920),
            height: Some(1080),
            file_size: None,
            checksum: None,
        };
        let bing_variants = [uhd, hd.clone()];
        let bing_prev = choose_variant(
            &bing_variants,
            DEFAULT_MAX_DOWNLOAD_BYTES,
            DownloadQuality::Preview,
        )
        .unwrap();
        assert_eq!(bing_prev.url, hd.url);
    }

    #[test]
    fn materialize_asset_in_preview_quality_records_download_original_metadata() {
        let dir = tempdir().unwrap();
        let mut png_bytes = Cursor::new(Vec::new());
        ImageBuffer::<Rgb<u8>, _>::from_pixel(16, 12, Rgb([20, 40, 80]))
            .write_to(&mut png_bytes, ImageFormat::Png)
            .unwrap();
        let orig = WallpaperVariant {
            url: Url::parse("https://example.com/photo-raw.png").unwrap(),
            width: Some(4000),
            height: Some(3000),
            mime_type: Some("image/png".into()),
            file_size: Some(4_000_000),
            checksum: None,
        };
        let prev = WallpaperVariant {
            url: Url::parse("https://example.com/photo-1080.png").unwrap(),
            width: Some(1080),
            height: Some(810),
            mime_type: Some("image/png".into()),
            file_size: None,
            checksum: None,
        };
        let item = WallpaperItem {
            id: "item-prev".into(),
            title: Some("Sample".into()),
            description: None,
            source_page_url: Url::parse("https://example.com/page").unwrap(),
            published_at: None,
            variants: vec![orig.clone(), prev.clone()],
            tags: Vec::new(),
            content_rating: wallpaper_plugin_sdk::ContentRating::Safe,
            author: None,
            license: None,
            attribution: None,
            location: None,
            metadata: BTreeMap::new(),
        };
        let mut options = ImportOptions::new(dir.path().join("cache"));
        options.quality = DownloadQuality::Preview;
        let asset = materialize_asset(
            "org.wallpaper.source.test".into(),
            &item,
            &prev,
            &prev.url,
            &options,
            png_bytes.get_ref(),
        )
        .unwrap();
        assert_eq!(
            asset.metadata.get("download.is_preview"),
            Some(&serde_json::json!(true))
        );
        let original = asset
            .metadata
            .get("download.original")
            .and_then(|v| v.as_object())
            .expect("download.original metadata present");
        assert_eq!(
            original.get("url").and_then(|v| v.as_str()),
            Some("https://example.com/photo-raw.png")
        );
        assert_eq!(original.get("width").and_then(|v| v.as_u64()), Some(4000));
    }

    #[test]
    fn sanitized_direct_url_preserves_rendition_params_and_strips_secrets() {
        let bing =
            Url::parse("https://www.bing.com/th?id=OHR.Alps_EN-US_UHD.jpg&rf=LaDigue_UHD.jpg#top")
                .unwrap();
        assert_eq!(
            sanitized_direct_url(&bing).as_deref(),
            Some("https://www.bing.com/th?id=OHR.Alps_EN-US_UHD.jpg&rf=LaDigue_UHD.jpg")
        );

        let with_secret =
            Url::parse("https://user:pass@cdn.example.com/img?api_key=secret&id=foo.jpg&token=tok")
                .unwrap();
        assert_eq!(
            sanitized_direct_url(&with_secret).as_deref(),
            Some("https://cdn.example.com/img?id=foo.jpg")
        );
    }
}
