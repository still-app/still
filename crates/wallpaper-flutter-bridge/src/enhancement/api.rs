use super::{Configuration, Job, decode, png, resample};
use base64::{Engine, engine::general_purpose::STANDARD};
use image::{DynamicImage, GenericImageView, ImageBuffer, Luma, Rgba, imageops};
use reqwest::{Client, Method, redirect::Policy};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};
use url::Url;

const PROBE_CACHE_TTL: Duration = Duration::from_secs(60);

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct ProbeCacheKey {
    root: PathBuf,
    id: String,
    endpoint: String,
    upscaler: String,
    inpaint_model: String,
    outpaint: bool,
    secret_hash: String,
}

fn probe_cache() -> &'static Mutex<HashMap<ProbeCacheKey, (Instant, Value)>> {
    static CACHE: OnceLock<Mutex<HashMap<ProbeCacheKey, (Instant, Value)>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn invalidate_probe_cache(id: &str) {
    if let Ok(mut guard) = probe_cache().lock() {
        guard.retain(|k, _| k.id != id);
    }
}

fn shared_runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    static RUNTIME: OnceLock<Result<tokio::runtime::Runtime, String>> = OnceLock::new();
    RUNTIME
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .thread_name("still-enhance-http")
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn shared_client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            Client::builder()
                .redirect(Policy::none())
                .connect_timeout(Duration::from_secs(15))
                .timeout(Duration::from_secs(1200))
                .user_agent("Still/0.1 image-enhancement")
                .build()
                .map_err(|_| "Cannot initialize image API client".into())
        })
        .as_ref()
        .map_err(Clone::clone)
}

pub fn endpoint(value: &str) -> Result<Url, String> {
    let mut url = Url::parse(value).map_err(|_| "Enter a complete HTTP(S) API address")?;
    if !matches!(url.scheme(), "http" | "https")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err("API address must be HTTP(S), with no credentials, query or fragment".into());
    }
    // HTTP is deliberate for a user-selected local/LAN service. Remote API
    // credentials require TLS. This never changes source download policies.
    if url.scheme() == "http" {
        let local = match url.host() {
            Some(url::Host::Ipv4(ip)) => ip.is_private() || ip.is_loopback() || ip.is_link_local(),
            Some(url::Host::Ipv6(ip)) => {
                ip.is_loopback() || ip.is_unique_local() || ip.is_unicast_link_local()
            }
            Some(url::Host::Domain(host)) => host == "localhost" || host.ends_with(".local"),
            _ => false,
        };
        if !local {
            return Err(
                "Remote APIs require HTTPS; LAN HTTP may use a private IP or .local name".into(),
            );
        }
    }
    if !url.path().ends_with('/') {
        url.set_path(&format!("{}/", url.path()));
    }
    Ok(url)
}

