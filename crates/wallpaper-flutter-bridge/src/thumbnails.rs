use image::{DynamicImage, ImageReader, codecs::jpeg::JpegEncoder, imageops::FilterType};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{BufWriter, Write},
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub(crate) const THUMBNAIL_MAX_EDGE: u32 = 1280;
const THUMBNAIL_JPEG_QUALITY: u8 = 88;
const MAX_DECODE_ALLOC_BYTES: u64 = 768 * 1024 * 1024;
const MAX_DECODE_EDGE: u32 = 32_768;

pub(crate) fn thumbnail_path_for(thumbnails_dir: &Path, key: &str) -> PathBuf {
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
    thumbnails_dir.join(format!("src-{safe}.jpg"))
}

pub(crate) fn has_valid_thumbnail(asset: &wallpaper_core::Asset) -> bool {
    asset
        .metadata
        .get("thumbnail_path")
        .and_then(|value| value.as_str())
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .is_some_and(|path| fs::metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() > 0))
}

pub(crate) fn ensure_thumbnail_and_palette(
    thumbnails_dir: &Path,
    source_path: &Path,
    key: &str,
    extract_palette_fn: impl FnOnce(&DynamicImage) -> Vec<String>,
    need_palette: bool,
) -> (Option<PathBuf>, Option<Vec<String>>) {
    let target = thumbnail_path_for(thumbnails_dir, key);
    let target_exists = fs::metadata(&target).is_ok_and(|meta| meta.is_file() && meta.len() > 0);
    if target_exists && !need_palette {
        return (Some(target), None);
    }

    let Ok(reader) = ImageReader::open(source_path) else {
        return (target_exists.then_some(target), None);
    };
    let Ok(mut reader) = reader.with_guessed_format() else {
        return (target_exists.then_some(target), None);
    };
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(MAX_DECODE_ALLOC_BYTES);
    limits.max_image_width = Some(MAX_DECODE_EDGE);
    limits.max_image_height = Some(MAX_DECODE_EDGE);
    reader.limits(limits);
    let Ok(decoded) = reader.decode() else {
        return (target_exists.then_some(target), None);
    };

    let palette = if need_palette {
        let colors = extract_palette_fn(&decoded);
        (!colors.is_empty()).then_some(colors)
    } else {
        None
    };

    if target_exists {
        return (Some(target), palette);
    }

    if fs::create_dir_all(thumbnails_dir).is_err() {
        return (None, palette);
    }

    let rgb = if decoded.width() > THUMBNAIL_MAX_EDGE || decoded.height() > THUMBNAIL_MAX_EDGE {
        decoded
            .resize(
                THUMBNAIL_MAX_EDGE,
                THUMBNAIL_MAX_EDGE,
                FilterType::CatmullRom,
            )
            .into_rgb8()
    } else {
        decoded.into_rgb8()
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
        return (None, palette);
    }

    if fs::rename(&temp_path, &target).is_err() {
        let _ = fs::remove_file(&temp_path);
        return (
            fs::metadata(&target)
                .is_ok_and(|meta| meta.is_file() && meta.len() > 0)
                .then_some(target),
            palette,
        );
    }
    (Some(target), palette)
}
