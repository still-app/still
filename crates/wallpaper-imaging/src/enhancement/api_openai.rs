//! OpenAI-compatible Image Edits API outpainting (`/v1/models` + `/v1/images/edits`).
//!
//! Enables user-configured OpenAI or local/LAN OpenAI-compatible diffusion gateways
//! alongside AUTOMATIC1111, using a zero-dependency RFC 7578 multipart encoder,
//! bounded working dimensions, and exact native-pixel foreground preservation.

use super::{Configuration, Job, api, decode, png, resample};
use base64::{Engine, engine::general_purpose::STANDARD};
use image::{DynamicImage, GenericImageView, ImageBuffer, Luma, Rgba, imageops};
use serde_json::{Value, json};
use std::path::Path;

pub(super) fn probe(
    config: &Configuration,
    secret: Option<&str>,
    job: &Job,
) -> Result<Value, String> {
    let base = api::endpoint(&config.endpoint)?;
    let models_path = if base.path().trim_end_matches('/').ends_with("/v1") {
        "models"
    } else {
        "v1/models"
    };
    let response = api::call_with_secret(config, secret, models_path, None, job)?;
    let data = response["data"]
        .as_array()
        .ok_or("OpenAI-compatible image service did not return a model list")?;
    let inpaint_models: Vec<_> = data
        .iter()
        .filter_map(|item| item["id"].as_str())
        .filter(|id| {
            let lower = id.to_ascii_lowercase();
            id.len() <= 256
                && (lower.contains("gpt-image")
                    || lower.contains("dall-e-2")
                    || lower.contains("inpaint")
                    || lower.contains("outpaint")
                    || lower.contains("flux-fill")
                    || lower.contains("image-edit"))
        })
        .collect();
    let outpaint =
        !config.inpaint_model.is_empty() && inpaint_models.contains(&config.inpaint_model.as_str());
    Ok(json!({
        "protocol": "openai_images",
        "upscalers": [],
        "selected_upscaler_available": false,
        "outpaint_available": outpaint,
        "inpaint_models": inpaint_models,
    }))
}

/// Converts a grayscale outpaint mask (255 = generate margin, 0 = keep foreground)
/// into the OpenAI Images Edits RGBA mask contract (alpha 0 = generate, alpha 255 = keep).
fn to_openai_rgba_mask(luma_mask: &DynamicImage) -> DynamicImage {
    let luma = luma_mask.to_luma8();
    let (w, h) = luma.dimensions();
    let rgba = ImageBuffer::from_fn(w, h, |x, y| {
        let gen_weight = luma.get_pixel(x, y)[0];
        let alpha = 255u8.saturating_sub(gen_weight);
        Rgba([0, 0, 0, alpha])
    });
    DynamicImage::ImageRgba8(rgba)
}