/// No redirects for user-selected APIs: tokens and images stay on that origin.
/// Dropping the future on cancellation closes the request, without interrupting
/// unrelated work on a shared server's global /interrupt endpoint.
pub fn request(
    url: Url,
    method: Method,
    body: Option<Value>,
    secret: Option<&str>,
    job: &Job,
    limit: usize,
    download: bool,
) -> Result<Vec<u8>, String> {
    let runtime = shared_runtime()?;
    runtime.block_on(async {
        let operation = async {
            let mut url = url;
            // Download redirects are handled explicitly so every HTTPS origin
            // is DNS-checked and pinned to public addresses before connecting.
            let mut redirects = 0;
            loop {
                job.check()?;
                let pinned_client;
                let client = if download {
                    let addresses = public_download_addresses(&url).await?;
                    pinned_client = Client::builder()
                        .redirect(Policy::none())
                        .connect_timeout(Duration::from_secs(15))
                        .timeout(Duration::from_secs(1200))
                        .user_agent("Still/0.1 image-enhancement")
                        .no_proxy()
                        .resolve_to_addrs(
                            url.host_str().ok_or("Missing download host")?,
                            &addresses,
                        )
                        .build()
                        .map_err(|_| "Cannot initialize image API client")?;
                    &pinned_client
                } else {
                    shared_client()?
                };
                let mut request = client.request(method.clone(), url.clone());
                if let Some(secret) = secret {
                    request = request.header("Authorization", secret);
                }
                if let Some(body) = &body {
                    request = request.json(body);
                }
                let mut response = request.send().await.map_err(
                |_| "Image service connection failed (check address, credentials and service logs)",
            )?;
                if download && response.status().is_redirection() {
                    if redirects >= 5 {
                        return Err("Too many resource redirects".into());
                    }
                    let location = response
                        .headers()
                        .get(reqwest::header::LOCATION)
                        .and_then(|v| v.to_str().ok())
                        .ok_or("Invalid resource redirect")?;
                    url = url
                        .join(location)
                        .map_err(|_| "Invalid resource redirect")?;
                    redirects += 1;
                    continue;
                }
                if !response.status().is_success() {
                    return Err(format!(
                        "Image service returned HTTP {}",
                        response.status().as_u16()
                    ));
                }
                let total = response.content_length();
                if total.is_some_and(|v| v > limit as u64) {
                    return Err("Image service response exceeds the size limit".into());
                }
                let mut bytes = Vec::new();
                while let Some(chunk) = response
                    .chunk()
                    .await
                    .map_err(|_| "Image service response was interrupted")?
                {
                    if bytes.len().saturating_add(chunk.len()) > limit {
                        return Err("Image service response exceeds the size limit".into());
                    }
                    bytes.extend_from_slice(&chunk);
                    if download {
                        job.progress(
                            "downloading",
                            total.map(|size| bytes.len() as f64 / size as f64),
                        );
                    }
                }
                return Ok(bytes);
            }
        };
        tokio::pin!(operation);
        loop {
            tokio::select! {
                value=&mut operation=>return value,
                _=tokio::time::sleep(Duration::from_millis(100))=>job.check()?,
            }
        }
    })
}
async fn public_download_addresses(url: &Url) -> Result<Vec<std::net::SocketAddr>, String> {
    if url.scheme() != "https"
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
    {
        return Err("Runtime downloads require credential-free public HTTPS".into());
    }
    let host = url.host_str().ok_or("Missing resource host")?;
    let addresses: Vec<_> = tokio::net::lookup_host((
        host.trim_matches(['[', ']']),
        url.port_or_known_default().unwrap_or(443),
    ))
    .await
    .map_err(|_| "Cannot resolve runtime resource host")?
    .collect();
    if addresses.is_empty() || addresses.iter().any(|address| !public_ip(address.ip())) {
        return Err("Runtime resources must resolve only to public network addresses".into());
    }
    Ok(addresses)
}
fn public_ip(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(ip) => {
            let [a, b, _, _] = ip.octets();
            !(ip.is_private()
                || ip.is_loopback()
                || ip.is_link_local()
                || ip.is_broadcast()
                || ip.is_documentation()
                || ip.is_unspecified()
                || ip.is_multicast()
                || a == 0
                || (a == 100 && (64..=127).contains(&b))
                || a >= 240
                || (a == 198 && (b == 18 || b == 19)))
        }
        std::net::IpAddr::V6(ip) => {
            let first = ip.segments()[0];
            !(ip.is_loopback()
                || ip.is_unspecified()
                || ip.is_multicast()
                || (first & 0xfe00) == 0xfc00
                || (first & 0xffc0) == 0xfe80
                || (first == 0x2001 && ip.segments()[1] == 0x0db8)
                || ip.to_ipv4_mapped().is_some_and(|ip| !public_ip(ip.into())))
        }
    }
}
pub(super) fn post_raw(
    url: Url,
    content_type: &str,
    body: Vec<u8>,
    secret: Option<&str>,
    job: &Job,
) -> Result<Vec<u8>, String> {
    let runtime = shared_runtime()?;
    runtime.block_on(async {
        let operation = async {
            job.check()?;
            let mut req = shared_client()?
                .request(Method::POST, url)
                .header(reqwest::header::CONTENT_TYPE, content_type)
                .body(body);
            if let Some(secret) = secret {
                req = req.header("Authorization", secret);
            }
            let mut response = req.send().await.map_err(
                |_| "Image service connection failed (check address, credentials and service logs)",
            )?;
            if !response.status().is_success() {
                return Err(format!(
                    "Image service returned HTTP {}",
                    response.status().as_u16()
                ));
            }
            let mut bytes = Vec::new();
            while let Some(chunk) = response
                .chunk()
                .await
                .map_err(|_| "Image service response was interrupted")?
            {
                if bytes.len().saturating_add(chunk.len()) > 140 * 1024 * 1024 {
                    return Err("Image service response exceeds the size limit".into());
                }
                bytes.extend_from_slice(&chunk);
            }
            Ok(bytes)
        };
        tokio::select! {
            result = operation => result,
            _ = async {
                while job.check().is_ok() {
                    tokio::time::sleep(Duration::from_millis(25)).await;
                }
            } => Err("Image enhancement cancelled".into()),
        }
    })
}

