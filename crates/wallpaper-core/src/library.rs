use std::fs::{self, File, Metadata};
use std::io::{BufReader, Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::UNIX_EPOCH;

use chrono::Utc;
use image::{GenericImageView, ImageReader};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use thiserror::Error;
use uuid::Uuid;
use walkdir::WalkDir;

use crate::{Asset, AssetKind, ContentRating, extract_palette};

pub const FILE_SIZE_METADATA_KEY: &str = "file.size";
pub const FILE_MTIME_MS_METADATA_KEY: &str = "file.mtime_ms";
pub const PALETTE_METADATA_KEY: &str = "palette";
const SINGLE_READ_MAX_BYTES: u64 = 64 * 1024 * 1024;

#[derive(Debug, Error)]
pub enum LibraryError {
    #[error("path does not exist: {0}")]
    MissingPath(PathBuf),
    #[error("failed to read {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("failed to decode image metadata for {path}: {message}")]
    InvalidImage { path: PathBuf, message: String },
}

#[derive(Debug, Clone)]
pub struct DiscoveredAsset {
    pub asset: Asset,
    pub file_size: u64,
    pub unchanged: bool,
}

pub fn scan_path(root: &Path) -> Result<Vec<DiscoveredAsset>, LibraryError> {
    scan_path_with_existing(root, |_| None)
}

struct PendingScanFile {
    slot: usize,
    path: PathBuf,
    canonical_path: PathBuf,
    file_size: u64,
    mtime_ms: Option<i64>,
    existing: Option<Asset>,
}

pub fn scan_path_with_existing<F>(
    root: &Path,
    mut lookup_existing: F,
) -> Result<Vec<DiscoveredAsset>, LibraryError>
where
    F: FnMut(&Path) -> Option<Asset>,
{
    if !root.exists() {
        return Err(LibraryError::MissingPath(root.to_path_buf()));
    }

    let paths: Box<dyn Iterator<Item = PathBuf>> = if root.is_file() {
        Box::new(std::iter::once(root.to_path_buf()))
    } else {
        Box::new(
            WalkDir::new(root)
                .follow_links(false)
                .into_iter()
                .filter_map(Result::ok)
                .filter(|entry| entry.file_type().is_file())
                .map(|entry| entry.into_path()),
        )
    };

    let mut slots: Vec<Option<Result<DiscoveredAsset, LibraryError>>> = Vec::new();
    let mut pending: Vec<PendingScanFile> = Vec::new();

    for path in paths.filter(|path| is_supported_image(path)) {
        let file_metadata = path.metadata().map_err(|source| LibraryError::Io {
            path: path.clone(),
            source,
        })?;
        let file_size = file_metadata.len();
        let mtime_ms = file_mtime_ms(&file_metadata);
        let canonical_path =
            crate::clean_windows_path(path.canonicalize().map_err(|source| LibraryError::Io {
                path: path.clone(),
                source,
            })?);
        let existing = lookup_existing(&canonical_path);
        let slot = slots.len();
        if let Some(asset) = existing
            .as_ref()
            .filter(|asset| is_unchanged_asset(asset, file_size, mtime_ms))
        {
            slots.push(Some(Ok(DiscoveredAsset {
                asset: asset.clone(),
                file_size,
                unchanged: true,
            })));
        } else {
            slots.push(None);
            pending.push(PendingScanFile {
                slot,
                path,
                canonical_path,
                file_size,
                mtime_ms,
                existing,
            });
        }
    }

    if !pending.is_empty() {
        type ScanSlotOutput = (usize, Result<DiscoveredAsset, LibraryError>);
        let workers = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(4)
            .clamp(1, 8)
            .min(pending.len());
        let results: Vec<std::sync::Mutex<Option<ScanSlotOutput>>> = (0..pending.len())
            .map(|_| std::sync::Mutex::new(None))
            .collect();
        let next = AtomicUsize::new(0);
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| {
                    loop {
                        let idx = next.fetch_add(1, Ordering::Relaxed);
                        if idx >= pending.len() {
                            break;
                        }
                        let item = &pending[idx];
                        let out = discover_new_file(item);
                        if let Ok(mut guard) = results[idx].lock() {
                            *guard = Some((item.slot, out));
                        }
                    }
                });
            }
        });
        for cell in results {
            if let Ok(mut guard) = cell.lock()
                && let Some((slot, out)) = guard.take()
            {
                slots[slot] = Some(out);
            }
        }
    }

    let mut assets = Vec::with_capacity(slots.len());
    for entry in slots.into_iter().flatten() {
        match entry {
            Ok(asset) => assets.push(asset),
            Err(LibraryError::InvalidImage { .. }) => continue,
            Err(error) => return Err(error),
        }
    }
    Ok(assets)
}

