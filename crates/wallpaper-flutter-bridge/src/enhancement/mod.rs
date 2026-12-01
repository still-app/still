mod api;
mod api_openai;
mod builtin;
pub(crate) mod cache;
mod devices;
pub mod hardware;
mod jobs;
mod local;
mod local_devices;
mod native_process;
mod outpaint_local;
pub(crate) mod resample;
pub mod runtime_discovery;

use super::open_database;
use image::{DynamicImage, ImageDecoder, ImageFormat};
pub use jobs::{Job, Ticket};
pub use runtime_discovery::AcceleratorPreference;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    borrow::Cow,
    fs,
    io::{Cursor, Read},
    path::{Path, PathBuf},
};
use wallpaper_plugin_registry::PluginRegistry;
use wallpaper_plugin_sdk::{EnhancementMode, ImageEnhancementDescription};
use wallpaper_storage::Database;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Configuration {
    pub execution: Execution,
    pub model: String,
    pub endpoint: String,
    pub upscaler: String,
    pub outpaint: bool,
    pub prompt: String,
    /// Explicit checkpoint selected from the API capability response.
    pub inpaint_model: String,
    pub detail_strength: f32,
    /// Ordinals are hints only; a successful probe binds hardware and driver.
    pub vulkan_device: Option<u32>,
    pub vulkan_fingerprint: String,
    #[serde(default)]
    pub accelerator: AcceleratorPreference,
    #[serde(default)]
    pub runtime_override: String,
}
impl Default for Configuration {
    fn default() -> Self {
        Self {
            execution: Execution::Builtin,
            model: builtin::ALGO_AUTO.into(),
            endpoint: String::new(),
            upscaler: String::new(),
            outpaint: false,
            prompt: String::new(),
            inpaint_model: String::new(),
            detail_strength: 0.25,
            vulkan_device: None,
            vulkan_fingerprint: String::new(),
            accelerator: AcceleratorPreference::Auto,
            runtime_override: String::new(),
        }
    }
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Execution {
    #[default]
    Builtin,
    Download,
    Import,
    Api,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum Command {
    Inspect,
    Devices,
    Configure {
        config: Configuration,
        secret: Option<String>,
    },
    Prepare,
    Import {
        param: PathBuf,
        weights: PathBuf,
    },
    Probe,
    ApiProbe,
    Status,
    Cancel,
}

fn description_in(plugins: &Path, plugin_id: &str) -> Result<ImageEnhancementDescription, String> {
    PluginRegistry::discover_selected(plugins, plugin_id)
        .map_err(|e| e.to_string())?
        .find(plugin_id)
        .and_then(|plugin| plugin.image_processor())
        .and_then(|processor| processor.enhancement)
        .ok_or_else(|| "Installed plugin does not declare image enhancement".into())
}

pub fn description(root: &Path, plugin_id: &str) -> Result<ImageEnhancementDescription, String> {
    let paths =
        wallpaper_core::PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    description_in(&paths.plugins, plugin_id)
}
fn probe_key(id: &str) -> String {
    format!("image_enhancement_probe.{id}")
}
fn fingerprint(config: &Configuration) -> Result<String, String> {
    let capability = match config.execution {
        Execution::Api => {
            json!({"execution":config.execution,"endpoint":config.endpoint,"upscaler":config.upscaler,"inpaint_model":config.inpaint_model})
        }
        Execution::Download | Execution::Import => {
            json!({"execution":config.execution,"model":config.model,
            "vulkan_device":config.vulkan_device,"vulkan_fingerprint":config.vulkan_fingerprint,
            "accelerator":config.accelerator,"runtime_override":config.runtime_override})
        }
        Execution::Builtin => json!({
            "execution":config.execution,
            "model":config.model,
            "accelerator":config.accelerator,
            "runtime_override":config.runtime_override,
        }),
    };
    Ok(format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&capability).map_err(|e| e.to_string())?)
    ))
}
fn save_probe_with_db(
    database: &Database,
    id: &str,
    config: &Configuration,
    value: &Value,
) -> Result<(), String> {
    database
        .set_setting(
            &probe_key(id),
            &json!({"configuration":fingerprint(config)?,"result":value}).to_string(),
        )
        .map_err(|e| e.to_string())
}
fn config_key(id: &str) -> String {
    format!("image_enhancement.{id}")
}
fn configuration_with_db(database: &Database, id: &str) -> Result<Configuration, String> {
    database
        .setting(&config_key(id))
        .map_err(|e| e.to_string())?
        .map(|value| serde_json::from_str(&value).map_err(|e| e.to_string()))
        .transpose()
        .map(|v| v.unwrap_or_default())
}
pub fn configuration(root: &Path, id: &str) -> Result<Configuration, String> {
    configuration_with_db(&open_database(root.to_path_buf())?, id)
}
fn enabled_with_db(database: &Database, id: &str) -> Result<bool, String> {
    let value = database
        .setting("image_processing.preferences")
        .map_err(|e| e.to_string())?;
    let preferences: Value = value
        .map(|v| serde_json::from_str(&v))
        .transpose()
        .map_err(|e| e.to_string())?
        .unwrap_or(Value::Null);
    let disabled = preferences["disabled"]
        .as_array()
        .is_some_and(|v| v.iter().any(|entry| entry.as_str() == Some(id)));
    if disabled {
        return Ok(false);
    }
    let activated = preferences["activated"]
        .as_array()
        .is_some_and(|v| v.iter().any(|entry| entry.as_str() == Some(id)));
    // Readiness is not consent to enable a capability. Preserve explicit
    // activation/disable preferences for every backend, including CPU algorithms.
    Ok(activated)
}
pub fn execute(root: PathBuf, id: String, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Absolute portable root required".into());
    }
    if matches!(command, Command::Cancel | Command::Status) {
        return Ok(jobs::status(&root, &id, matches!(command, Command::Cancel)));
    }
    let descriptor = description(&root, &id)?;
    match command {
        Command::Devices => {
            let _ticket = Ticket::begin(&root, &id)?;
            let config = configuration(&root, &id).unwrap_or_default();
            let hw = hardware::detect();
            let data_dir = local::data_root(&root);
            let runtimes = runtime_discovery::discover(&data_dir, &id, &descriptor);
            let recommended = runtime_discovery::select_execution_plan(
                config.accelerator,
                &config.runtime_override,
                &hw,
                &runtimes,
            );
            let vk_devices = devices::enumerate().unwrap_or_default();
            Ok(json!({
                "backend": recommended.backend,
                "tested": false,
                "devices": vk_devices,
                "hardware": hw,
                "runtimes": runtimes,
                "recommended": recommended,
            }))
        }
        Command::Inspect => {
            let database = open_database(root.clone())?;
            let config = configuration_with_db(&database, &id)?;
            let hw = hardware::detect();
            let data_dir = local::data_root(&root);
            let runtimes = runtime_discovery::discover(&data_dir, &id, &descriptor);
            let plan = runtime_discovery::select_execution_plan(
                config.accelerator,
                &config.runtime_override,
                &hw,
                &runtimes,
            );
            let probe = database
                .setting(&probe_key(&id))
                .map_err(|e| e.to_string())?
                .and_then(|value| serde_json::from_str::<Value>(&value).ok())
                .filter(|value| {
                    value["configuration"].as_str() == fingerprint(&config).ok().as_deref()
                })
                .map(|value| value["result"].clone());
            let builtin_ready = config.execution == Execution::Builtin;
            let compatible = match config.execution {
                Execution::Builtin => true,
                Execution::Api => probe
                    .as_ref()
                    .is_some_and(|value| value["selected_upscaler_available"] == true),
                Execution::Download | Execution::Import => probe.as_ref().is_some_and(|value| {
                    value["compatible"] == true
                        && (value["device_binding"].is_object() || value["family"].is_string())
                        && (local::ready(&root, &id, &descriptor) || !runtimes.is_empty())
                }),
            };
            let local_outpaint_ready = config.execution != Execution::Api
                && outpaint_local::available(&local::data_root(&root));
            let api_outpaint_ready = config.execution == Execution::Api
                && config.outpaint
                && probe
                    .as_ref()
                    .is_some_and(|p| p["outpaint_available"] == true);
            let available: Vec<_> = descriptor
                .modes
                .iter()
                .filter_map(|(id, mode)| {
                    (compatible
                        && (*mode == EnhancementMode::Upscale
                            || api_outpaint_ready
                            || local_outpaint_ready))
                        .then_some(id)
                })
                .collect();
            let (active_backend, active_accelerator, device_name, fallback_reason): (
                String,
                String,
                String,
                Option<String>,
            ) = match config.execution {
                Execution::Api => (
                    "automatic1111".into(),
                    "remote".into(),
                    config.endpoint.clone(),
                    None,
                ),
                Execution::Download | Execution::Import
                    if probe
                        .as_ref()
                        .and_then(|p| p["device_binding"]["device"]["name"].as_str())
                        .is_some() =>
                {
                    let name = probe.as_ref().unwrap()["device_binding"]["device"]["name"]
                        .as_str()
                        .unwrap()
                        .to_string();
                    ("ncnn_vulkan".into(), "gpu".into(), name, None)
                }
                _ => (
                    plan.backend.clone(),
                    runtime_discovery::accelerator_label(plan.accelerator).into(),
                    plan.device_name.clone(),
                    plan.fallback_reason.clone(),
                ),
            };
            let local_supported = local::resource(&descriptor).is_ok() || !runtimes.is_empty();
            Ok(json!({
                "config": config,
                "has_secret": database.plugin_credential(&id, "enhancement_api").map_err(|e| e.to_string())?.is_some(),
                "os": std::env::consts::OS,
                "arch": std::env::consts::ARCH,
                "builtin_ready": builtin_ready,
                "builtin_algorithms": [
                    builtin::ALGO_AUTO,
                    builtin::ALGO_SPATIAL,
                    builtin::ALGO_ILLUSTRATION,
                    builtin::ALGO_TEXTURE,
                ],
                "backend": match config.execution {
                    Execution::Builtin => "cpu_spatial",
                    Execution::Download | Execution::Import => "ncnn_vulkan",
                    Execution::Api => "automatic1111",
                },
                "active_backend": active_backend,
                "active_accelerator": active_accelerator,
                "device_name": device_name,
                "fallback_reason": fallback_reason,
                "hardware": hw,
                "runtimes": runtimes,
                "recommended": plan,
                "inference_kind": match config.execution {
                    Execution::Builtin => "spatial_algorithm",
                    Execution::Download | Execution::Import => "neural",
                    Execution::Api => "external_service",
                },
                "outpaint_available": compatible && (api_outpaint_ready || local_outpaint_ready),
                "unsupported_reason": match config.execution {
                    Execution::Download | Execution::Import if !local_supported => {
                        local::resource(&descriptor).err()
                    }
                    _ => None,
                },
                "local_supported": local_supported,
                "prepared": builtin_ready || local::ready(&root, &id, &descriptor) || !runtimes.is_empty(),
                "imported": local::imported(&root, &id),
                "models": descriptor.models,
                "available_options": available,
                "probe": probe
            }))
        }
        Command::Configure { config, secret } => {
            let _ticket = Ticket::begin(&root, &id)?;
            if config.vulkan_fingerprint.len() != 64 && !config.vulkan_fingerprint.is_empty()
                || !config
                    .vulkan_fingerprint
                    .bytes()
                    .all(|v| v.is_ascii_hexdigit() && !v.is_ascii_uppercase())
                || config.vulkan_device.is_some_and(|id| id >= 32)
            {
                return Err("Invalid Vulkan device selection".into());
            }
            if config.execution == Execution::Api {
                api::endpoint(&config.endpoint)?;
                if config.upscaler.trim().is_empty() {
                    return Err("Select an API upscaler".into());
                }
            }
            if config.prompt.len() > 4000
                || config.model.len() > 128
                || config.upscaler.len() > 128
                || config.inpaint_model.len() > 256
                || config.runtime_override.len() > 128
                || !config.detail_strength.is_finite()
                || !(0.0..=1.0).contains(&config.detail_strength)
            {
                return Err("Enhancement configuration exceeds limits".into());
            }
            if config.execution == Execution::Api
                && config.outpaint
                && config.inpaint_model.trim().is_empty()
            {
                return Err(
                    "Select an inpainting checkpoint returned by the API capability test".into(),
                );
            }
            if secret
                .as_ref()
                .is_some_and(|v| v.len() > 4096 || v.contains(['\r', '\n']))
            {
                return Err("Invalid API credential".into());
            }
            api::invalidate_probe_cache(&id);
            let encoded = serde_json::to_string(&config).map_err(|e| e.to_string())?;
            let database = open_database(root)?;
            let reset_probe = secret.is_some()
                || fingerprint(&configuration_with_db(&database, &id)?)? != fingerprint(&config)?;
            database
                .with_transaction(|database| {
                    if let Some(secret) = secret {
                        if secret.is_empty() {
                            database.delete_plugin_credential(&id, "enhancement_api")?;
                        } else {
                            database.set_plugin_credential(&id, "enhancement_api", &secret)?;
                        }
                    }
                    database.set_setting(&config_key(&id), &encoded)?;
                    // Appearance controls do not make users retest hardware.
                    // Backend/model changes and credential replacement do.
                    if reset_probe {
                        database.set_setting(&probe_key(&id), "null")?;
                    }
                    Ok(())
                })
                .map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        Command::Prepare => {
            let ticket = Ticket::begin(&root, &id)?;
            local::prepare(&root, &id, &descriptor, &ticket.job)?;
            Ok(Value::Null)
        }
        Command::Import { param, weights } => {
            let ticket = Ticket::begin(&root, &id)?;
            local::import(&root, &id, &param, &weights, &ticket.job)?;
            Ok(Value::Null)
        }
        Command::Probe => {
            let ticket = Ticket::begin(&root, &id)?;
            let database = open_database(root.clone())?;
            let config = configuration_with_db(&database, &id)?;
            let hw = hardware::detect();
            let data_dir = local::data_root(&root);
            let runtimes = runtime_discovery::discover(&data_dir, &id, &descriptor);
            let plan = runtime_discovery::select_execution_plan(
                config.accelerator,
                &config.runtime_override,
                &hw,
                &runtimes,
            );
            database
                .set_setting(&probe_key(&id), "null")
                .map_err(|e| e.to_string())?;
            let mut value = if config.execution == Execution::Builtin {
                if let Some(rt) = runtime_discovery::matching_uniform(&plan, &runtimes)
                    && let Ok(probed) =
                        runtime_discovery::run_uniform_probe(rt, plan.accelerator, &ticket.job)
                {
                    probed
                } else {
                    builtin::self_test(&config.model, &ticket.job)?
                }
            } else if matches!(config.execution, Execution::Download | Execution::Import) {
                let override_rt = (!config.runtime_override.trim().is_empty())
                    .then(|| {
                        runtimes.iter().find(|r| {
                            r.id.eq_ignore_ascii_case(config.runtime_override.trim())
                                && r.protocol == runtime_discovery::RuntimeProtocol::UniformCli
                        })
                    })
                    .flatten();
                if let Some(rt) = override_rt {
                    runtime_discovery::run_uniform_probe(rt, plan.accelerator, &ticket.job)?
                } else {
                    local_devices::probe(&root, &id, &descriptor, &config, &ticket.job)?
                }
            } else {
                return Err("Use the API capability test for the selected external service".into());
            };
            runtime_discovery::enrich_probe(&mut value, &hw, &runtimes, &plan);
            save_probe_with_db(&database, &id, &config, &value)?;
            Ok(value)
        }
        Command::ApiProbe => {
            let ticket = Ticket::begin(&root, &id)?;
            let database = open_database(root.clone())?;
            let config = configuration_with_db(&database, &id)?;
            api::invalidate_probe_cache(&id);
            let value = api::probe(&root, &id, &config, &ticket.job)?;
            save_probe_with_db(&database, &id, &config, &value)?;
            Ok(value)
        }
        Command::Status | Command::Cancel => unreachable!(),
    }
}