pub(super) fn call_with_secret(
    config: &Configuration,
    secret: Option<&str>,
    path: &str,
    body: Option<Value>,
    job: &Job,
) -> Result<Value, String> {
    let url = endpoint(&config.endpoint)?
        .join(path)
        .map_err(|_| "Invalid API path")?;
    let bytes = request(
        url,
        if body.is_some() {
            Method::POST
        } else {
            Method::GET
        },
        body,
        secret,
        job,
        140 * 1024 * 1024,
        false,
    )?;
    serde_json::from_slice(&bytes).map_err(|_| "Image service returned invalid JSON".into())
}
pub(super) fn load_secret(root: &Path, id: &str) -> Result<Option<String>, String> {
    super::open_database(root.to_path_buf())?
        .plugin_credential(id, "enhancement_api")
        .map_err(|e| e.to_string())
}
fn call(
    root: &Path,
    id: &str,
    config: &Configuration,
    path: &str,
    body: Option<Value>,
    job: &Job,
) -> Result<Value, String> {
    let secret = load_secret(root, id)?;
    call_with_secret(config, secret.as_deref(), path, body, job)
}
pub fn probe(root: &Path, id: &str, config: &Configuration, job: &Job) -> Result<Value, String> {
    let secret = load_secret(root, id)?;
    let secret_ref = secret.as_deref();
    let cache_key = ProbeCacheKey {
        root: root.to_path_buf(),
        id: id.to_string(),
        endpoint: config.endpoint.clone(),
        upscaler: config.upscaler.clone(),
        inpaint_model: config.inpaint_model.clone(),
        outpaint: config.outpaint,
        secret_hash: secret_ref
            .map(|s| format!("{:x}", Sha256::digest(s.as_bytes())))
            .unwrap_or_default(),
    };
    if let Ok(guard) = probe_cache().lock()
        && let Some((cached_at, cached)) = guard.get(&cache_key)
        && cached_at.elapsed() < PROBE_CACHE_TTL
    {
        return Ok(cached.clone());
    }
    let value = match call_with_secret(config, secret_ref, "sdapi/v1/upscalers", None, job) {
        Ok(upscalers) => {
            let models = call_with_secret(config, secret_ref, "sdapi/v1/sd-models", None, job)
                .unwrap_or(Value::Null);
            job.check()?;
            let schema = call_with_secret(config, secret_ref, "openapi.json", None, job)
                .unwrap_or(Value::Null);
            job.check()?;
            let names: Vec<_> = upscalers
                .as_array()
                .ok_or("API did not return an upscaler list")?
                .iter()
                .filter_map(|v| v["name"].as_str())
                .collect();
            let selected =
                names.contains(&config.upscaler.as_str()) && neural_upscaler(&config.upscaler);
            // A generic img2img route does not identify an inpainting checkpoint.
            // A1111 exposes names, not tensor architecture; conservatively require an
            // explicitly selected checkpoint advertised as inpaint by the server.
            let inpaint_models: Vec<_> = models
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|model| model["title"].as_str())
                .filter(|name| name.len() <= 256 && name.to_ascii_lowercase().contains("inpaint"))
                .collect();
            let outpaint = schema["paths"]["/sdapi/v1/img2img"]["post"].is_object()
                && inpaint_models.contains(&config.inpaint_model.as_str());
            json!({"protocol":"automatic1111","upscalers":names,"selected_upscaler_available":selected,"outpaint_available":outpaint,"inpaint_models":inpaint_models})
        }
        Err(a1111_err) => {
            job.check()?;
            super::api_openai::probe(config, secret_ref, job).map_err(|_| a1111_err)?
        }
    };
    if let Ok(mut guard) = probe_cache().lock() {
        if guard.len() > 32 {
            guard.retain(|_, (t, _)| t.elapsed() < PROBE_CACHE_TTL);
        }
        guard.insert(cache_key, (Instant::now(), value.clone()));
    }
    Ok(value)
}
fn neural_upscaler(name: &str) -> bool {
    let normalized = name.trim().to_ascii_lowercase();
    !normalized.is_empty()
        && !["none", "lanczos", "nearest", "bilinear", "bicubic"]
            .iter()
            .any(|prefix| normalized.starts_with(prefix))
}
fn result(value: &Value) -> Result<DynamicImage, String> {
    let encoded = value
        .as_str()
        .ok_or("Image API did not return image data")?;
    let encoded = encoded
        .split_once(",")
        .filter(|(prefix, _)| prefix.starts_with("data:image/"))
        .map(|(_, v)| v)
        .unwrap_or(encoded);
    if encoded.len() > 140 * 1024 * 1024 {
        return Err("Image API result exceeds limits".into());
    }
    let bytes = STANDARD
        .decode(encoded)
        .map_err(|_| "Image API returned invalid base64")?;
    decode(&bytes)
}
pub fn upscale(
    root: &Path,
    id: &str,
    config: &Configuration,
    image: &DynamicImage,
    scale: f64,
    job: &Job,
) -> Result<DynamicImage, String> {
    if !neural_upscaler(&config.upscaler) {
        return Err("Choose a neural upscaler supplied by the API".into());
    }
    let capabilities = probe(root, id, config, job)?;
    if capabilities["selected_upscaler_available"] != true {
        return Err("The selected neural API upscaler is unavailable".into());
    }
    let response = call(
        root,
        id,
        config,
        "sdapi/v1/extra-single-image",
        Some(json!({
            "image":STANDARD.encode(png(image)?),"resize_mode":0,"upscaling_resize":scale,
            "upscaler_1":config.upscaler,"show_extras_results":true,
            "gfpgan_visibility":0,"codeformer_visibility":0,
        })),
        job,
    )?;
    let output = result(&response["image"])?;
    let expected = (
        f64::from(image.width()) * scale,
        f64::from(image.height()) * scale,
    );
    if (f64::from(output.width()) - expected.0).abs() > 2.0
        || (f64::from(output.height()) - expected.1).abs() > 2.0
    {
        return Err("Upscale API returned unexpected image dimensions".into());
    }
    Ok(output)
}

