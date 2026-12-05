//! Local diffusion outpainting runtime discovery and bounded execution.
//!
//! Discovers an optional verified portable diffusion worker under
//! `<data_dir>/runtimes/sd-outpaint/` (`still-outpaint-sd` / `still-outpaint-sd.exe`).
//! When absent, `available()` returns `false` and local outpainting is strictly
//! rejected (no fake padding or synthetic blur impersonation).

use super::{Configuration, Job, api, png, read_image, resample};
use image::{DynamicImage, GenericImageView, ImageBuffer, Luma, imageops};
use serde_json::{Value, json};
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const WORKER_DIR: &str = "sd-outpaint";
#[cfg(windows)]
const WORKER_NAMES: &[&str] = &["still-outpaint-sd.exe"];
#[cfg(not(windows))]
const WORKER_NAMES: &[&str] = &["still-outpaint-sd"];

#[derive(Clone, Debug)]
pub(super) struct LocalOutpaintWorker {
    pub executable: PathBuf,
    pub model_name: String,
}

fn candidate_binary(data_root: &Path) -> Option<PathBuf> {
    let dir = data_root.join("runtimes").join(WORKER_DIR);
    for name in WORKER_NAMES {
        let path = dir.join(name);
        if fs::symlink_metadata(&path).is_ok_and(|meta| meta.is_file()) {
            return Some(path);
        }
    }
    None
}

fn spawn_hidden(executable: &Path) -> Command {
    #[cfg_attr(not(windows), allow(unused_mut))]
    let mut cmd = Command::new(executable);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000 | 0x00004000);
    }
    cmd
}

/// Verifies whether a real local diffusion outpainting worker is installed and
/// responds truthfully to `--probe --outpaint`.
pub(super) fn discover(data_root: &Path) -> Option<LocalOutpaintWorker> {
    let executable = candidate_binary(data_root)?;
    let mut child = spawn_hidden(&executable)
        .args(["--probe", "--outpaint"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let deadline = Instant::now() + Duration::from_secs(5);
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(25)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    };
    if !status.success() {
        return None;
    }
    let mut stdout = Vec::new();
    if let Some(reader) = child.stdout.take() {
        let _ = reader.take(64 * 1024).read_to_end(&mut stdout);
    }
    let parsed: Value = serde_json::from_slice(&stdout).ok()?;
    if parsed["outpaint_available"] != true {
        return None;
    }
    let model_name = parsed["model"]
        .as_str()
        .map(str::trim)
        .filter(|s| !s.is_empty() && s.len() <= 128)
        .unwrap_or("local-diffusion-outpaint")
        .to_owned();
    Some(LocalOutpaintWorker {
        executable,
        model_name,
    })
}

pub(super) fn available(data_root: &Path) -> bool {
    discover(data_root).is_some()
}

pub(super) fn outpaint(
    root: &Path,
    data_root: &Path,
    config: &Configuration,
    image: &DynamicImage,
    w: u32,
    h: u32,
    job: &Job,
) -> Result<(DynamicImage, Value), String> {
    let worker = discover(data_root).ok_or_else(|| {
        "The selected local backend does not provide generative outpainting".to_owned()
    })?;
    let (canvas, mask) = api::outpaint_canvas(image, w, h);
    if image.width() * h == image.height() * w {
        return Ok((
            canvas,
            json!({"backend": "local_diffusion", "model": worker.model_name}),
        ));
    }
    let (work_w, work_h) = api::outpaint_working_dimensions(w, h);
    let (work_canvas, work_mask) = if (work_w, work_h) == (w, h) {
        (canvas.clone(), mask.clone())
    } else {
        api::outpaint_canvas(image, work_w, work_h)
    };
    let (gw, gh) = (work_w.div_ceil(8) * 8, work_h.div_ceil(8) * 8);
    let mut padded = DynamicImage::new_rgba8(gw, gh);
    imageops::overlay(&mut padded, &work_canvas, 0, 0);
    let mut padded_mask = DynamicImage::ImageLuma8(ImageBuffer::from_pixel(gw, gh, Luma([255u8])));
    imageops::overlay(&mut padded_mask, &work_mask, 0, 0);

    let temporary = wallpaper_core::PortablePaths::open_root(root)
        .map_err(|e| e.to_string())?
        .temporary;
    let work_dir = tempfile::Builder::new()
        .prefix("sd-outpaint-")
        .tempdir_in(temporary)
        .map_err(|e| e.to_string())?;
    let input_path = work_dir.path().join("input.png");
    let mask_path = work_dir.path().join("mask.png");
    let output_path = work_dir.path().join("output.png");
    fs::write(&input_path, png(&padded)?).map_err(|e| e.to_string())?;
    fs::write(&mask_path, png(&padded_mask)?).map_err(|e| e.to_string())?;

    let mut child = spawn_hidden(&worker.executable)
        .args(["--outpaint", "--input"])
        .arg(&input_path)
        .arg("--mask")
        .arg(&mask_path)
        .arg("--output")
        .arg(&output_path)
        .args([
            "--width",
            &gw.to_string(),
            "--height",
            &gh.to_string(),
            "--prompt",
            config.prompt.trim(),
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|_| "Could not start local diffusion outpainting worker".to_owned())?;

    let deadline = Instant::now() + Duration::from_secs(600);
    let status = loop {
        if job.check().is_err() {
            let _ = child.kill();
            let _ = child.wait();
            return Err("Image enhancement cancelled".into());
        }
        match child.try_wait().map_err(|e| e.to_string())? {
            Some(status) => break status,
            None if Instant::now() > deadline => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("Local diffusion outpainting timed out".into());
            }
            None => std::thread::sleep(Duration::from_millis(50)),
        }
    };
    if !status.success() {
        return Err("Local diffusion outpainting worker failed".into());
    }
    let output = read_image(&output_path)?;
    if output.dimensions() != (gw, gh) {
        return Err("Local diffusion worker returned unexpected image dimensions".into());
    }
    let cropped = output.crop_imm(0, 0, work_w, work_h).to_rgba8();
    let mut pixels = if (work_w, work_h) == (w, h) {
        cropped
    } else {
        resample::resize_lanczos3_parallel(&cropped, w, h, false, None)?
    };
    // Preserve untouched native foreground pixels wherever mask == 0.
    let original = canvas.to_rgba8();
    let full_mask = mask.to_luma8();
    for (x, y, pixel) in pixels.enumerate_pixels_mut() {
        let alpha = u32::from(full_mask.get_pixel(x, y)[0]);
        if alpha < 255 {
            let source = original.get_pixel(x, y);
            for channel in 0..4 {
                pixel[channel] = ((u32::from(pixel[channel]) * alpha
                    + u32::from(source[channel]) * (255 - alpha)
                    + 127)
                    / 255) as u8;
            }
        }
    }
    Ok((
        DynamicImage::ImageRgba8(pixels),
        json!({
            "backend": "local_diffusion",
            "model": worker.model_name,
            "working_dimensions": [work_w, work_h],
        }),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_local_diffusion_worker_strictly_reports_unavailable() {
        let temp = tempfile::tempdir().unwrap();
        assert!(!available(temp.path()));
        assert!(discover(temp.path()).is_none());
    }
}