fn build_multipart_body(
    boundary: &str,
    fields: &[(&str, &str)],
    files: &[(&str, &str, &[u8])],
) -> Vec<u8> {
    let mut body = Vec::new();
    for (name, value) in fields {
        body.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        body.extend_from_slice(
            format!("Content-Disposition: form-data; name=\"{name}\"\r\n\r\n").as_bytes(),
        );
        body.extend_from_slice(value.as_bytes());
        body.extend_from_slice(b"\r\n");
    }
    for (name, filename, bytes) in files {
        body.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        body.extend_from_slice(
            format!(
                "Content-Disposition: form-data; name=\"{name}\"; filename=\"{filename}\"\r\nContent-Type: image/png\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(bytes);
        body.extend_from_slice(b"\r\n");
    }
    body.extend_from_slice(format!("--{boundary}--\r\n").as_bytes());
    body
}

pub(super) fn outpaint(
    root: &Path,
    id: &str,
    config: &Configuration,
    image: &DynamicImage,
    w: u32,
    h: u32,
    job: &Job,
) -> Result<DynamicImage, String> {
    let (canvas, mask) = api::outpaint_canvas(image, w, h);
    if image.width() * h == image.height() * w {
        return Ok(canvas);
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

    let image_bytes = png(&padded)?;
    let mask_bytes = png(&to_openai_rgba_mask(&padded_mask))?;
    let base = api::endpoint(&config.endpoint)?;
    let edit_path = if base.path().trim_end_matches('/').ends_with("/v1") {
        "images/edits"
    } else {
        "v1/images/edits"
    };
    let url = base.join(edit_path).map_err(|_| "Invalid API path")?;
    let secret = api::load_secret(root, id)?;
    let prompt = format!(
        "Continue the existing scene seamlessly into the transparent margins. Preserve the subject, lighting, color grading and existing texture. {}",
        config.prompt.trim()
    );
    let size = format!("{gw}x{gh}");
    let boundary = format!("still-boundary-{}", uuid::Uuid::new_v4().simple());
    let body = build_multipart_body(
        &boundary,
        &[
            ("model", config.inpaint_model.as_str()),
            ("prompt", prompt.as_str()),
            ("size", size.as_str()),
            ("response_format", "b64_json"),
        ],
        &[
            ("image", "image.png", &image_bytes),
            ("mask", "mask.png", &mask_bytes),
        ],
    );
    let content_type = format!("multipart/form-data; boundary={boundary}");
    let raw = api::post_raw(url, &content_type, body, secret.as_deref(), job)?;
    let payload: Value =
        serde_json::from_slice(&raw).map_err(|_| "OpenAI image API returned invalid JSON")?;
    let b64 = payload["data"][0]["b64_json"]
        .as_str()
        .ok_or("OpenAI image API did not return b64_json image data")?;
    let decoded_bytes = STANDARD
        .decode(b64)
        .map_err(|_| "OpenAI image API returned invalid base64")?;
    let generated = decode(&decoded_bytes)?;
    let cropped = if generated.dimensions() == (gw, gh) {
        generated.crop_imm(0, 0, work_w, work_h).to_rgba8()
    } else {
        resample::resize_lanczos3_parallel(&generated.to_rgba8(), work_w, work_h, false, None)?
    };
    let mut pixels = if (work_w, work_h) == (w, h) {
        cropped
    } else {
        resample::resize_lanczos3_parallel(&cropped, w, h, false, None)?
    };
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
    Ok(DynamicImage::ImageRgba8(pixels))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
    };

    #[test]
    fn openai_rgba_mask_inverts_luma_to_transparent_margins() {
        let mut luma = ImageBuffer::from_pixel(4, 2, Luma([255u8]));
        luma.put_pixel(2, 1, Luma([0u8]));
        let rgba = to_openai_rgba_mask(&DynamicImage::ImageLuma8(luma)).to_rgba8();
        assert_eq!(rgba.get_pixel(0, 0)[3], 0);
        assert_eq!(rgba.get_pixel(2, 1)[3], 255);
    }

    #[test]
    fn openai_compatible_probe_and_multipart_outpaint_preserve_native_foreground() {
        let root = tempfile::tempdir().unwrap();
        super::super::open_database(root.path().into())
            .unwrap()
            .set_plugin_credential("test.openai", "enhancement_api", "Bearer sk-test")
            .unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            // 1. A1111 probe (404), 2. /v1/models (200), 3. /v1/images/edits (200)
            for _ in 0..3 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut req_line = String::new();
                reader.read_line(&mut req_line).unwrap();
                let mut length = 0usize;
                let mut is_multipart = false;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    let lower = line.to_ascii_lowercase();
                    if let Some(v) = lower.strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap();
                    }
                    if lower.starts_with("content-type: multipart/form-data;") {
                        is_multipart = true;
                    }
                }
                let mut body = vec![0u8; length];
                reader.read_exact(&mut body).unwrap();
                let path = req_line.split_whitespace().nth(1).unwrap();
                let (status, payload) = match path {
                    "/sdapi/v1/upscalers" => ("404 Not Found", json!({"error": "not a1111"})),
                    "/v1/models" => (
                        "200 OK",
                        json!({"data": [{"id": "gpt-image-1"}, {"id": "text-only"}]}),
                    ),
                    "/v1/images/edits" => {
                        assert!(is_multipart);
                        let raw_str = String::from_utf8_lossy(&body);
                        assert!(raw_str.contains("name=\"model\"\r\n\r\ngpt-image-1"));
                        assert!(raw_str.contains("filename=\"mask.png\""));
                        let generated = DynamicImage::ImageRgba8(ImageBuffer::from_pixel(
                            160,
                            80,
                            Rgba([210, 90, 30, 255]),
                        ));
                        (
                            "200 OK",
                            json!({"data": [{"b64_json": STANDARD.encode(png(&generated).unwrap())}]}),
                        )
                    }
                    other => panic!("Unexpected path: {other}"),
                };
                let bytes = serde_json::to_vec(&payload).unwrap();
                write!(
                    stream,
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    bytes.len()
                )
                .unwrap();
                stream.write_all(&bytes).unwrap();
            }
        });
        let ticket = super::super::Ticket::begin(root.path(), "test.openai").unwrap();
        let config = Configuration {
            execution: super::super::Execution::Api,
            endpoint: format!("http://{address}"),
            outpaint: true,
            inpaint_model: "gpt-image-1".into(),
            ..Default::default()
        };
        let caps = api::probe(root.path(), "test.openai", &config, &ticket.job).unwrap();
        assert_eq!(caps["protocol"], "openai_images");
        assert_eq!(caps["outpaint_available"], true);
        let src =
            DynamicImage::ImageRgba8(ImageBuffer::from_pixel(40, 80, Rgba([15, 45, 75, 255])));
        let out = api::outpaint(
            root.path(),
            "test.openai",
            &config,
            &src,
            160,
            80,
            &ticket.job,
        )
        .unwrap();
        assert_eq!(out.dimensions(), (160, 80));
        assert_eq!(out.to_rgba8().get_pixel(0, 40).0, [210, 90, 30, 255]);
        assert_eq!(out.to_rgba8().get_pixel(80, 40).0, [15, 45, 75, 255]);
        server.join().unwrap();
    }
}
