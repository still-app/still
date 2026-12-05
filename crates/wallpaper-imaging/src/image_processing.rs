use super::enhancement::{cache, resample};
use image::{
    ImageBuffer, ImageDecoder, ImageFormat, ImageReader, Rgba, RgbaImage,
    codecs::jpeg::JpegEncoder,
    imageops::{self, FilterType},
};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{BufWriter, Write},
    path::PathBuf,
};
use wallpaper_core::PortablePaths;
use wallpaper_host_support::{
    file_hashes::digest_file,
    image_limits::{
        MAX_INPUT_BYTES, MAX_INPUT_EDGE, MAX_INPUT_PIXELS, valid_dimensions, valid_input_dimensions,
    },
};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{ImageProcessingRequest, ImageRenderPlan};

const DESKTOP_JPEG_QUALITY: u8 = 93;
const PREVIEW_JPEG_QUALITY: u8 = 86;

fn file_image_reader(path: &PathBuf) -> Result<ImageReader<std::io::BufReader<fs::File>>, String> {
    let reader = ImageReader::open(path)
        .map_err(|e| e.to_string())?
        .with_guessed_format()
        .map_err(|e| e.to_string())?;
    let mut reader = reader;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(768 * 1024 * 1024);
    limits.max_image_width = Some(MAX_INPUT_EDGE);
    limits.max_image_height = Some(MAX_INPUT_EDGE);
    reader.limits(limits);
    Ok(reader)
}