pub(super) fn outpaint_canvas(
    image: &DynamicImage,
    w: u32,
    h: u32,
) -> (DynamicImage, DynamicImage) {
    let ratio =
        (f64::from(w) / f64::from(image.width())).min(f64::from(h) / f64::from(image.height()));
    let fw = (f64::from(image.width()) * ratio)
        .round()
        .clamp(1.0, f64::from(w)) as u32;
    let fh = (f64::from(image.height()) * ratio)
        .round()
        .clamp(1.0, f64::from(h)) as u32;
    let rgba = image.to_rgba8();
    let foreground = resample::resize_lanczos3_parallel(&rgba, fw, fh, false, None).unwrap_or(rgba);
    let mut canvas = ImageBuffer::from_pixel(w, h, Rgba([0, 0, 0, 255]));
    let (x, y) = ((w - fw) / 2, (h - fh) / 2);
    imageops::overlay(&mut canvas, &foreground, i64::from(x), i64::from(y));
    let mut mask = ImageBuffer::from_pixel(w, h, Luma([255u8]));
    for py in y..y + fh {
        for px in x..x + fw {
            // A small in-image overlap lets diffusion join the generated margin.
            let edge = (if x > 0 { px - x } else { u32::MAX })
                .min(if y > 0 { py - y } else { u32::MAX })
                .min(if x + fw < w {
                    x + fw - 1 - px
                } else {
                    u32::MAX
                })
                .min(if y + fh < h {
                    y + fh - 1 - py
                } else {
                    u32::MAX
                });
            mask.put_pixel(
                px,
                py,
                Luma([if edge < 16 {
                    ((16 - edge) * 255 / 16) as u8
                } else {
                    0
                }]),
            );
        }
    }
    (
        DynamicImage::ImageRgba8(canvas),
        DynamicImage::ImageLuma8(mask),
    )
}
const MAX_OUTPAINT_EDGE: u32 = 1536;