fn require_mode(config: &Configuration, mode: EnhancementMode) -> Result<(), String> {
    if mode == EnhancementMode::Outpaint {
        if config.execution != Execution::Api {
            return Err("The selected local backend only scales/restores existing pixels; generative outpainting requires an explicitly selected inpainting service".into());
        }
        if !config.outpaint {
            return Err("AI outpainting requires an explicitly enabled inpainting API".into());
        }
    }
    Ok(())
}

pub struct Enhanced {
    pub path: PathBuf,
    pub metadata: Value,
}

pub fn enhance(
    root: &Path,
    id: &str,
    option: &str,
    input: &Path,
    width: u32,
    height: u32,
) -> Result<Enhanced, String> {
    let database = open_database(root.to_path_buf())?;
    if !enabled_with_db(&database, id)? {
        return Err("Image enhancement plugin is disabled".into());
    }
    let paths =
        wallpaper_core::PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    let descriptor = description_in(&paths.plugins, id)?;
    let mode = *descriptor
        .modes
        .get(option)
        .ok_or("Unknown enhancement mode")?;
    let config = configuration_with_db(&database, id)?;
    require_mode(&config, mode)?;
    let ticket = Ticket::begin(root, id)?;
    let job = &ticket.job;
    let input_bytes = read_input_bytes(input)?;
    let (iw, ih) = super::image_processing::image_reader(&input_bytes)?
        .into_dimensions()
        .map_err(|e| e.to_string())?;
    if !super::image_processing::valid_input_dimensions(iw, ih) {
        return Err("Image exceeds 150 megapixels or dimension limits".into());
    }
    let fill_cover = option == "fill" || option.ends_with("-fill");
    let scale = if fill_cover {
        (f64::from(width) / f64::from(iw)).max(f64::from(height) / f64::from(ih))
    } else {
        (f64::from(width) / f64::from(iw)).min(f64::from(height) / f64::from(ih))
    };
    let needs_upscale = scale > 1.0 && config.detail_strength > 0.0;
    let needs_outpaint = mode == EnhancementMode::Outpaint && (iw != width || ih != height);
    let mut metadata = json!({
        "original": input,
        "execution": config.execution,
        "mode": mode,
        "enhanced": needs_upscale,
        "outpainted": needs_outpaint,
        "width": width,
        "height": height
    });
    if !needs_upscale && !needs_outpaint {
        return Ok(Enhanced {
            path: input.to_path_buf(),
            metadata,
        });
    }
    let mut digest = Sha256::new();
    digest.update(b"still-enhancement-v10-bound-runtime-plan");
    digest.update(&input_bytes);
    digest.update(serde_json::to_vec(&config).map_err(|e| e.to_string())?);
    digest.update(serde_json::to_vec(&descriptor).map_err(|e| e.to_string())?);
    digest.update(option.as_bytes());
    digest.update(width.to_le_bytes());
    digest.update(height.to_le_bytes());
    let plan_hw = hardware::detect();
    let plan_runtimes = runtime_discovery::discover(&local::data_root(root), id, &descriptor);
    let active_plan = runtime_discovery::select_execution_plan(
        config.accelerator,
        &config.runtime_override,
        &plan_hw,
        &plan_runtimes,
    );
    digest.update(active_plan.backend.as_bytes());
    digest.update(runtime_discovery::accelerator_label(active_plan.accelerator).as_bytes());
    if config.execution == Execution::Import {
        digest.update(local::import_hash(root, id)?);
    }
    let hash = format!("{:x}", digest.finalize());
    let enhanced_root = paths.layout.cache.join("enhanced");
    let directory = enhanced_root.join(id);
    fs::create_dir_all(&directory).map_err(|e| e.to_string())?;
    cache::prune_on_startup_once(&enhanced_root, cache::DEFAULT_MAX_BYTES);
    let output = directory.join(format!("{hash}.png"));
    if output.is_file() {
        let (ow, oh) = image::ImageReader::open(&output)
            .map_err(|e| e.to_string())?
            .with_guessed_format()
            .map_err(|e| e.to_string())?
            .into_dimensions()
            .map_err(|e| e.to_string())?;
        if !super::image_processing::valid_input_dimensions(ow, oh) {
            return Err("Cached image exceeds processing dimension limits".into());
        }
        cache::touch_on_hit(&output);
        // Cached pixels need no GPU, but retain their actual generating device
        // rather than reporting a freshly selected/unexecuted backend.
        if let Ok(file) = fs::File::open(output.with_extension("json")) {
            let mut bytes = Vec::new();
            if file.take(65537).read_to_end(&mut bytes).is_ok()
                && bytes.len() <= 65536
                && let Ok(saved) = serde_json::from_slice::<Value>(&bytes)
            {
                for key in [
                    "algorithm",
                    "inference_device",
                    "active_backend",
                    "active_accelerator",
                    "device_name",
                    "fallback_reason",
                ] {
                    if let Some(value) = saved.get(key) {
                        metadata[key] = value.clone();
                    }
                }
            }
        }
        metadata["cache_hit"] = json!(true);
        return Ok(Enhanced {
            path: output,
            metadata,
        });
    }
    let original = decode(&input_bytes)?;
    let mut image = if needs_upscale {
        job.progress("inference", None);
        local_devices::dispatch_upscale(
            root,
            &paths,
            id,
            &descriptor,
            &config,
            &original,
            scale,
            job,
            &mut metadata,
        )?
    } else {
        original
    };
    job.check()?;
    if mode == EnhancementMode::Outpaint {
        job.progress("outpainting", None);
        image = match config.execution {
            Execution::Api => api::outpaint(root, id, &config, &image, width, height, job)?,
            Execution::Builtin | Execution::Download | Execution::Import => {
                let (outpainted, info) = outpaint_local::outpaint(
                    root,
                    &paths.layout.data,
                    &config,
                    &image,
                    width,
                    height,
                    job,
                )?;
                metadata["outpaint"] = info;
                outpainted
            }
        };
    }
    job.check()?;
    if !enabled_with_db(&database, id)? {
        return Err("Image enhancement plugin was disabled".into());
    }
    job.progress("saving", Some(0.98));
    cache::atomic_write_file(&output, |tmp| {
        image
            .save_with_format(tmp, ImageFormat::Png)
            .map_err(|e| e.to_string())?;
        job.check()
    })?;
    let sidecar = directory.join(format!("{hash}.json"));
    let meta_bytes = serde_json::to_vec_pretty(&metadata).map_err(|e| e.to_string())?;
    cache::atomic_write_file(&sidecar, |tmp| {
        fs::write(tmp, &meta_bytes).map_err(|e| e.to_string())
    })?;
    cache::prune_directory(
        &enhanced_root,
        cache::DEFAULT_MAX_BYTES,
        &[output.as_path(), sidecar.as_path()],
    );
    Ok(Enhanced {
        path: output,
        metadata,
    })
}

