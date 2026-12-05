use super::{Configuration, Execution, Job, api, local_devices, native_process, read_image};
use image::{
    DynamicImage, GenericImageView, ImageBuffer,
    imageops::{self, FilterType},
};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::time::Duration;
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::{Read, Write},
    path::{Component, Path, PathBuf},
    sync::Arc,
};
use wallpaper_core::private_storage::{ensure_private_directory, protect_private_file};
use wallpaper_plugin_sdk::{ImageEnhancementDescription, InferenceResource};
fn private_directory(path: &Path) -> Result<(), String> {
    ensure_private_directory(path, true).map_err(|e| e.to_string())
}
pub(super) fn data_root(root: &Path) -> PathBuf {
    wallpaper_core::PortablePaths::open_root(root)
        .map(|paths| paths.layout.data)
        .unwrap_or_else(|_| root.to_path_buf())
}
fn owned_parent(root: &Path, category: &str, id: &str) -> Result<PathBuf, String> {
    let parent = data_root(root).join(category);
    private_directory(&parent)?;
    let parent = parent.join(id);
    private_directory(&parent)?;
    Ok(parent)
}
pub(super) fn safe_file(path: &Path) -> Result<(), String> {
    let metadata = fs::symlink_metadata(path).map_err(|e| e.to_string())?;
    if !metadata.is_file() {
        return Err("Runtime/model links are forbidden".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.nlink() != 1 {
            return Err("Runtime/model hard links are forbidden".into());
        }
    }
    Ok(())
}

pub fn resource(descriptor: &ImageEnhancementDescription) -> Result<&InferenceResource, String> {
    descriptor
        .resources
        .iter()
        .find(|item| item.os == std::env::consts::OS && item.arch == std::env::consts::ARCH)
        .ok_or_else(|| {
            "No NCNN Vulkan runtime is packaged for this OS/architecture; choose the CPU spatial algorithm or explicitly configure an API service"
                .into()
        })
}
pub(super) fn runtime_dir(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
) -> Result<PathBuf, String> {
    let resource = resource(descriptor)?;
    Ok(data_root(root)
        .join("runtimes")
        .join(id)
        .join(&resource.sha256))
}
pub fn ready(root: &Path, id: &str, descriptor: &ImageEnhancementDescription) -> bool {
    runtime_dir(root, id, descriptor).is_ok_and(|path| path.join("integrity.json").is_file())
}
pub fn imported(root: &Path, id: &str) -> Vec<String> {
    fs::read_dir(data_root(root).join("models").join(id))
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .filter_map(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            (valid_hash(&name)
                && entry.path().join("model.param").is_file()
                && entry.path().join("model.bin").is_file())
            .then_some(format!("imported:{name}"))
        })
        .collect()
}
fn valid_hash(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|v| v.is_ascii_hexdigit() && !v.is_ascii_uppercase())
}
fn hash_file(path: &Path, limit: u64) -> Result<String, String> {
    safe_file(path)?;
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    if !file.metadata().map_err(|e| e.to_string())?.is_file()
        || file.metadata().map_err(|e| e.to_string())?.len() > limit
    {
        return Err("Model/runtime file exceeds limits".into());
    }
    let mut digest = Sha256::new();
    let mut reader = file.take(limit + 1);
    let mut buffer = [0u8; 65536];
    let mut count = 0;
    loop {
        let n = reader.read(&mut buffer).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        count += n as u64;
        if count > limit {
            return Err("File exceeds limits".into());
        }
        digest.update(&buffer[..n]);
    }
    Ok(format!("{:x}", digest.finalize()))
}
pub fn prepare(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    job: &Job,
) -> Result<(), String> {
    let item = resource(descriptor)?;
    let destination = runtime_dir(root, id, descriptor)?;
    if destination.exists() {
        private_directory(&destination)?;
        if verify(&destination, item).is_ok() {
            return Ok(());
        }
    }
    let url = url::Url::parse(&item.url).map_err(|_| "Invalid runtime URL")?;
    if url.scheme() != "https" || !valid_hash(&item.sha256) {
        return Err("Runtime must have an HTTPS URL and pinned SHA-256".into());
    }
    let bytes = api::request(
        url,
        wallpaper_host_support::http_client::Method::Get,
        None,
        None,
        job,
        128 * 1024 * 1024,
        true,
    )?;
    if format!("{:x}", Sha256::digest(&bytes)) != item.sha256 {
        return Err("Runtime archive SHA-256 mismatch; nothing was installed".into());
    }
    job.check()?;
    job.progress("extracting", Some(0.95));
    let parent = owned_parent(root, "runtimes", id)?;
    let staging = tempfile::Builder::new()
        .prefix(".prepare-")
        .tempdir_in(&parent)
        .map_err(|e| e.to_string())?;
    private_directory(staging.path())?;
    let archive_path = staging.path().join(".archive.zip");
    fs::write(&archive_path, &bytes).map_err(|e| e.to_string())?;
    protect_private_file(&archive_path, false).map_err(|e| e.to_string())?;
    let mut archive =
        zip::ZipArchive::new(std::io::Cursor::new(bytes)).map_err(|e| e.to_string())?;
    if archive.len() > 128 {
        return Err("Too many runtime archive entries".into());
    }
    let mut total = 0u64;
    let mut integrity = BTreeMap::new();
    let mut names = BTreeSet::new();
    for index in 0..archive.len() {
        job.check()?;
        let mut entry = archive.by_index(index).map_err(|e| e.to_string())?;
        let name = entry
            .enclosed_name()
            .ok_or("Runtime archive contains an unsafe path")?
            .to_path_buf();
        if name
            .components()
            .any(|part| !matches!(part, Component::Normal(_)))
            || entry
                .unix_mode()
                .is_some_and(|mode| mode & 0o170000 == 0o120000)
        {
            return Err("Runtime archive links or unsafe paths are forbidden".into());
        }
        if !names.insert(name.clone()) {
            return Err("Duplicate runtime archive path".into());
        }
        if entry.is_dir() {
            continue;
        }
        let extension = name.extension().and_then(|v| v.to_str()).unwrap_or("");
        let allowed = name == Path::new(&item.executable)
            || (name.components().count() == 1 && extension == "dll")
            || (name.starts_with("models") && matches!(extension, "bin" | "param"))
            || name.to_string_lossy().starts_with("README");
        if !allowed {
            continue;
        }
        total = total
            .checked_add(entry.size())
            .ok_or("Runtime archive size overflow")?;
        if total > 256 * 1024 * 1024 {
            return Err("Extracted runtime exceeds 256 MiB".into());
        }
        let path = staging.path().join(&name);
        private_directory(path.parent().ok_or("Invalid archive entry")?)?;
        let mut file = fs::File::create(&path).map_err(|e| e.to_string())?;
        let copied = std::io::copy(&mut entry.by_ref().take(256 * 1024 * 1024 + 1), &mut file)
            .map_err(|e| e.to_string())?;
        if copied != entry.size() {
            return Err("Invalid runtime archive entry size".into());
        }
        file.flush().map_err(|e| e.to_string())?;
        protect_private_file(&path, false).map_err(|e| e.to_string())?;
        integrity.insert(
            name.to_string_lossy().replace('\\', "/"),
            hash_file(&path, 256 * 1024 * 1024)?,
        );
    }
    if !staging.path().join(&item.executable).is_file() {
        return Err("Runtime executable missing from archive".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(
            staging.path().join(&item.executable),
            fs::Permissions::from_mode(0o700),
        )
        .map_err(|e| e.to_string())?;
    }
    fs::write(
        staging.path().join("integrity.json"),
        serde_json::to_vec(&integrity).map_err(|e| e.to_string())?,
    )
    .map_err(|e| e.to_string())?;
    job.check()?;
    let previous = tempfile::Builder::new()
        .prefix(".previous-")
        .tempdir_in(parent)
        .map_err(|e| e.to_string())?;
    let backup = previous.path().join("runtime");
    if destination.exists() {
        fs::rename(&destination, &backup).map_err(|e| e.to_string())?;
    }
    if let Err(error) = fs::rename(staging.path(), &destination) {
        if backup.exists() {
            let _ = fs::rename(&backup, &destination);
        }
        return Err(error.to_string());
    }
    Ok(())
}
pub(super) fn verify(path: &Path, resource: &InferenceResource) -> Result<(), String> {
    private_directory(path)?;
    let archive_path = path.join(".archive.zip");
    if hash_file(&archive_path, 128 * 1024 * 1024)? != resource.sha256 {
        return Err("Runtime archive is missing or changed; prepare it again".into());
    }
    // Reconstruct expected digests from the pinned original archive. A mutable
    // integrity.json is useful diagnostics, never an authority for native code.
    let mut archive =
        zip::ZipArchive::new(fs::File::open(&archive_path).map_err(|e| e.to_string())?)
            .map_err(|e| e.to_string())?;
    if archive.len() > 128 {
        return Err("Too many runtime archive entries".into());
    }
    let mut expected = BTreeSet::new();
    let mut total = 0u64;
    for index in 0..archive.len() {
        let mut entry = archive.by_index(index).map_err(|e| e.to_string())?;
        let name = entry
            .enclosed_name()
            .ok_or("Unsafe runtime archive path")?
            .to_path_buf();
        if name
            .components()
            .any(|v| !matches!(v, Component::Normal(_)))
            || entry.unix_mode().is_some_and(|m| m & 0o170000 == 0o120000)
        {
            return Err("Runtime links are forbidden".into());
        }
        if entry.is_dir() {
            continue;
        }
        let extension = name.extension().and_then(|v| v.to_str()).unwrap_or("");
        let allowed = name == Path::new(&resource.executable)
            || (name.components().count() == 1 && extension == "dll")
            || (name.starts_with("models") && matches!(extension, "bin" | "param"))
            || name.to_string_lossy().starts_with("README");
        if !allowed {
            continue;
        }
        if !expected.insert(name.clone()) {
            return Err("Duplicate runtime archive path".into());
        }
        total = total
            .checked_add(entry.size())
            .ok_or("Runtime size overflow")?;
        if total > 256 * 1024 * 1024 {
            return Err("Extracted runtime exceeds 256 MiB".into());
        }
        let mut digest = Sha256::new();
        let mut buffer = [0u8; 65536];
        loop {
            let n = entry.read(&mut buffer).map_err(|e| e.to_string())?;
            if n == 0 {
                break;
            }
            digest.update(&buffer[..n]);
        }
        if hash_file(&path.join(&name), 256 * 1024 * 1024)? != format!("{:x}", digest.finalize()) {
            return Err("Local runtime integrity check failed; prepare the resource again".into());
        }
    }
    if !expected.contains(Path::new(&resource.executable)) {
        return Err("Runtime executable missing".into());
    }
    fn check_tree(
        root: &Path,
        path: &Path,
        expected: &BTreeSet<PathBuf>,
        depth: usize,
    ) -> Result<(), String> {
        if depth > 8 {
            return Err("Runtime directory nesting exceeds limits".into());
        }
        for entry in fs::read_dir(path).map_err(|e| e.to_string())? {
            let entry = entry.map_err(|e| e.to_string())?;
            let metadata = fs::symlink_metadata(entry.path()).map_err(|e| e.to_string())?;
            if metadata.is_dir() {
                private_directory(&entry.path())?;
                check_tree(root, &entry.path(), expected, depth + 1)?;
            } else {
                safe_file(&entry.path())?;
                let relative = entry
                    .path()
                    .strip_prefix(root)
                    .map_err(|e| e.to_string())?
                    .to_path_buf();
                if !expected.contains(&relative)
                    && relative != Path::new(".archive.zip")
                    && relative != Path::new("integrity.json")
                {
                    return Err("Unexpected file in native runtime directory; prepare again".into());
                }
            }
        }
        Ok(())
    }
    check_tree(path, path, &expected, 0)
}
pub fn import(
    root: &Path,
    id: &str,
    param: &Path,
    weights: &Path,
    job: &Job,
) -> Result<(), String> {
    if !param.is_absolute()
        || !weights.is_absolute()
        || param.extension().and_then(|v| v.to_str()) != Some("param")
        || weights.extension().and_then(|v| v.to_str()) != Some("bin")
    {
        return Err("Select an NCNN text .param and matching .bin file; ONNX/PTH/Safetensors are not supported by this runtime".into());
    }
    let file = fs::File::open(param).map_err(|e| e.to_string())?;
    let mut bytes = Vec::new();
    file.take(8 * 1024 * 1024 + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() > 8 * 1024 * 1024 {
        return Err("NCNN parameter file exceeds 8 MiB".into());
    }
    let text = std::str::from_utf8(&bytes).map_err(|_| "NCNN parameters must be text")?;
    let mut lines = text.lines();
    if lines.next().map(str::trim) != Some("7767517")
        || lines
            .next()
            .is_none_or(|line| line.split_whitespace().count() != 2)
    {
        return Err("Not a supported NCNN parameter file".into());
    }
    validate_param(text)?;
    if fs::metadata(weights).map_err(|e| e.to_string())?.len() == 0 {
        return Err("Model weights are empty".into());
    }
    let weight_hash = hash_file(weights, 512 * 1024 * 1024)?;
    let mut digest = Sha256::new();
    digest.update(&bytes);
    digest.update(&weight_hash);
    let hash = format!("{:x}", digest.finalize());
    let parent = owned_parent(root, "models", id)?;
    let destination = parent.join(&hash);
    if !destination.exists() {
        let staging = tempfile::Builder::new()
            .prefix(".import-")
            .tempdir_in(&parent)
            .map_err(|e| e.to_string())?;
        private_directory(staging.path())?;
        fs::write(staging.path().join("model.param"), bytes).map_err(|e| e.to_string())?;
        let target = staging.path().join("model.bin");
        let source = fs::File::open(weights).map_err(|e| e.to_string())?;
        let mut destination_file = fs::File::create(&target).map_err(|e| e.to_string())?;
        let copied = std::io::copy(
            &mut source.take(512 * 1024 * 1024 + 1),
            &mut destination_file,
        )
        .map_err(|e| e.to_string())?;
        if copied > 512 * 1024 * 1024 || hash_file(&target, 512 * 1024 * 1024)? != weight_hash {
            return Err("Model weights changed during import; nothing was installed".into());
        }
        // Release the write handle before tightening ACLs and atomically moving
        // the directory; Windows cannot rename a directory with an open child.
        drop(destination_file);
        protect_private_file(&staging.path().join("model.param"), false)
            .map_err(|e| e.to_string())?;
        protect_private_file(&target, false).map_err(|e| e.to_string())?;
        job.check()?;
        fs::rename(staging.path(), destination)
            .map_err(|e| format!("Could not commit imported model: {e}"))?;
    }
    let mut config = super::configuration(root, id)?;
    config.model = format!("imported:{hash}");
    config.execution = Execution::Import;
    let database = super::open_database(root.to_path_buf())?;
    database
        .with_transaction(|database| {
            database.set_setting(&super::config_key(id), &serde_json::to_string(&config)?)?;
            database.set_setting(&super::probe_key(id), "null")?;
            Ok(())
        })
        .map_err(|e| e.to_string())?;
    Ok(())
}
fn validate_param(text: &str) -> Result<(), String> {
    let mut lines = text.lines().filter(|line| !line.trim().is_empty());
    if lines.next().map(str::trim) != Some("7767517") {
        return Err("Not a text NCNN network".into());
    }
    let counts: Vec<_> = lines
        .next()
        .ok_or("Missing NCNN counts")?
        .split_whitespace()
        .map(str::parse::<usize>)
        .collect::<Result<_, _>>()
        .map_err(|_| "Invalid NCNN counts")?;
    if counts.len() != 2
        || counts[0] == 0
        || counts[0] > 4096
        || counts[1] == 0
        || counts[1] > 16384
    {
        return Err("NCNN network counts exceed supported limits".into());
    }
    let mut count = 0;
    for line in lines {
        if line.len() > 65536 {
            return Err("NCNN network line exceeds limits".into());
        }
        let fields: Vec<_> = line.split_whitespace().collect();
        if fields.len() < 4 {
            return Err("Invalid NCNN layer declaration".into());
        }
        let input = fields[2]
            .parse::<usize>()
            .map_err(|_| "Invalid NCNN layer inputs")?;
        let output = fields[3]
            .parse::<usize>()
            .map_err(|_| "Invalid NCNN layer outputs")?;
        if input > 1024 || output > 1024 || input + output > fields.len() - 4 {
            return Err("Invalid NCNN layer topology".into());
        }
        count += 1;
    }
    if count != counts[0] {
        return Err("NCNN layer count does not match the file".into());
    }
    Ok(())
}
fn imported_path(root: &Path, id: &str, model: &str) -> Result<PathBuf, String> {
    let hash = model
        .strip_prefix("imported:")
        .filter(|value| valid_hash(value))
        .ok_or("Select an imported NCNN x4 model")?;
    Ok(data_root(root).join("models").join(id).join(hash))
}
pub fn import_hash(root: &Path, id: &str) -> Result<String, String> {
    let config = super::configuration(root, id)?;
    let path = imported_path(root, id, &config.model)?;
    Ok(format!(
        "{}{}",
        hash_file(&path.join("model.param"), 8 * 1024 * 1024)?,
        hash_file(&path.join("model.bin"), 512 * 1024 * 1024)?
    ))
}
pub(super) fn selected_model(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
) -> Result<(PathBuf, String, u8), String> {
    if config.execution == Execution::Import {
        return Ok((imported_path(root, id, &config.model)?, "model".into(), 4));
    }
    let model = descriptor
        .models
        .iter()
        .find(|model| model.id == config.model)
        .or_else(|| {
            if config.model.is_empty() {
                descriptor.models.first()
            } else {
                None
            }
        })
        .ok_or("Select a supported x2 or x4 model")?;
    if !matches!(model.scale, 2 | 4) {
        return Err("This backend supports NCNN x2 and x4 models".into());
    }
    Ok((
        runtime_dir(root, id, descriptor)?.join("models"),
        model.id.clone(),
        model.scale as u8,
    ))
}
pub fn upscale(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
    image: &DynamicImage,
    scale: f64,
    job: &Arc<Job>,
) -> Result<(DynamicImage, Value), String> {
    let binding = local_devices::resolve(root, id, descriptor, config)?;
    let work_directory = tempfile::Builder::new()
        .prefix("ncnn-")
        .tempdir_in(
            wallpaper_core::PortablePaths::open_root(root)
                .map_err(|error| error.to_string())?
                .temporary,
        )
        .map_err(|e| e.to_string())?;
    let work = work_directory.path();
    let directory = runtime_dir(root, id, descriptor)?;
    verify(&directory, resource(descriptor)?)?;
    let (models, model, model_scale) = selected_model(root, id, descriptor, config)?;
    let scale_u32 = u32::from(model_scale);
    let executable = directory.join(&resource(descriptor)?.executable);
    let (iw, ih) = image.dimensions();
    if u64::from(iw) * u64::from(ih) > 32_000_000 {
        return Err(
            "Input image exceeds 32 MP local neural inference budget; use CPU spatial mode or downscale first"
                .into(),
        );
    }
    // Bound native output allocations too, using overlapping tiles for large
    // sources. Keep a full native-scale result only while it fits the host pixel budget.
    let max_scale = (32_000_000.0 / (f64::from(iw) * f64::from(ih)))
        .sqrt()
        .min(f64::from(model_scale))
        .min(scale)
        .max(1.0);
    let (ow, oh) = (
        ((f64::from(iw) * max_scale).floor() as u32).max(1),
        ((f64::from(ih) * max_scale).floor() as u32).max(1),
    );
    // NCNN already tiles GPU work internally. Avoid restarting its process and
    // loading the model for each host tile when the full image is bounded.
    if iw <= 4096 && ih <= 4096 && u64::from(iw) * u64::from(ih) <= 2_000_000 {
        job.check()?;
        let input = work.join("input.png");
        image
            .save_with_format(&input, image::ImageFormat::Png)
            .map_err(|e| e.to_string())?;
        let output = work.join("output.png");
        let outcome = native_process::run(
            native_process::Request {
                executable: &executable,
                models: &models,
                model: &model,
                scale: model_scale,
                input: &input,
                output: &output,
                device: Some(binding.runtime_id),
                timeout: Duration::from_secs(1800),
            },
            job,
        )?;
        local_devices::verify_run(&outcome, &binding)?;
        let result = read_image(&output)?;
        if result.dimensions() != (iw * scale_u32, ih * scale_u32) {
            return Err(format!(
                "Model output did not match expected x{model_scale} dimensions"
            ));
        }
        job.check()?;
        return Ok((
            result.resize_exact(ow, oh, FilterType::Lanczos3),
            json!(binding),
        ));
    }
    // Batch all overlapping 512x512 tiles into a single NCNN directory run
    // (`-i <tiles_in> -o <tiles_out>`) so the model loads only once.
    let tiles_in = work.join("tiles_in");
    let tiles_out = work.join("tiles_out");
    fs::create_dir_all(&tiles_in).map_err(|e| e.to_string())?;
    fs::create_dir_all(&tiles_out).map_err(|e| e.to_string())?;
    let tile = 512u32;
    let mut plan = Vec::new();
    let mut index = 0u32;
    for y in (0..ih).step_by(tile as usize) {
        for x in (0..iw).step_by(tile as usize) {
            job.check()?;
            let (x0, y0) = (x.saturating_sub(32), y.saturating_sub(32));
            let (x1, y1) = ((x + tile + 32).min(iw), (y + tile + 32).min(ih));
            let name = format!("tile_{index:04}.png");
            image
                .crop_imm(x0, y0, x1 - x0, y1 - y0)
                .save_with_format(tiles_in.join(&name), image::ImageFormat::Png)
                .map_err(|e| e.to_string())?;
            plan.push((name, x, y, x0, y0, x1, y1));
            index += 1;
        }
    }
    job.progress("inference", Some(0.15));
    let outcome = native_process::run(
        native_process::Request {
            executable: &executable,
            models: &models,
            model: &model,
            scale: model_scale,
            input: &tiles_in,
            output: &tiles_out,
            device: Some(binding.runtime_id),
            timeout: Duration::from_secs(1800),
        },
        job,
    )?;
    local_devices::verify_run(&outcome, &binding)?;
    let mut canvas = ImageBuffer::new(ow, oh);
    let total = plan.len().max(1) as f64;
    for (idx, (name, x, y, x0, y0, x1, y1)) in plan.into_iter().enumerate() {
        job.check()?;
        job.progress("inference", Some(0.85 + 0.12 * (idx as f64 / total)));
        let result = read_image(&tiles_out.join(&name))?;
        if result.dimensions() != ((x1 - x0) * scale_u32, (y1 - y0) * scale_u32) {
            return Err(format!(
                "Model tile output did not match expected x{model_scale} dimensions"
            ));
        }
        let (tw, th) = (tile.min(iw - x), tile.min(ih - y));
        let cropped = result
            .crop_imm(
                (x - x0) * scale_u32,
                (y - y0) * scale_u32,
                tw * scale_u32,
                th * scale_u32,
            )
            .to_rgba8();
        let left = (f64::from(x) * max_scale).floor() as u32;
        let top = (f64::from(y) * max_scale).floor() as u32;
        let right = (f64::from(x + tw) * max_scale).floor() as u32;
        let bottom = (f64::from(y + th) * max_scale).floor() as u32;
        let resized = imageops::resize(
            &cropped,
            (right - left).max(1),
            (bottom - top).max(1),
            FilterType::Lanczos3,
        );
        imageops::overlay(&mut canvas, &resized, i64::from(left), i64::from(top));
    }
    Ok((DynamicImage::ImageRgba8(canvas), json!(binding)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn imported_weights_are_closed_before_atomic_directory_commit() {
        let root = tempfile::tempdir().unwrap();
        let param = root.path().join("source.param");
        let weights = root.path().join("source.bin");
        fs::write(&param, "7767517\n1 1\nInput input 0 1 data\n").unwrap();
        fs::write(&weights, [1, 2, 3, 4]).unwrap();
        let id = "org.wallpaper.processor.super-resolution";
        let ticket = super::super::Ticket::begin(root.path(), id).unwrap();
        import(root.path(), id, &param, &weights, &ticket.job).unwrap();
        let config = super::super::configuration(root.path(), id).unwrap();
        assert_eq!(config.execution, Execution::Import);
        let directory = imported_path(root.path(), id, &config.model).unwrap();
        assert_eq!(fs::read(directory.join("model.bin")).unwrap(), [1, 2, 3, 4]);
        assert!(import_hash(root.path(), id).is_ok());
    }
}