pub(super) fn outpaint_working_dimensions(w: u32, h: u32) -> (u32, u32) {
    let longest = w.max(h);
    if longest <= MAX_OUTPAINT_EDGE {
        return (w, h);
    }
    let ratio = f64::from(MAX_OUTPAINT_EDGE) / f64::from(longest);
    let ww = ((f64::from(w) * ratio).round() as u32).clamp(8, MAX_OUTPAINT_EDGE);
    let wh = ((f64::from(h) * ratio).round() as u32).clamp(8, MAX_OUTPAINT_EDGE);
    (ww, wh)
}

pub fn outpaint(
    root: &Path,
    id: &str,
    config: &Configuration,
    image: &DynamicImage,
    w: u32,
    h: u32,
    job: &Job,
) -> Result<DynamicImage, String> {
    let (canvas, mask) = outpaint_canvas(image, w, h);
    if image.width() * h == image.height() * w {
        return Ok(canvas);
    }
    let capabilities = probe(root, id, config, job)?;
    if capabilities["outpaint_available"] != true {
        return Err("The selected API has no inpainting model or img2img capability".into());
    }
    if capabilities["protocol"] == "openai_images" {
        return super::api_openai::outpaint(root, id, config, image, w, h, job);
    }
    // Bound diffusion working dimensions so 4K/ultrawide displays never OOM
    // diffusion backends; composite the untouched native foreground back below.
    let (work_w, work_h) = outpaint_working_dimensions(w, h);
    let (work_canvas, work_mask) = if (work_w, work_h) == (w, h) {
        (canvas.clone(), mask.clone())
    } else {
        outpaint_canvas(image, work_w, work_h)
    };
    // Diffusion services commonly require multiples of eight. Pad only the
    // generated margin and crop back, preserving arbitrary native screen sizes.
    let (gw, gh) = (work_w.div_ceil(8) * 8, work_h.div_ceil(8) * 8);
    let mut padded = DynamicImage::new_rgba8(gw, gh);
    imageops::overlay(&mut padded, &work_canvas, 0, 0);
    let mut padded_mask = DynamicImage::ImageLuma8(ImageBuffer::from_pixel(gw, gh, Luma([255u8])));
    imageops::overlay(&mut padded_mask, &work_mask, 0, 0);
    let response = call(
        root,
        id,
        config,
        "sdapi/v1/img2img",
        Some(json!({
            "init_images":[STANDARD.encode(png(&padded)?)],"mask":STANDARD.encode(png(&padded_mask)?),
            "width":gw,"height":gh,"resize_mode":0,"inpaint_full_res":false,
            "inpainting_fill":1,"inpainting_mask_invert":0,"mask_blur":4,
            "denoising_strength":0.85,"steps":28,"cfg_scale":7,
            "prompt":format!("Continue the existing scene seamlessly. Preserve the subject and composition; match this image's lighting, color grading and existing texture. Preserve grain only where present in the source, without adding grain to smooth areas. Avoid oversharpening and plastic smoothing. {}",config.prompt),
            "batch_size":1,"n_iter":1,"send_images":true,"save_images":false,
            "override_settings":{"sd_model_checkpoint":config.inpaint_model},
            "override_settings_restore_afterwards":true,
        })),
        job,
    )?;
    let output = result(&response["images"][0])?;
    if output.dimensions() != (gw, gh) {
        return Err("Outpainting API did not return the requested dimensions".into());
    }
    let cropped = output.crop_imm(0, 0, work_w, work_h).to_rgba8();
    let mut pixels = if (work_w, work_h) == (w, h) {
        cropped
    } else {
        resample::resize_lanczos3_parallel(&cropped, w, h, false, None)?
    };
    // Retain the original scene exactly wherever the mask is black.
    let original = canvas.to_rgba8();
    let mask = mask.to_luma8();
    for (x, y, pixel) in pixels.enumerate_pixels_mut() {
        let alpha = u32::from(mask.get_pixel(x, y)[0]);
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
    use image::imageops::FilterType;
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
    };

    #[test]
    fn api_executes_upscale_and_masked_outpaint_at_arbitrary_native_dimensions() {
        let root = tempfile::tempdir().unwrap();
        super::super::open_database(root.path().into())
            .unwrap()
            .set_plugin_credential("test.api", "enhancement_api", "Bearer test-secret")
            .unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            // 3 probe requests (cached for 60s) + 1 upscale + 1 img2img = 5 total.
            for _ in 0..5 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut request_line = String::new();
                reader.read_line(&mut request_line).unwrap();
                let mut length = 0;
                let mut authenticated = false;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" {
                        break;
                    }
                    if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse::<usize>().unwrap();
                    }
                    if line.trim() == "authorization: Bearer test-secret" {
                        authenticated = true;
                    }
                }
                assert!(authenticated);
                let mut bytes = vec![0; length];
                reader.read_exact(&mut bytes).unwrap();
                let body: Value = if bytes.is_empty() {
                    Value::Null
                } else {
                    serde_json::from_slice(&bytes).unwrap()
                };
                let path = request_line.split_whitespace().nth(1).unwrap();
                let response = match path {
                    "/sdapi/v1/upscalers" => json!([{"name":"RealESRGAN"}]),
                    "/sdapi/v1/sd-models" => json!([{"title":"fixture inpainting model"}]),
                    "/openapi.json" => json!({"paths":{"/sdapi/v1/img2img":{"post":{}}}}),
                    "/sdapi/v1/extra-single-image" => {
                        assert_eq!(body["upscaler_1"], "RealESRGAN");
                        assert_eq!(body["upscaling_resize"], 2.0);
                        let input = result(&body["image"]).unwrap();
                        assert_eq!(input.dimensions(), (40, 80));
                        json!({"image":STANDARD.encode(png(&input.resize_exact(80,160,FilterType::Nearest)).unwrap())})
                    }
                    "/sdapi/v1/img2img" => {
                        assert_eq!(
                            (body["width"].as_u64(), body["height"].as_u64()),
                            (Some(240), Some(160))
                        );
                        let mask = result(&body["mask"]).unwrap().to_luma8();
                        assert_eq!(mask.get_pixel(0, 80)[0], 255);
                        assert_eq!(mask.get_pixel(118, 80)[0], 0);
                        assert_eq!(body["inpainting_mask_invert"], 0);
                        let generated = DynamicImage::ImageRgba8(ImageBuffer::from_pixel(
                            240,
                            160,
                            Rgba([200, 100, 20, 255]),
                        ));
                        json!({"images":[STANDARD.encode(png(&generated).unwrap())]})
                    }
                    _ => panic!("Unexpected endpoint"),
                };
                let bytes = serde_json::to_vec(&response).unwrap();
                write!(stream,"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",bytes.len()).unwrap();
                stream.write_all(&bytes).unwrap();
            }
        });
        let ticket = super::super::Ticket::begin(root.path(), "test.api").unwrap();
        let config = Configuration {
            execution: super::super::Execution::Api,
            endpoint: format!("http://{address}"),
            upscaler: "RealESRGAN".into(),
            outpaint: true,
            inpaint_model: "fixture inpainting model".into(),
            ..Default::default()
        };
        let original =
            DynamicImage::ImageRgba8(ImageBuffer::from_pixel(40, 80, Rgba([12, 34, 56, 255])));
        let restored = upscale(
            root.path(),
            "test.api",
            &config,
            &original,
            2.0,
            &ticket.job,
        )
        .unwrap();
        let output = outpaint(
            root.path(),
            "test.api",
            &config,
            &restored,
            237,
            160,
            &ticket.job,
        )
        .unwrap();
        assert_eq!(output.dimensions(), (237, 160));
        assert_eq!(output.to_rgba8().get_pixel(0, 80).0, [200, 100, 20, 255]);
        assert_eq!(output.to_rgba8().get_pixel(118, 80).0, [12, 34, 56, 255]);
        server.join().unwrap();
    }

    #[test]
    fn cancelling_a_stalled_service_drops_the_request_promptly() {
        let root = tempfile::tempdir().unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let (accepted_tx, accepted_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let server = std::thread::spawn(move || {
            let (_stream, _) = listener.accept().unwrap();
            accepted_tx.send(()).unwrap();
            release_rx.recv_timeout(Duration::from_secs(3)).unwrap();
        });
        let ticket = super::super::Ticket::begin(root.path(), "cancel.api").unwrap();
        let job = ticket.job.clone();
        let pending = std::thread::spawn(move || {
            request(
                Url::parse(&format!("http://{address}")).unwrap(),
                Method::GET,
                None,
                None,
                &job,
                1000,
                false,
            )
        });
        accepted_rx.recv_timeout(Duration::from_secs(3)).unwrap();
        ticket
            .job
            .cancelled
            .store(true, std::sync::atomic::Ordering::Relaxed);
        let started = std::time::Instant::now();
        assert!(pending.join().unwrap().unwrap_err().contains("cancelled"));
        assert!(started.elapsed() < Duration::from_secs(2));
        release_tx.send(()).unwrap();
        server.join().unwrap();
    }
    #[test]
    fn local_api_addresses_are_explicit_and_credentials_never_enter_urls() {
        assert!(endpoint("http://127.0.0.1:7860").is_ok());
        assert!(endpoint("http://192.168.1.2:7860").is_ok());
        assert!(endpoint("https://user:secret@service.test").is_err());
        assert!(endpoint("http://service.test").is_err());
        assert!(endpoint("https://service.test/?token=secret").is_err());
    }
    #[test]
    fn outpaint_mask_preserves_scene_and_generates_only_missing_margins() {
        let image =
            DynamicImage::ImageRgba8(ImageBuffer::from_pixel(40, 80, Rgba([12, 34, 56, 255])));
        let (canvas, mask) = outpaint_canvas(&image, 160, 80);
        assert_eq!(canvas.dimensions(), (160, 80));
        assert_eq!(mask.to_luma8().get_pixel(0, 40)[0], 255);
        assert_eq!(mask.to_luma8().get_pixel(80, 40)[0], 0);
        assert_eq!(canvas.to_rgba8().get_pixel(80, 40).0, [12, 34, 56, 255]);
    }
    #[test]
    fn outpaint_working_dimensions_bound_4k_and_ultrawide_preserving_aspect() {
        assert_eq!(outpaint_working_dimensions(237, 160), (237, 160));
        assert_eq!(outpaint_working_dimensions(1536, 864), (1536, 864));
        assert_eq!(outpaint_working_dimensions(3840, 2160), (1536, 864));
        assert_eq!(outpaint_working_dimensions(5120, 1440), (1536, 432));
        assert_eq!(outpaint_working_dimensions(2160, 3840), (864, 1536));
    }
}