/// Conservative restoration keeps the original image's own texture and color
/// contribution. No synthetic noise is added to smooth or illustrated images.
fn retain_texture(original: &DynamicImage, restored: DynamicImage, strength: f32) -> DynamicImage {
    let mut result = restored.to_rgba8();
    let (w, h) = result.dimensions();
    if w == 0 || h == 0 {
        return DynamicImage::ImageRgba8(result);
    }
    let orig_rgba = match original {
        DynamicImage::ImageRgba8(img) => Cow::Borrowed(img),
        other => Cow::Owned(other.to_rgba8()),
    };
    let baseline = if orig_rgba.dimensions() == (w, h) {
        orig_rgba
    } else {
        match resample::resize_lanczos3_parallel(&orig_rgba, w, h, false, None) {
            Ok(resized) => Cow::Owned(resized),
            Err(_) => return DynamicImage::ImageRgba8(result),
        }
    };

    let keep = 1.0 - strength;
    let base_raw = baseline.as_raw();
    let res_raw = result.as_mut();
    let row_stride = (w as usize) * 4;
    let h_u = h as usize;
    let threads = if (w as usize).saturating_mul(h_u) < 16_384 {
        1
    } else {
        resample::worker_threads().min(h_u.max(1))
    };

    let blend_chunk = |dst: &mut [u8], src: &[u8]| {
        for (dp, sp) in dst
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .zip(src.as_chunks::<4>().0.iter())
        {
            dp[0] = (f32::from(sp[0]) * keep + f32::from(dp[0]) * strength).round() as u8;
            dp[1] = (f32::from(sp[1]) * keep + f32::from(dp[1]) * strength).round() as u8;
            dp[2] = (f32::from(sp[2]) * keep + f32::from(dp[2]) * strength).round() as u8;
            dp[3] = sp[3];
        }
    };

    if threads <= 1 {
        blend_chunk(res_raw, base_raw);
    } else {
        let rows_per_chunk = h_u.div_ceil(threads);
        let chunk_bytes = rows_per_chunk * row_stride;
        std::thread::scope(|scope| {
            let mut handles = Vec::with_capacity(threads);
            for (dst_chunk, src_chunk) in res_raw
                .chunks_mut(chunk_bytes)
                .zip(base_raw.chunks(chunk_bytes))
            {
                handles.push(scope.spawn(move || blend_chunk(dst_chunk, src_chunk)));
            }
            for handle in handles {
                let _ = handle.join();
            }
        });
    }

    DynamicImage::ImageRgba8(result)
}