pub fn render(
    root: PathBuf,
    plugin_id: String,
    option: String,
    input: PathBuf,
    width: u32,
    height: u32,
    preview_max_edge: Option<u32>,
) -> Result<Value, String> {
    if !root.is_absolute() || !input.is_absolute() || !valid_dimensions(width, height) {
        return Err("Invalid image render dimensions or paths".into());
    }
    if preview_max_edge.is_some_and(|edge| !(128..=2048).contains(&edge)) {
        return Err("Preview maximum edge must be between 128 and 2048 pixels".into());
    }
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    let registry =
        PluginRegistry::discover_selected(&paths.plugins, &plugin_id).map_err(|e| e.to_string())?;
    let plugin = registry
        .find(&plugin_id)
        .ok_or("Image processor is not installed")?;
    let descriptor = plugin
        .image_processor()
        .ok_or("Plugin does not process images")?;
    if !descriptor.options.iter().any(|item| item.id == option) {
        return Err("Image processor option is unavailable".into());
    }
    let enhanced = if descriptor.enhancement.is_some() {
        Some(crate::enhancement::enhance(
            &paths.root,
            &plugin_id,
            &option,
            &input,
            width,
            height,
        )?)
    } else {
        None
    };
    let input = enhanced
        .as_ref()
        .map(|result| result.path.clone())
        .unwrap_or(input);
    let input_meta = fs::metadata(&input).map_err(|e| e.to_string())?;
    if !input_meta.is_file() || input_meta.len() > MAX_INPUT_BYTES {
        return Err("Input image exceeds the processing limit".into());
    }
    // Reading header dimensions & color type avoids decoding or buffering up to
    // 200 MiB into RAM on cache hits and unmodified 1:1 bypasses.
    let decoder = file_image_reader(&input)?
        .into_decoder()
        .map_err(|e| e.to_string())?;
    let (iw, ih) = decoder.dimensions();
    let input_has_alpha = decoder.color_type().has_alpha();
    drop(decoder);
    if !valid_input_dimensions(iw, ih) {
        return Err("Input image exceeds the processing pixel limit".into());
    }
    let request = ImageProcessingRequest {
        option,
        input_width: iw,
        input_height: ih,
        output_width: width,
        output_height: height,
    };
    let mut plan = plugin.plan_image(&request).map_err(|e| e.to_string())?;
    validate_plan(&plan, iw, ih, width, height)?;
    let is_preview = preview_max_edge.is_some();
    // Fast-path bypass: if the top visible layer covers the entire canvas as
    // an unmodified opaque 1:1 copy of the source file, reuse it directly
    // with zero decode/encode I/O (including blur-mode exact-fit wallpapers).
    if !is_preview
        && enhanced.is_none()
        && !input_has_alpha
        && width == iw
        && height == ih
        && let Some(top) = plan.layers.last()
        && top.blur_sigma == 0.0
        && top.x == 0
        && top.y == 0
        && top.width == width
        && top.height == height
        && top.source_x == 0
        && top.source_y == 0
        && top.source_width == iw
        && top.source_height == ih
    {
        return Ok(json!({
            "path": input,
            "width": width,
            "height": height,
            "enhancement": Value::Null,
        }));
    }
    // Ask the plugin about the real screen first. Requesting a small canvas
    // from it would turn original-size and low-resolution modes into different
    // compositions, rather than faithful previews of their desktop result.
    let (width, height) = scale_preview_plan(&mut plan, width, height, preview_max_edge);
    validate_plan(&plan, iw, ih, width, height)?;
    let input_hash = digest_file(&input).ok_or_else(|| "Failed to hash input image".to_string())?;
    let mut digest = Sha256::new();
    // Pixel algorithms are part of cache identity, independently of plugins.
    digest.update(b"still-renderer-v3-scaled-gaussian\0");
    digest.update(input_hash.as_bytes());
    digest.update(plugin.manifest().id);
    digest.update(plugin.manifest().version);
    digest.update(serde_json::to_vec(&request).map_err(|e| e.to_string())?);
    digest.update(serde_json::to_vec(&plan).map_err(|e| e.to_string())?);
    if let Some(edge) = preview_max_edge {
        // Keep existing full-size cache identity intact, and prevent preview
        // files (even an unscaled preview) from masquerading as full renders.
        digest.update(b"\0preview\0");
        digest.update(edge.to_le_bytes());
        digest.update(width.to_le_bytes());
        digest.update(height.to_le_bytes());
    }
    let encode_opaque_jpeg = !input_has_alpha && plan.background[3] == 255;
    if encode_opaque_jpeg {
        digest.update(if is_preview {
            b"\0jpeg86\0".as_slice()
        } else {
            b"\0jpeg93\0".as_slice()
        });
    }
    let hash = format!("{:x}", digest.finalize());
    // Only complete native renders may be referenced by the desktop or Undo.
    // Preview files are disposable and must not become persistent backup data.
    let (directory, name) = if is_preview {
        (
            paths.thumbnail_cache,
            format!(
                "image-preview-{hash}.{}",
                if encode_opaque_jpeg { "jpg" } else { "png" }
            ),
        )
    } else if encode_opaque_jpeg {
        (paths.layout.cache.join("processed"), format!("{hash}.jpg"))
    } else {
        (paths.layout.cache.join("processed"), format!("{hash}.png"))
    };
    fs::create_dir_all(&directory).map_err(|e| e.to_string())?;
    if !is_preview {
        cache::prune_on_startup_once(&directory, cache::DEFAULT_MAX_BYTES);
    }
    let output = directory.join(name);
    if output.is_file() {
        cache::touch_on_hit(&output);
    } else {
        let mut source_rgba = Some(
            file_image_reader(&input)?
                .decode()
                .map_err(|e| e.to_string())?
                .into_rgba8(),
        );
        let mut canvas = ImageBuffer::from_pixel(width, height, Rgba(plan.background));
        // A fully opaque foreground can hide every lower layer (for example,
        // an exact-ratio image over a blurred backdrop). Avoid rendering pixels
        // which cannot contribute to the final composition.
        let first_visible = {
            let src = source_rgba.as_ref().unwrap();
            plan.layers
                .iter()
                .rposition(|layer| {
                    layer.x <= 0
                        && layer.y <= 0
                        && i64::from(layer.x) + i64::from(layer.width) >= i64::from(width)
                        && i64::from(layer.y) + i64::from(layer.height) >= i64::from(height)
                        && (!input_has_alpha
                            || region_is_opaque(
                                src,
                                layer.source_x,
                                layer.source_y,
                                layer.source_width,
                                layer.source_height,
                            ))
                })
                .unwrap_or(0)
        };
        let visible_count = plan.layers.len().saturating_sub(first_visible);
        for (idx, layer) in plan.layers.into_iter().skip(first_visible).enumerate() {
            let cropped = if idx + 1 == visible_count
                && layer.source_x == 0
                && layer.source_y == 0
                && layer.source_width == iw
                && layer.source_height == ih
            {
                source_rgba.take().unwrap()
            } else {
                let src = source_rgba.as_ref().unwrap();
                imageops::crop_imm(
                    src,
                    layer.source_x,
                    layer.source_y,
                    layer.source_width,
                    layer.source_height,
                )
                .to_image()
            };
            let opaque = !input_has_alpha || cropped.pixels().all(|pixel| pixel[3] == 255);
            // Strong blur contains no useful full-resolution detail. Compose
            // that layer at a proportional working size using fast Triangle
            // filtering instead of Lanczos3, keeping Lanczos3 for sharp layers.
            let blur_scale = if opaque && layer.blur_sigma >= 8.0 {
                (layer.blur_sigma / 4.0).floor().min(8.0) as u32
            } else {
                1
            };
            let mut pixels = if is_preview || blur_scale > 1 {
                imageops::resize(
                    &cropped,
                    layer.width.div_ceil(blur_scale),
                    layer.height.div_ceil(blur_scale),
                    FilterType::Triangle,
                )
            } else {
                resample::resize_lanczos3_parallel(
                    &cropped,
                    layer.width,
                    layer.height,
                    false,
                    None,
                )?
            };
            if layer.blur_sigma > 0.0 {
                // Three box passes approximate the same Gaussian radius in
                // linear time. Keep the existing alpha path for transparent
                // layers, whose compositing must not change with this shortcut.
                pixels = if opaque {
                    imageops::fast_blur(&pixels, layer.blur_sigma / blur_scale as f32)
                } else {
                    imageops::blur(&pixels, layer.blur_sigma)
                };
            }
            if blur_scale > 1 {
                pixels = imageops::resize(&pixels, layer.width, layer.height, FilterType::Triangle);
            }
            if opaque {
                blit_opaque_rgba(&mut canvas, &pixels, layer.x, layer.y);
            } else {
                imageops::overlay(&mut canvas, &pixels, i64::from(layer.x), i64::from(layer.y));
            }
        }
        cache::atomic_write_file(&output, |tmp| {
            if encode_opaque_jpeg {
                let rgba = canvas.as_raw();
                let mut rgb = Vec::with_capacity((rgba.len() / 4) * 3);
                for px in rgba.as_chunks::<4>().0 {
                    rgb.extend_from_slice(&px[..3]);
                }
                let file = fs::File::create(tmp).map_err(|e| e.to_string())?;
                let mut writer = BufWriter::new(file);
                let quality = if is_preview {
                    PREVIEW_JPEG_QUALITY
                } else {
                    DESKTOP_JPEG_QUALITY
                };
                JpegEncoder::new_with_quality(&mut writer, quality)
                    .encode(
                        &rgb,
                        canvas.width(),
                        canvas.height(),
                        image::ExtendedColorType::Rgb8,
                    )
                    .map_err(|e| e.to_string())?;
                writer.flush().map_err(|e| e.to_string())
            } else {
                canvas
                    .save_with_format(tmp, ImageFormat::Png)
                    .map_err(|e| e.to_string())
            }
        })?;
        if !is_preview {
            cache::prune_directory(&directory, cache::DEFAULT_MAX_BYTES, &[output.as_path()]);
        }
    }
    Ok(json!({"path":output,"width":width,"height":height,
        "enhancement":enhanced.map(|result|result.metadata)}))
}