fn discover_new_file(item: &PendingScanFile) -> Result<DiscoveredAsset, LibraryError> {
    let path = &item.path;
    let file_size = item.file_size;
    let mtime_ms = item.mtime_ms;
    let (hash, width, height, palette) = if file_size <= SINGLE_READ_MAX_BYTES {
        let bytes = fs::read(path).map_err(|source| LibraryError::Io {
            path: path.clone(),
            source,
        })?;
        let hash = hex::encode(Sha256::digest(&bytes));
        let (width, height, palette) = decode_dimensions_and_palette_bytes(path, &bytes)?;
        (hash, width, height, palette)
    } else {
        let hash = hash_file(path)?;
        let (width, height, palette) = decode_dimensions_and_palette_path(path)?;
        (hash, width, height, palette)
    };
    if width == 0 || height == 0 {
        return Err(LibraryError::InvalidImage {
            path: path.clone(),
            message: "zero-sized image".into(),
        });
    }
    let now = Utc::now();
    let id = Uuid::new_v5(&Uuid::NAMESPACE_URL, hash.as_bytes());
    let existing_same_id = item.existing.as_ref().filter(|asset| asset.id == id);
    let hidden_at = existing_same_id.and_then(|asset| asset.hidden_at);
    let mut metadata = existing_same_id
        .map(|asset| asset.metadata.clone())
        .unwrap_or_default();
    metadata.insert(FILE_SIZE_METADATA_KEY.into(), json!(file_size));
    if let Some(ms) = mtime_ms {
        metadata.insert(FILE_MTIME_MS_METADATA_KEY.into(), json!(ms));
    }
    if !palette.is_empty() {
        metadata.insert(
            PALETTE_METADATA_KEY.into(),
            Value::Array(palette.into_iter().map(Value::String).collect()),
        );
    }

    Ok(DiscoveredAsset {
        asset: Asset {
            id,
            kind: AssetKind::Local,
            content_hash: Some(hash),
            local_path: Some(item.canonical_path.clone()),
            source_plugin_id: None,
            source_item_id: None,
            source_page_url: None,
            title: path
                .file_stem()
                .map(|value| value.to_string_lossy().into_owned()),
            description: None,
            width,
            height,
            mime_type: mime_from_path(path).map(str::to_owned),
            tags: Vec::new(),
            content_rating: ContentRating::Safe,
            attribution: None,
            metadata,
            created_at: now,
            updated_at: now,
            deleted_at: None,
            hidden_at,
        },
        file_size,
        unchanged: false,
    })
}

fn decode_dimensions_and_palette_bytes(
    path: &Path,
    bytes: &[u8],
) -> Result<(u32, u32, Vec<String>), LibraryError> {
    let reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|source| LibraryError::Io {
            path: path.to_path_buf(),
            source,
        })?;
    match reader.decode() {
        Ok(decoded) => {
            let (width, height) = decoded.dimensions();
            Ok((width, height, extract_palette(&decoded)))
        }
        Err(decode_err) => {
            let fallback = ImageReader::new(Cursor::new(bytes))
                .with_guessed_format()
                .map_err(|source| LibraryError::Io {
                    path: path.to_path_buf(),
                    source,
                })?;
            let (width, height) =
                fallback
                    .into_dimensions()
                    .map_err(|_| LibraryError::InvalidImage {
                        path: path.to_path_buf(),
                        message: decode_err.to_string(),
                    })?;
            Ok((width, height, Vec::new()))
        }
    }
}

fn decode_dimensions_and_palette_path(
    path: &Path,
) -> Result<(u32, u32, Vec<String>), LibraryError> {
    let reader = ImageReader::open(path)
        .map_err(|source| LibraryError::Io {
            path: path.to_path_buf(),
            source,
        })?
        .with_guessed_format()
        .map_err(|source| LibraryError::Io {
            path: path.to_path_buf(),
            source,
        })?;
    match reader.decode() {
        Ok(decoded) => {
            let (width, height) = decoded.dimensions();
            Ok((width, height, extract_palette(&decoded)))
        }
        Err(decode_err) => {
            let fallback = ImageReader::open(path)
                .map_err(|source| LibraryError::Io {
                    path: path.to_path_buf(),
                    source,
                })?
                .with_guessed_format()
                .map_err(|source| LibraryError::Io {
                    path: path.to_path_buf(),
                    source,
                })?;
            let (width, height) =
                fallback
                    .into_dimensions()
                    .map_err(|_| LibraryError::InvalidImage {
                        path: path.to_path_buf(),
                        message: decode_err.to_string(),
                    })?;
            Ok((width, height, Vec::new()))
        }
    }
}

fn file_mtime_ms(metadata: &Metadata) -> Option<i64> {
    let modified = metadata.modified().ok()?;
    match modified.duration_since(UNIX_EPOCH) {
        Ok(duration) => i64::try_from(duration.as_millis()).ok(),
        Err(error) => i64::try_from(error.duration().as_millis())
            .ok()
            .map(|ms| -ms),
    }
}