fn read_input_bytes(path: &Path) -> Result<Vec<u8>, String> {
    let max_bytes = super::image_processing::MAX_INPUT_BYTES;
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    if file.metadata().map_err(|e| e.to_string())?.len() > max_bytes {
        return Err("Image exceeds 200 MiB".into());
    }
    let mut bytes = Vec::new();
    file.take(max_bytes + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() as u64 > max_bytes {
        return Err("Image exceeds 200 MiB".into());
    }
    Ok(bytes)
}

pub fn read_image(path: &Path) -> Result<DynamicImage, String> {
    decode(&read_input_bytes(path)?)
}
pub fn decode(bytes: &[u8]) -> Result<DynamicImage, String> {
    if bytes.len() as u64 > super::image_processing::MAX_INPUT_BYTES {
        return Err("Image exceeds 200 MiB".into());
    }
    let decoder = super::image_processing::image_reader(bytes)?
        .into_decoder()
        .map_err(|e| e.to_string())?;
    let (w, h) = decoder.dimensions();
    if !super::image_processing::valid_input_dimensions(w, h) {
        return Err("Image exceeds 150 megapixels or dimension limits".into());
    }
    DynamicImage::from_decoder(decoder).map_err(|e| e.to_string())
}
pub fn png(image: &DynamicImage) -> Result<Vec<u8>, String> {
    let mut bytes = Cursor::new(Vec::new());
    image
        .write_to(&mut bytes, ImageFormat::Png)
        .map_err(|e| e.to_string())?;
    Ok(bytes.into_inner())
}

#[cfg(test)]
mod tests;