fn region_is_opaque(src: &RgbaImage, sx: u32, sy: u32, sw: u32, sh: u32) -> bool {
    let stride = (src.width() as usize) * 4;
    let raw = src.as_raw();
    for y in sy..(sy + sh) {
        let row_start = (y as usize) * stride + (sx as usize) * 4;
        let row = &raw[row_start..row_start + (sw as usize) * 4];
        if row.as_chunks::<4>().0.iter().any(|px| px[3] != 255) {
            return false;
        }
    }
    true
}

fn blit_opaque_rgba(canvas: &mut RgbaImage, layer: &RgbaImage, x: i32, y: i32) {
    let cw = canvas.width() as i64;
    let ch = canvas.height() as i64;
    let lw = layer.width() as i64;
    let lh = layer.height() as i64;
    let lx0 = i64::from(x);
    let ly0 = i64::from(y);
    let dst_x0 = lx0.max(0);
    let dst_y0 = ly0.max(0);
    let dst_x1 = (lx0 + lw).min(cw);
    let dst_y1 = (ly0 + lh).min(ch);
    if dst_x0 >= dst_x1 || dst_y0 >= dst_y1 {
        return;
    }
    let src_x0 = (dst_x0 - lx0) as usize;
    let src_y0 = (dst_y0 - ly0) as usize;
    let copy_cols = (dst_x1 - dst_x0) as usize;
    let copy_rows = (dst_y1 - dst_y0) as usize;
    let src_stride = (lw as usize) * 4;
    let dst_stride = (cw as usize) * 4;
    let row_bytes = copy_cols * 4;
    let src_buf = layer.as_raw();
    let dst_buf = canvas.as_mut();
    for row in 0..copy_rows {
        let s_off = (src_y0 + row) * src_stride + src_x0 * 4;
        let d_off = ((dst_y0 as usize) + row) * dst_stride + (dst_x0 as usize) * 4;
        dst_buf[d_off..d_off + row_bytes].copy_from_slice(&src_buf[s_off..s_off + row_bytes]);
    }
}