fn is_unchanged_asset(asset: &Asset, file_size: u64, mtime_ms: Option<i64>) -> bool {
    if asset.deleted_at.is_some() {
        return false;
    }
    let Some(mtime_ms) = mtime_ms else {
        return false;
    };
    let size_matches = asset
        .metadata
        .get(FILE_SIZE_METADATA_KEY)
        .and_then(Value::as_u64)
        == Some(file_size);
    let mtime_matches = asset
        .metadata
        .get(FILE_MTIME_MS_METADATA_KEY)
        .and_then(Value::as_i64)
        == Some(mtime_ms);
    size_matches && mtime_matches
}

fn hash_file(path: &Path) -> Result<String, LibraryError> {
    let file = File::open(path).map_err(|source| LibraryError::Io {
        path: path.to_path_buf(),
        source,
    })?;
    let mut reader = BufReader::new(file);
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let count = reader
            .read(&mut buffer)
            .map_err(|source| LibraryError::Io {
                path: path.to_path_buf(),
                source,
            })?;
        if count == 0 {
            break;
        }
        hasher.update(&buffer[..count]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn is_supported_image(path: &Path) -> bool {
    matches!(
        path.extension()
            .and_then(|value| value.to_str())
            .map(str::to_ascii_lowercase)
            .as_deref(),
        Some("jpg" | "jpeg" | "png" | "webp")
    )
}

fn mime_from_path(path: &Path) -> Option<&'static str> {
    match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
        "jpg" | "jpeg" => Some("image/jpeg"),
        "png" => Some("image/png"),
        "webp" => Some("image/webp"),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use image::{ImageBuffer, Rgb};
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn scans_supported_images_and_ignores_other_files() {
        let directory = tempdir().unwrap();
        let image_path = directory.path().join("sky.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 4, Rgb([20, 40, 80]))
            .save(&image_path)
            .unwrap();
        std::fs::write(directory.path().join("notes.txt"), "not an image").unwrap();

        let assets = scan_path(directory.path()).unwrap();

        assert_eq!(assets.len(), 1);
        assert_eq!(assets[0].asset.width, 8);
        assert_eq!(assets[0].asset.height, 4);
        assert_eq!(assets[0].asset.title.as_deref(), Some("sky"));
    }

    #[test]
    fn content_hash_produces_stable_asset_id() {
        let directory = tempdir().unwrap();
        let first = directory.path().join("one.png");
        let second = directory.path().join("two.png");
        let image = ImageBuffer::<Rgb<u8>, _>::from_pixel(2, 2, Rgb([1, 2, 3]));
        image.save(&first).unwrap();
        image.save(&second).unwrap();

        let first_asset = scan_path(&first).unwrap().remove(0).asset;
        let second_asset = scan_path(&second).unwrap().remove(0).asset;

        assert_eq!(first_asset.id, second_asset.id);
        assert_eq!(first_asset.content_hash, second_asset.content_hash);
    }

    #[test]
    fn stores_palette_and_skips_rehashing_unchanged_assets() {
        let directory = tempdir().unwrap();
        let image_path = directory.path().join("ocean.png");
        ImageBuffer::<Rgb<u8>, _>::from_pixel(8, 8, Rgb([16, 64, 128]))
            .save(&image_path)
            .unwrap();

        let first = scan_path(&image_path).unwrap().remove(0);
        assert!(!first.unchanged);
        assert_eq!(
            first.asset.metadata.get(PALETTE_METADATA_KEY),
            Some(&json!(["#104080"]))
        );
        assert_eq!(
            first
                .asset
                .metadata
                .get(FILE_SIZE_METADATA_KEY)
                .and_then(Value::as_u64),
            Some(first.file_size)
        );
        assert!(
            first
                .asset
                .metadata
                .get(FILE_MTIME_MS_METADATA_KEY)
                .and_then(Value::as_i64)
                .is_some()
        );

        let mut cached = first.asset.clone();
        cached.content_hash = Some("sentinel-no-rehash".into());
        let second = scan_path_with_existing(&image_path, |_| Some(cached.clone()))
            .unwrap()
            .remove(0);
        assert!(second.unchanged);
        assert_eq!(
            second.asset.content_hash.as_deref(),
            Some("sentinel-no-rehash")
        );

        // Legacy rows missing a palette stay unchanged during startup scans
        // so scan_path never synchronously re-hashes or re-decodes them;
        // asynchronous palette backfill populates them separately.
        let mut missing_palette = cached.clone();
        missing_palette.metadata.remove(PALETTE_METADATA_KEY);
        let third = scan_path_with_existing(&image_path, |_| Some(missing_palette.clone()))
            .unwrap()
            .remove(0);
        assert!(third.unchanged);
        assert_eq!(
            third.asset.content_hash.as_deref(),
            Some("sentinel-no-rehash")
        );
        assert!(!third.asset.metadata.contains_key(PALETTE_METADATA_KEY));
    }
}
