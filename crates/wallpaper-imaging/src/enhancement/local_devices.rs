use super::{
    Configuration, ImageEnhancementDescription, Job,
    devices::{self, Binding},
    local,
    native_process::{self, Outcome, Request},
};
use image::{DynamicImage, GenericImageView, ImageBuffer, Rgba};
use serde_json::{Value, json};
use std::{fs, path::Path, sync::Arc, time::Duration};

fn run_probe(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
    device: Option<u32>,
    job: &Arc<Job>,
) -> Result<Outcome, String> {
    let directory = local::runtime_dir(root, id, descriptor)?;
    let (models, model, model_scale) = local::selected_model(root, id, descriptor, config)?;
    let temporary = wallpaper_core::PortablePaths::open_root(root)
        .map_err(|e| e.to_string())?
        .temporary;
    let work = tempfile::Builder::new()
        .prefix("device-probe-")
        .tempdir_in(temporary)
        .map_err(|e| e.to_string())?;
    let input = work.path().join("input.png");
    let output = work.path().join("output.png");
    let image = DynamicImage::ImageRgba8(ImageBuffer::from_fn(32, 32, |x, y| {
        Rgba([(x * 8) as u8, (y * 8) as u8, 128, 255])
    }));
    fs::write(&input, super::png(&image)?).map_err(|e| e.to_string())?;
    let executable = directory.join(&local::resource(descriptor)?.executable);
    let mut result = native_process::run(
        Request {
            executable: &executable,
            models: &models,
            model: &model,
            scale: model_scale,
            input: &input,
            output: &output,
            device,
            timeout: Duration::from_secs(180),
        },
        job,
    )?;
    if result.success {
        let image = super::read_image(&output)?;
        let expected = 32 * u32::from(model_scale);
        if image.dimensions() != (expected, expected)
            || image
                .to_rgb8()
                .pixels()
                .all(|pixel| pixel.0.iter().all(|v| *v < 2))
        {
            result.success = false;
            result
                .diagnostics
                .push_str("\nThe device produced invalid or black model output");
        }
    }
    Ok(result)
}

pub fn probe(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
    job: &Arc<Job>,
) -> Result<Value, String> {
    let resource = local::resource(descriptor)?;
    native_process::require_inventory_protocol(&resource.sha256)?;
    local::verify(&local::runtime_dir(root, id, descriptor)?, resource)?;
    let hardware = devices::enumerate()?;
    // Legacy CLI adapter: -g -1 enumerates its own Vulkan order, then rejects
    // the invalid GPU before loading a model. This is not CPU inference and
    // is never accepted as a compatibility test. Do not run on an arbitrary
    // GPU merely to discover the ordinal of the user's explicit selection.
    let first = run_probe(root, id, descriptor, config, None, job)?;
    if first.success || !first.diagnostics.contains("invalid gpu device") {
        return Err(
            "This NCNN runtime does not support the verified inventory-only adapter".into(),
        );
    }
    let names = devices::runtime_names(&first.diagnostics);
    if names.is_empty() {
        return Err(format!(
            "NCNN did not report a mappable device inventory: {}",
            first.diagnostics
        ));
    }
    let mut candidates = Vec::new();
    let mut rejected = Vec::new();
    for (&runtime_id, name) in &names {
        match devices::map_runtime(runtime_id, &names, &hardware) {
            Ok(device) => candidates.push((runtime_id, device)),
            Err(reason) => rejected.push(
                json!({"runtime_id":runtime_id,"name":name,"compatible":false,"reason":reason}),
            ),
        }
    }
    let explicit = !config.vulkan_fingerprint.is_empty() || config.vulkan_device.is_some();
    candidates.retain(|(runtime_id, device)| {
        if !config.vulkan_fingerprint.is_empty() {
            device.fingerprint == config.vulkan_fingerprint
        } else {
            config.vulkan_device.is_none_or(|id| *runtime_id == id)
        }
    });
    if candidates.is_empty() {
        return Err(format!(
            "The selected Vulkan device cannot be bound to this runtime: {}",
            json!(rejected)
        ));
    }
    candidates.sort_by_key(|(id, device)| {
        (
            if device.kind == "discrete_gpu" { 0 } else { 1 },
            std::cmp::Reverse(device.memory_bytes),
            *id,
        )
    });
    let mut attempts = rejected;
    for (runtime_id, device) in candidates {
        job.check()?;
        job.progress("device_probe", None);
        let outcome = run_probe(root, id, descriptor, config, Some(runtime_id), job)?;
        let reported = devices::runtime_names(&outcome.diagnostics);
        let mapped = devices::map_runtime(runtime_id, &reported, &hardware);
        let compatible = outcome.success
            && mapped
                .as_ref()
                .is_ok_and(|v| v.fingerprint == device.fingerprint);
        let reason = if !outcome.success {
            outcome.require_success().err()
        } else {
            mapped.err()
        };
        attempts.push(
            json!({"runtime_id":runtime_id,"name":device.name,"fingerprint":device.fingerprint,
            "compatible":compatible,"reason":reason,"elapsed_ms":outcome.elapsed_ms,
            "observed_peak_process_memory_bytes":outcome.observed_peak_process_memory_bytes,
            "gpu_memory_measured":false}),
        );
        if compatible {
            let binding = Binding {
                runtime_id,
                device,
                inventory_fingerprint: devices::inventory_fingerprint(&hardware),
                runtime_sha256: resource.sha256.clone(),
            };
            return Ok(
                json!({"backend":"ncnn_vulkan","inference_kind":"neural","compatible":true,
                "outpaint_available":false,"selection":if explicit {"explicit"} else {"automatic"},
                "device_binding":binding,"devices":hardware,"attempts":attempts}),
            );
        }
        if explicit {
            break;
        }
    }
    Err(format!(
        "No tested Vulkan device could run the selected model: {}",
        json!(attempts)
    ))
}