fn scale_preview_plan(
    plan: &mut ImageRenderPlan,
    width: u32,
    height: u32,
    preview_max_edge: Option<u32>,
) -> (u32, u32) {
    let scale = preview_max_edge
        .map(|edge| (f64::from(edge) / f64::from(width.max(height))).min(1.0))
        .unwrap_or(1.0);
    if scale == 1.0 {
        return (width, height);
    }
    let dimension = |value: u32| (f64::from(value) * scale).round().max(1.0) as u32;
    for layer in &mut plan.layers {
        layer.width = dimension(layer.width);
        layer.height = dimension(layer.height);
        layer.x = (f64::from(layer.x) * scale).round() as i32;
        layer.y = (f64::from(layer.y) * scale).round() as i32;
        layer.blur_sigma *= scale as f32;
    }
    (dimension(width), dimension(height))
}

fn validate_plan(plan: &ImageRenderPlan, iw: u32, ih: u32, ow: u32, oh: u32) -> Result<(), String> {
    if plan.layers.is_empty() || plan.layers.len() > 4 {
        return Err("Processor returned an invalid layer count".into());
    }
    for layer in &plan.layers {
        if !valid_dimensions(layer.width, layer.height)
            || layer.source_width == 0
            || layer.source_height == 0
            // Separable parallel Lanczos allocates a horizontal intermediate
            // (layer.width * layer.source_height) in 12-bit u16 RGBA. Bound
            // both cross-products against decompression bombs while allowing
            // ultra-high-res 8K-150MP inputs to downscale cleanly to desktop.
            || u64::from(layer.source_width) * u64::from(layer.height) > MAX_INPUT_PIXELS
            || u64::from(layer.width) * u64::from(layer.source_height) > MAX_INPUT_PIXELS
            || u64::from(layer.source_x) + u64::from(layer.source_width) > u64::from(iw)
            || u64::from(layer.source_y) + u64::from(layer.source_height) > u64::from(ih)
            || !layer.blur_sigma.is_finite()
            || !(0.0..=64.0).contains(&layer.blur_sigma)
            || i64::from(layer.x).abs() > i64::from(ow)
            || i64::from(layer.y).abs() > i64::from(oh)
        {
            return Err("Processor returned unsafe image geometry or effects".into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_plugin_sdk::ImageLayer;
    #[test]
    fn bundled_wasm_matches_source_and_renders_each_mode_without_changing_original() {
        use wallpaper_plugin_image_fit::ImageFitPlugin;
        use wallpaper_plugin_sdk::Plugin;
        let root = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(root.path());
        paths.ensure_layout().unwrap();
        let bundled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.image-fit",
        );
        wallpaper_plugin_registry::install_package(&bundled, &paths.plugins, &paths.temporary)
            .unwrap();
        let registry = PluginRegistry::discover(&paths.plugins).unwrap();
        let plugin = registry.find("org.wallpaper.processor.image-fit").unwrap();
        assert_eq!(plugin.image_processor(), ImageFitPlugin.image_processor());
        let input = root.path().join("portrait.png");
        ImageBuffer::from_pixel(60, 90, Rgba([20u8, 80, 140, 255]))
            .save(&input)
            .unwrap();
        let original = fs::read(&input).unwrap();
        for option in ImageFitPlugin.image_processor().unwrap().options {
            for (iw, ih, ow, oh) in [
                (60, 90, 192, 108),
                (1200, 100, 1920, 1080),
                (4000, 3000, 900, 1600),
            ] {
                let request = ImageProcessingRequest {
                    option: option.id.clone(),
                    input_width: iw,
                    input_height: ih,
                    output_width: ow,
                    output_height: oh,
                };
                assert_eq!(
                    plugin.plan_image(&request).unwrap(),
                    ImageFitPlugin.plan_image(&request).unwrap(),
                    "rebuild the bundled Wasm after changing processor source"
                );
            }
            let result = render(
                root.path().into(),
                "org.wallpaper.processor.image-fit".into(),
                option.id.clone(),
                input.clone(),
                192,
                108,
                None,
            )
            .unwrap();
            let output = image::open(result["path"].as_str().unwrap())
                .unwrap()
                .to_rgba8();
            assert_eq!(output.dimensions(), (192, 108));
            assert_eq!(output.get_pixel(96, 54).0, [20, 80, 140, 255]);
            let border = output.get_pixel(0, 54).0;
            if ["fit", "original"].contains(&option.id.as_str()) {
                assert_eq!(border, [0, 0, 0, 255]);
            } else {
                assert_eq!(border, [20, 80, 140, 255]);
            }
        }
        assert_eq!(original, fs::read(input).unwrap());
    }

    #[test]
    fn blurred_background_preserves_every_foreground_pixel_and_reuses_output() {
        let root = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(root.path());
        paths.ensure_layout().unwrap();
        let bundled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.image-fit",
        );
        wallpaper_plugin_registry::install_package(&bundled, &paths.plugins, &paths.temporary)
            .unwrap();
        let input = root.path().join("portrait.png");
        let original = ImageBuffer::from_fn(96, 144, |x, y| {
            Rgba([x as u8, y as u8, ((x + y) % 256) as u8, 255u8])
        });
        original.save(&input).unwrap();
        let render_once = || {
            render(
                root.path().into(),
                "org.wallpaper.processor.image-fit".into(),
                "blur".into(),
                input.clone(),
                256,
                144,
                None,
            )
            .unwrap()
        };
        let result = render_once();
        let output = PathBuf::from(result["path"].as_str().unwrap());
        let modified = output.metadata().unwrap().modified().unwrap();
        let image = image::open(&output).unwrap().to_rgba8();
        for (x, y, pixel) in original.enumerate_pixels() {
            assert_eq!(image.get_pixel(x + 80, y), pixel);
        }
        assert_eq!(render_once(), result);
        assert_eq!(output.metadata().unwrap().modified().unwrap(), modified);
        let exact_ratio = render(
            root.path().into(),
            "org.wallpaper.processor.image-fit".into(),
            "blur".into(),
            input.clone(),
            96,
            144,
            None,
        )
        .unwrap();
        assert_eq!(
            image::open(exact_ratio["path"].as_str().unwrap())
                .unwrap()
                .to_rgba8(),
            original
        );
        assert_eq!(image::open(input).unwrap().to_rgba8(), original);
    }

    #[test]
    fn transparent_foreground_keeps_the_backdrop_even_when_it_covers_the_canvas() {
        let root = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(root.path());
        paths.ensure_layout().unwrap();
        let bundled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.image-fit",
        );
        wallpaper_plugin_registry::install_package(&bundled, &paths.plugins, &paths.temporary)
            .unwrap();
        let input = root.path().join("transparent.png");
        ImageBuffer::from_pixel(48, 32, Rgba([200u8, 80, 40, 128]))
            .save(&input)
            .unwrap();
        let rendered = render(
            root.path().into(),
            "org.wallpaper.processor.image-fit".into(),
            "blur".into(),
            input,
            48,
            32,
            None,
        )
        .unwrap();
        let output = image::open(rendered["path"].as_str().unwrap())
            .unwrap()
            .to_rgba8();
        // Two translucent layers over an opaque canvas contribute more than a
        // single layer. Treating the foreground as opaque would yield red=100.
        assert!(output.get_pixel(24, 16)[0] > 140);
        // Preserve the existing Gaussian/overlay quantization near full alpha.
        assert!(output.get_pixel(24, 16)[3] >= 253);
    }

    #[test]
    fn original_mode_preview_preserves_full_screen_composition_and_separate_cache() {
        let root = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(root.path());
        paths.ensure_layout().unwrap();
        let bundled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.image-fit",
        );
        wallpaper_plugin_registry::install_package(&bundled, &paths.plugins, &paths.temporary)
            .unwrap();
        let input = root.path().join("small-original.png");
        ImageBuffer::from_pixel(128, 96, Rgba([255u8, 255, 255, 255]))
            .save(&input)
            .unwrap();
        let original = fs::read(&input).unwrap();
        let render_once = |edge| {
            render(
                root.path().into(),
                "org.wallpaper.processor.image-fit".into(),
                "original".into(),
                input.clone(),
                800,
                600,
                edge,
            )
            .unwrap()
        };
        let full = render_once(None);
        let full_path = PathBuf::from(full["path"].as_str().unwrap());
        assert_eq!(
            full_path.parent().unwrap(),
            paths.layout.cache.join("processed")
        );
        let full_bytes = fs::read(&full_path).unwrap();
        let full_modified = full_path.metadata().unwrap().modified().unwrap();
        let preview = render_once(Some(200));
        assert_eq!(
            (preview["width"].as_u64(), preview["height"].as_u64()),
            (Some(200), Some(150))
        );
        assert_ne!(preview["path"], full["path"]);
        let preview_path = PathBuf::from(preview["path"].as_str().unwrap());
        assert_eq!(preview_path.parent().unwrap(), paths.thumbnail_cache);
        assert!(
            preview_path
                .file_name()
                .unwrap()
                .to_str()
                .unwrap()
                .starts_with("image-preview-")
        );
        let image = image::open(preview["path"].as_str().unwrap())
            .unwrap()
            .to_rgba8();
        assert_eq!(image.dimensions(), (200, 150));
        for (x, y, pixel) in image.enumerate_pixels() {
            let foreground = (84..116).contains(&x) && (63..87).contains(&y);
            if foreground {
                assert!(pixel[0] >= 245 && pixel[1] >= 245 && pixel[2] >= 245);
            } else {
                assert!(pixel[0] <= 10 && pixel[1] <= 10 && pixel[2] <= 10);
            }
        }
        let full_image = image::open(&full_path).unwrap().to_rgba8();
        assert_eq!(full_image.dimensions(), (800, 600));
        assert_eq!(
            full_image
                .pixels()
                .filter(|pixel| pixel.0 == [255, 255, 255, 255])
                .count(),
            128 * 96
        );
        assert_eq!(render_once(None), full);
        assert_eq!(render_once(Some(200)), preview);
        assert_eq!(fs::read(&full_path).unwrap(), full_bytes);
        assert_eq!(
            full_path.metadata().unwrap().modified().unwrap(),
            full_modified
        );
        assert_eq!(fs::read(input).unwrap(), original);
    }

    #[test]
    fn desktop_opaque_jpeg_fast_path_bypass_and_previews() {
        let root = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(root.path());
        paths.ensure_layout().unwrap();
        let bundled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
            "../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.image-fit",
        );
        wallpaper_plugin_registry::install_package(&bundled, &paths.plugins, &paths.temporary)
            .unwrap();
        let rgb_input = root.path().join("photo.jpg");
        let rgb = image::RgbImage::from_pixel(160, 90, image::Rgb([40, 120, 200]));
        rgb.save(&rgb_input).unwrap();
        // Fast-path bypass: exact opaque 1:1 returns the source path without creating processed files.
        let bypassed = render(
            root.path().into(),
            "org.wallpaper.processor.image-fit".into(),
            "blur".into(),
            rgb_input.clone(),
            160,
            90,
            None,
        )
        .unwrap();
        assert_eq!(PathBuf::from(bypassed["path"].as_str().unwrap()), rgb_input);
        // Composited desktop opaque render writes compact .jpg rather than lossless .png.
        let desktop = render(
            root.path().into(),
            "org.wallpaper.processor.image-fit".into(),
            "fit".into(),
            rgb_input,
            320,
            180,
            None,
        )
        .unwrap();
        let desktop_path = PathBuf::from(desktop["path"].as_str().unwrap());
        assert_eq!(
            desktop_path.extension().and_then(|s| s.to_str()),
            Some("jpg")
        );
    }

    #[test]
    fn preview_scales_geometry_and_blur_without_changing_source_crop_or_background() {
        let mut plan = ImageRenderPlan {
            background: [12, 34, 56, 78],
            layers: vec![ImageLayer {
                source_x: 3,
                source_y: 7,
                source_width: 80,
                source_height: 60,
                width: 1200,
                height: 800,
                x: -100,
                y: -50,
                blur_sigma: 24.0,
            }],
        };
        assert_eq!(
            scale_preview_plan(&mut plan, 1000, 750, Some(200)),
            (200, 150)
        );
        let layer = &plan.layers[0];
        assert_eq!(
            (layer.width, layer.height, layer.x, layer.y),
            (240, 160, -20, -10)
        );
        assert!((layer.blur_sigma - 4.8).abs() < 0.0001);
        assert_eq!(
            (
                layer.source_x,
                layer.source_y,
                layer.source_width,
                layer.source_height
            ),
            (3, 7, 80, 60)
        );
        assert_eq!(plan.background, [12, 34, 56, 78]);
        let unchanged = plan.clone();
        assert_eq!(
            scale_preview_plan(&mut plan, 200, 150, Some(2048)),
            (200, 150)
        );
        assert_eq!(plan, unchanged);
    }

    #[test]
    fn invalid_preview_edges_fail_before_loading_plugins_or_creating_paths() {
        let root = tempfile::tempdir().unwrap();
        let absent = root.path().join("absent");
        for edge in [0, 127, 2049, u32::MAX] {
            let error = render(
                absent.clone(),
                "missing".into(),
                "original".into(),
                root.path().join("missing.png"),
                800,
                600,
                Some(edge),
            )
            .unwrap_err();
            assert!(error.contains("Preview maximum edge"));
            assert!(!absent.exists());
        }
    }

    #[test]
    fn rejects_oversized_and_out_of_bounds_plugin_plans() {
        let mut plan = ImageRenderPlan {
            background: [0, 0, 0, 255],
            layers: vec![ImageLayer {
                source_x: 0,
                source_y: 0,
                source_width: 100,
                source_height: 200,
                width: 540,
                height: 1080,
                x: 690,
                y: 0,
                blur_sigma: 0.0,
            }],
        };
        assert!(validate_plan(&plan, 100, 200, 1920, 1080).is_ok());
        plan.layers[0].source_width = 101;
        assert!(validate_plan(&plan, 100, 200, 1920, 1080).is_err());
        plan.layers[0].source_width = 100;
        plan.layers[0].width = 1_000_000;
        assert!(validate_plan(&plan, 100, 200, 1920, 1080).is_err());
        plan.layers[0].width = 540;
        plan.layers[0].blur_sigma = f32::NAN;
        assert!(validate_plan(&plan, 100, 200, 1920, 1080).is_err());
        plan.layers[0].blur_sigma = 0.0;
        plan.layers[0].source_width = 16384;
        plan.layers[0].source_height = 1953;
        plan.layers[0].width = 1953;
        plan.layers[0].height = 16384;
        assert!(validate_plan(&plan, 16384, 1953, 1953, 16384).is_err());
        assert!(!valid_dimensions(0, 1080));
        assert!(!valid_dimensions(16000, 16000));
        // 8K+ / 40MP artwork inputs must pass validation when rendering to 4K display.
        assert!(valid_input_dimensions(8000, 5000));
        assert!(valid_dimensions(7680, 4320));
        let ultra_res = ImageRenderPlan {
            background: [0, 0, 0, 255],
            layers: vec![ImageLayer {
                source_x: 0,
                source_y: 0,
                source_width: 8000,
                source_height: 5000,
                width: 3840,
                height: 2160,
                x: 0,
                y: 0,
                blur_sigma: 0.0,
            }],
        };
        assert!(validate_plan(&ultra_res, 8000, 5000, 3840, 2160).is_ok());
    }
}