pub fn resolve(
    root: &Path,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
) -> Result<Binding, String> {
    let database = super::open_database(root.to_path_buf())?;
    let value: Value = database
        .setting(&super::probe_key(id))
        .map_err(|e| e.to_string())?
        .and_then(|raw| serde_json::from_str(&raw).ok())
        .ok_or("Test the selected neural model/device before using it")?;
    if value["configuration"].as_str() != Some(super::fingerprint(config)?.as_str()) {
        return Err(
            "Neural model/device selection changed; run its compatibility test again".into(),
        );
    }
    let binding: Binding = serde_json::from_value(value["result"]["device_binding"].clone())
        .map_err(|_| "The neural backend has no verified device binding; test it again")?;
    if binding.runtime_sha256 != local::resource(descriptor)?.sha256 {
        return Err("Neural runtime changed; run its device compatibility test again".into());
    }
    let hardware = devices::enumerate()?;
    if binding.inventory_fingerprint != devices::inventory_fingerprint(&hardware) {
        return Err(
            "Vulkan hardware or driver identity/order changed; test device selection again".into(),
        );
    }
    Ok(binding)
}

pub fn verify_run(result: &Outcome, binding: &Binding) -> Result<(), String> {
    result.require_success()?;
    let names = devices::runtime_names(&result.diagnostics);
    if names.get(&binding.runtime_id) != Some(&binding.device.name) {
        return Err("NCNN device order changed during execution; output was discarded, test the device again".into());
    }
    Ok(())
}

pub(super) fn bounded_target(iw: u32, ih: u32, scale: f64) -> (u32, u32) {
    let bounded_scale = scale.min(4.0);
    let mut target_w = (f64::from(iw) * bounded_scale).round().clamp(1.0, 16384.0) as u32;
    let mut target_h = (f64::from(ih) * bounded_scale).round().clamp(1.0, 16384.0) as u32;
    if u64::from(target_w) * u64::from(target_h) > 30_000_000 {
        let shrink = (30_000_000.0 / (f64::from(target_w) * f64::from(target_h))).sqrt();
        target_w = (f64::from(target_w) * shrink).floor().max(1.0) as u32;
        target_h = (f64::from(target_h) * shrink).floor().max(1.0) as u32;
    }
    (target_w, target_h)
}

#[allow(clippy::too_many_arguments)]
pub(super) fn dispatch_upscale(
    root: &Path,
    paths: &wallpaper_core::PortablePaths,
    id: &str,
    descriptor: &ImageEnhancementDescription,
    config: &Configuration,
    original: &DynamicImage,
    scale: f64,
    job: &Arc<Job>,
    metadata: &mut Value,
) -> Result<DynamicImage, String> {
    use super::{
        AcceleratorPreference, Execution, api, builtin, hardware, retain_texture, runtime_discovery,
    };
    let (iw, ih) = original.dimensions();
    match config.execution {
        Execution::Builtin => {
            let (target_w, target_h) = bounded_target(iw, ih, scale);
            let hw = hardware::detect();
            let runtimes = runtime_discovery::discover(&paths.layout.data, id, descriptor);
            let plan = runtime_discovery::select_execution_plan(
                config.accelerator,
                &config.runtime_override,
                &hw,
                &runtimes,
            );
            let uniform = (config.accelerator != AcceleratorPreference::Cpu)
                .then(|| runtime_discovery::matching_uniform(&plan, &runtimes))
                .flatten();
            let uniform_model = if config.model.starts_with("builtin-") {
                uniform
                    .and_then(|rt| rt.models.first().map(String::as_str))
                    .unwrap_or("realesrgan-x4plus")
            } else {
                config.model.as_str()
            };
            if let Some(rt) = uniform {
                match runtime_discovery::run_uniform_upscale(
                    rt,
                    plan.accelerator,
                    uniform_model,
                    None,
                    original,
                    &paths.temporary,
                    job,
                ) {
                    Ok(restored) => {
                        metadata["active_backend"] = json!(rt.id);
                        metadata["active_accelerator"] = json!(plan.accelerator);
                        metadata["device_name"] = json!(plan.device_name);
                        let sized = restored.resize_exact(
                            target_w,
                            target_h,
                            image::imageops::FilterType::Lanczos3,
                        );
                        return Ok(retain_texture(original, sized, config.detail_strength));
                    }
                    Err(err) => {
                        job.check()?;
                        metadata["fallback_reason"] = json!(err);
                    }
                }
            }
            {
                let (upscaled, resolved_algo) = builtin::upscale(
                    original,
                    target_w,
                    target_h,
                    &config.model,
                    config.detail_strength,
                    job,
                )?;
                metadata["algorithm"] = json!(resolved_algo);
                metadata["active_backend"] = json!("cpu_spatial");
                metadata["active_accelerator"] = json!("cpu");
                metadata["device_name"] = json!(hw.cpu.brand);
                if metadata.get("fallback_reason").is_none()
                    && let Some(reason) = plan.fallback_reason
                {
                    metadata["fallback_reason"] = json!(reason);
                }
                Ok(upscaled)
            }
        }
        Execution::Api => {
            let restored = api::upscale(root, id, config, original, scale.min(4.0), job)?;
            metadata["active_backend"] = json!("automatic1111");
            metadata["active_accelerator"] = json!("remote");
            metadata["device_name"] = json!(config.endpoint);
            Ok(retain_texture(original, restored, config.detail_strength))
        }
        Execution::Download | Execution::Import => {
            let explicit_gpu =
                !config.vulkan_fingerprint.is_empty() || config.vulkan_device.is_some();
            // Dispatch UniformCli runtimes (OpenVINO / ONNX / CoreML / RKNN / Hailo / Coral)
            // when the user explicitly selected a runtime override or a non-GPU accelerator.
            if !explicit_gpu
                && (!config.runtime_override.trim().is_empty()
                    || matches!(
                        config.accelerator,
                        AcceleratorPreference::Npu
                            | AcceleratorPreference::Tpu
                            | AcceleratorPreference::Cpu
                    ))
            {
                let hw = hardware::detect();
                let data_dir = local::data_root(root);
                let runtimes = runtime_discovery::discover(&data_dir, id, descriptor);
                let plan = runtime_discovery::select_execution_plan(
                    config.accelerator,
                    &config.runtime_override,
                    &hw,
                    &runtimes,
                );
                let uniform = runtime_discovery::matching_uniform(&plan, &runtimes);
                if let Some(rt) = uniform {
                    let (target_w, target_h) = bounded_target(iw, ih, scale);
                    let uniform_model = if config.model.starts_with("builtin-") {
                        rt.models
                            .first()
                            .map(String::as_str)
                            .unwrap_or("realesrgan-x4plus")
                    } else {
                        config.model.as_str()
                    };
                    let restored = runtime_discovery::run_uniform_upscale(
                        rt,
                        plan.accelerator,
                        uniform_model,
                        None,
                        original,
                        &paths.temporary,
                        job,
                    )?;
                    metadata["active_backend"] = json!(rt.id);
                    metadata["active_accelerator"] = json!(plan.accelerator);
                    metadata["device_name"] = json!(plan.device_name);
                    let sized = restored.resize_exact(
                        target_w,
                        target_h,
                        image::imageops::FilterType::Lanczos3,
                    );
                    return Ok(retain_texture(original, sized, config.detail_strength));
                }
            }
            match local::upscale(root, id, descriptor, config, original, scale, job) {
                Ok((restored, device)) => {
                    metadata["active_backend"] = json!("ncnn_vulkan");
                    metadata["active_accelerator"] = json!("gpu");
                    if let Some(name) = device["device"]["name"].as_str() {
                        metadata["device_name"] = json!(name);
                    }
                    metadata["inference_device"] = device;
                    Ok(retain_texture(original, restored, config.detail_strength))
                }
                Err(err) if !explicit_gpu && config.accelerator == AcceleratorPreference::Auto => {
                    job.check()?;
                    let (target_w, target_h) = bounded_target(iw, ih, scale);
                    let hw = hardware::detect();
                    let (upscaled, resolved_algo) = builtin::upscale(
                        original,
                        target_w,
                        target_h,
                        builtin::ALGO_AUTO,
                        config.detail_strength,
                        job,
                    )?;
                    metadata["algorithm"] = json!(resolved_algo);
                    metadata["active_backend"] = json!("cpu_spatial");
                    metadata["active_accelerator"] = json!("cpu");
                    metadata["device_name"] = json!(hw.cpu.brand);
                    metadata["fallback_reason"] = json!(err);
                    Ok(upscaled)
                }
                Err(err) => Err(err),
            }
        }
    }
}
