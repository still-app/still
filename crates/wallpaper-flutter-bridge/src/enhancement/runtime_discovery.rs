//! Portable in-place neural runtime discovery and plug-and-play dispatch.
//!
//! Users or distributions can drop portable inference runtimes into
//! `<data_dir>/runtimes/{ncnn,onnxruntime,openvino,coreml,edgetpu,rknn,hailo}/`
//! (or use the pinned NCNN archive under `runtimes/<plugin-id>/<sha256>/`).
//! Every executable is checked with `safe_file` (no symlinks / hard links)
//! before execution, and `Auto` always falls back cleanly to built-in CPU.

use super::{
    Job,
    hardware::{AcceleratorKind, HardwareInventory},
    local, read_image,
};
use image::{DynamicImage, GenericImageView};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::Arc,
    time::{Duration, Instant},
};
use wallpaper_plugin_sdk::ImageEnhancementDescription;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AcceleratorPreference {
    #[default]
    Auto,
    Gpu,
    Npu,
    Tpu,
    Cpu,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RuntimeProtocol {
    UniformCli,
    NcnnLegacy,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiscoveredRuntime {
    pub id: String,
    pub family: String,
    pub name: String,
    pub executable: PathBuf,
    pub accelerators: Vec<AcceleratorKind>,
    pub protocol: RuntimeProtocol,
    pub models: Vec<String>,
    pub verified: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecutionPlan {
    pub backend: String,
    pub accelerator: AcceleratorKind,
    pub runtime_id: Option<String>,
    pub device_name: String,
    pub fallback_reason: Option<String>,
}

#[derive(Deserialize)]
struct RuntimeManifest {
    name: Option<String>,
    executable: Option<String>,
    accelerators: Option<Vec<AcceleratorKind>>,
}

struct FamilySpec {
    dir: &'static str,
    display: &'static str,
    default_accelerators: &'static [AcceleratorKind],
    candidate_bins: &'static [&'static str],
    model_exts: &'static [&'static str],
}

const PORTABLE_FAMILIES: &[FamilySpec] = &[
    FamilySpec {
        dir: "ncnn",
        display: "Portable NCNN Runtime",
        default_accelerators: &[AcceleratorKind::Gpu],
        candidate_bins: &["still-sr-ncnn", "realesrgan-ncnn-vulkan"],
        model_exts: &["param"],
    },
    FamilySpec {
        dir: "onnxruntime",
        display: "ONNX Runtime (DirectML/CUDA/NPU/CPU)",
        default_accelerators: &[
            AcceleratorKind::Gpu,
            AcceleratorKind::Npu,
            AcceleratorKind::Cpu,
        ],
        candidate_bins: &["still-sr-ort", "still-sr-onnxruntime", "onnxruntime-sr"],
        model_exts: &["onnx"],
    },
    FamilySpec {
        dir: "openvino",
        display: "OpenVINO (Intel GPU/NPU/CPU)",
        default_accelerators: &[
            AcceleratorKind::Npu,
            AcceleratorKind::Gpu,
            AcceleratorKind::Cpu,
        ],
        candidate_bins: &["still-sr-openvino", "openvino-sr"],
        model_exts: &["xml", "onnx"],
    },
    FamilySpec {
        dir: "coreml",
        display: "CoreML (Apple Neural Engine/GPU)",
        default_accelerators: &[
            AcceleratorKind::Npu,
            AcceleratorKind::Gpu,
            AcceleratorKind::Cpu,
        ],
        candidate_bins: &["still-sr-coreml", "coreml-sr"],
        model_exts: &["mlmodelc", "mlpackage"],
    },
    FamilySpec {
        dir: "edgetpu",
        display: "Coral Edge TPU Runtime",
        default_accelerators: &[AcceleratorKind::Tpu],
        candidate_bins: &["still-sr-edgetpu", "edgetpu-sr"],
        model_exts: &["tflite"],
    },
    FamilySpec {
        dir: "rknn",
        display: "Rockchip RKNN NPU Runtime",
        default_accelerators: &[AcceleratorKind::Npu],
        candidate_bins: &["still-sr-rknn", "rknn-sr"],
        model_exts: &["rknn"],
    },
    FamilySpec {
        dir: "hailo",
        display: "Hailo NPU Runtime",
        default_accelerators: &[AcceleratorKind::Npu],
        candidate_bins: &["still-sr-hailo", "hailo-sr"],
        model_exts: &["hef"],
    },
];

/// Discover all safe portable runtimes under `<data_dir>/runtimes/`.
pub fn discover(
    data_dir: &Path,
    plugin_id: &str,
    descriptor: &ImageEnhancementDescription,
) -> Vec<DiscoveredRuntime> {
    let mut found = Vec::new();
    let runtimes_root = data_dir.join("runtimes");

    // 1. Existing pinned NCNN runtime under runtimes/<plugin-id>/<sha256>/
    if let Ok(resource) = local::resource(descriptor) {
        let pinned_dir = runtimes_root.join(plugin_id).join(&resource.sha256);
        let exe = pinned_dir.join(&resource.executable);
        if local::safe_file(&exe).is_ok() && pinned_dir.join("integrity.json").is_file() {
            let models = scan_models(&pinned_dir.join("models"), &["param"]);
            found.push(DiscoveredRuntime {
                id: "ncnn_pinned".into(),
                family: "ncnn".into(),
                name: "Real-ESRGAN NCNN Vulkan (pinned)".into(),
                executable: exe,
                accelerators: vec![AcceleratorKind::Gpu],
                protocol: RuntimeProtocol::NcnnLegacy,
                models,
                verified: true,
            });
        }
    }

    // 2. Portable drop-in runtimes under runtimes/{ncnn,onnxruntime,openvino,...}/
    for spec in PORTABLE_FAMILIES {
        let dir = runtimes_root.join(spec.dir);
        if !dir.is_dir() || fs::symlink_metadata(&dir).is_ok_and(|m| !m.is_dir()) {
            continue;
        }
        let manifest = read_manifest(&dir);
        let Some(executable) = find_safe_executable(
            &dir,
            manifest.as_ref().and_then(|m| m.executable.as_deref()),
            spec.candidate_bins,
        ) else {
            continue;
        };
        let accelerators = manifest
            .as_ref()
            .and_then(|m| m.accelerators.clone())
            .filter(|a| !a.is_empty())
            .unwrap_or_else(|| spec.default_accelerators.to_vec());
        let name = manifest
            .as_ref()
            .and_then(|m| m.name.clone())
            .filter(|n| !n.trim().is_empty())
            .unwrap_or_else(|| spec.display.into());
        let is_legacy_ncnn = executable
            .file_stem()
            .and_then(|s| s.to_str())
            .is_some_and(|s| s.eq_ignore_ascii_case("realesrgan-ncnn-vulkan"));
        let models = scan_models(&dir.join("models"), spec.model_exts);
        found.push(DiscoveredRuntime {
            id: spec.dir.into(),
            family: spec.dir.into(),
            name,
            executable,
            accelerators,
            protocol: if is_legacy_ncnn {
                RuntimeProtocol::NcnnLegacy
            } else {
                RuntimeProtocol::UniformCli
            },
            models,
            verified: true,
        });
    }

    found
}

fn read_manifest(dir: &Path) -> Option<RuntimeManifest> {
    let path = dir.join("runtime.json");
    if local::safe_file(&path).is_err() {
        return None;
    }
    let file = fs::File::open(&path).ok()?;
    let mut bytes = Vec::new();
    file.take(16385).read_to_end(&mut bytes).ok()?;
    if bytes.len() > 16384 {
        return None;
    }
    serde_json::from_slice(&bytes).ok()
}

fn find_safe_executable(
    dir: &Path,
    manifest_exe: Option<&str>,
    candidates: &[&str],
) -> Option<PathBuf> {
    let mut names: Vec<String> = Vec::new();
    if let Some(exe) = manifest_exe {
        let p = Path::new(exe);
        if p.components().count() == 1 && !exe.contains("..") {
            names.push(exe.to_string());
        }
    }
    for base in candidates {
        #[cfg(windows)]
        {
            names.push(format!("{base}.exe"));
            names.push((*base).to_string());
        }
        #[cfg(not(windows))]
        {
            names.push((*base).to_string());
        }
    }
    for name in names {
        let candidate = dir.join(&name);
        if local::safe_file(&candidate).is_ok() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                if let Ok(meta) = fs::metadata(&candidate)
                    && (meta.permissions().mode() & 0o111) == 0
                {
                    continue;
                }
            }
            return Some(candidate);
        }
    }
    None
}

fn scan_models(models_dir: &Path, allowed_exts: &[&str]) -> Vec<String> {
    let mut names = Vec::new();
    if let Ok(entries) = fs::read_dir(models_dir) {
        for entry in entries.flatten().take(64) {
            let path = entry.path();
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if allowed_exts.iter().any(|a| a.eq_ignore_ascii_case(ext))
                && let Some(stem) = path.file_stem().and_then(|s| s.to_str())
            {
                names.push(stem.to_string());
            }
        }
    }
    names.sort();
    names.dedup();
    names
}

/// Select the best execution plan given user accelerator preference, optional
/// runtime override, real detected hardware, and discovered portable runtimes.
/// Always succeeds by falling back to built-in multi-core CPU spatial engine.
pub fn select_execution_plan(
    pref: AcceleratorPreference,
    runtime_override: &str,
    hardware: &HardwareInventory,
    runtimes: &[DiscoveredRuntime],
) -> ExecutionPlan {
    let filter_override = |rt: &&DiscoveredRuntime| {
        runtime_override.trim().is_empty()
            || rt.id.eq_ignore_ascii_case(runtime_override.trim())
            || rt.family.eq_ignore_ascii_case(runtime_override.trim())
    };
    let match_for = |kind: AcceleratorKind| -> Option<&DiscoveredRuntime> {
        if !hardware.has_kind(kind) {
            return None;
        }
        runtimes
            .iter()
            .filter(|rt| rt.verified && rt.accelerators.contains(&kind))
            .filter(filter_override)
            .max_by_key(|rt| {
                // Prefer UniformCli portable runtimes when models are present, else pinned NCNN.
                let has_models = usize::from(!rt.models.is_empty());
                let is_uniform = usize::from(rt.protocol == RuntimeProtocol::UniformCli);
                (has_models, is_uniform)
            })
    };

    let priority: &[AcceleratorKind] = match pref {
        AcceleratorPreference::Auto => &[
            AcceleratorKind::Gpu,
            AcceleratorKind::Npu,
            AcceleratorKind::Tpu,
            AcceleratorKind::Cpu,
        ],
        AcceleratorPreference::Gpu => &[AcceleratorKind::Gpu],
        AcceleratorPreference::Npu => &[AcceleratorKind::Npu],
        AcceleratorPreference::Tpu => &[AcceleratorKind::Tpu],
        AcceleratorPreference::Cpu => &[AcceleratorKind::Cpu],
    };

    for &kind in priority {
        if let Some(rt) = match_for(kind) {
            return ExecutionPlan {
                backend: rt.id.clone(),
                accelerator: kind,
                runtime_id: Some(rt.id.clone()),
                device_name: hardware.primary_name(kind),
                fallback_reason: None,
            };
        }
    }

    let fallback_reason = match pref {
        AcceleratorPreference::Cpu => None,
        AcceleratorPreference::Auto => {
            if runtimes.is_empty() {
                Some("No neural runtime installed in StillData/runtimes/; using built-in multi-core CPU spatial engine".into())
            } else {
                Some("No installed runtime matched detected hardware; using built-in multi-core CPU spatial engine".into())
            }
        }
        AcceleratorPreference::Gpu => Some(if hardware.gpus.is_empty() {
            "No hardware GPU detected; falling back to built-in multi-core CPU spatial engine"
                .into()
        } else {
            "GPU detected, but no compatible GPU runtime is installed in StillData/runtimes/; using built-in multi-core CPU spatial engine".into()
        }),
        AcceleratorPreference::Npu => Some(if hardware.npus.is_empty() {
            "No hardware NPU detected on this device; falling back to built-in multi-core CPU spatial engine".into()
        } else {
            "NPU detected, but no compatible NPU runtime is installed in StillData/runtimes/; using built-in multi-core CPU spatial engine".into()
        }),
        AcceleratorPreference::Tpu => Some(if hardware.tpus.is_empty() {
            "No hardware TPU detected on this device; falling back to built-in multi-core CPU spatial engine".into()
        } else {
            "TPU detected, but no compatible TPU runtime is installed in StillData/runtimes/; using built-in multi-core CPU spatial engine".into()
        }),
    };

    ExecutionPlan {
        backend: "cpu_spatial".into(),
        accelerator: AcceleratorKind::Cpu,
        runtime_id: None,
        device_name: hardware.cpu.brand.clone(),
        fallback_reason,
    }
}

pub fn enrich_probe(
    value: &mut Value,
    hw: &HardwareInventory,
    runtimes: &[DiscoveredRuntime],
    plan: &ExecutionPlan,
) {
    if let Some(obj) = value.as_object_mut() {
        let active_backend = obj
            .get("backend")
            .and_then(Value::as_str)
            .unwrap_or(&plan.backend)
            .to_string();
        let active_accel = obj
            .get("accelerator")
            .and_then(Value::as_str)
            .map(String::from)
            .unwrap_or_else(|| {
                if active_backend == "ncnn_vulkan" {
                    "gpu".into()
                } else {
                    accelerator_label(plan.accelerator).into()
                }
            });
        let device_name = obj
            .get("device_binding")
            .and_then(|b| b["device"]["name"].as_str())
            .map(String::from)
            .unwrap_or_else(|| plan.device_name.clone());
        obj.insert("hardware".into(), json!(hw));
        obj.insert("runtimes".into(), json!(runtimes));
        obj.insert("active_backend".into(), json!(active_backend));
        obj.insert("active_accelerator".into(), json!(active_accel));
        obj.insert("device_name".into(), json!(device_name));
        obj.insert("fallback_reason".into(), json!(plan.fallback_reason));
    }
}

pub fn accelerator_label(kind: AcceleratorKind) -> &'static str {
    match kind {
        AcceleratorKind::Cpu => "cpu",
        AcceleratorKind::Gpu => "gpu",
        AcceleratorKind::Npu => "npu",
        AcceleratorKind::Tpu => "tpu",
    }
}

pub fn matching_uniform<'a>(
    plan: &ExecutionPlan,
    runtimes: &'a [DiscoveredRuntime],
) -> Option<&'a DiscoveredRuntime> {
    plan.runtime_id.as_deref().and_then(|rid| {
        runtimes
            .iter()
            .find(|r| r.id == rid && r.protocol == RuntimeProtocol::UniformCli)
    })
}

/// Probe a portable UniformCli runtime using `--probe --accelerator <kind>`.
pub fn run_uniform_probe(
    runtime: &DiscoveredRuntime,
    accelerator: AcceleratorKind,
    job: &Arc<Job>,
) -> Result<Value, String> {
    local::safe_file(&runtime.executable)?;
    job.check()?;
    let accel_str = serde_json::to_value(accelerator)
        .ok()
        .and_then(|v| v.as_str().map(String::from))
        .unwrap_or_else(|| "cpu".into());
    let output = run_bounded_process(
        &runtime.executable,
        &["--probe", "--accelerator", &accel_str],
        Duration::from_secs(30),
        job,
    )?;
    if !output.success {
        return Err(format!(
            "Portable runtime '{}' probe failed: {}",
            runtime.id, output.stderr
        ));
    }
    let parsed: Value = serde_json::from_str(output.stdout.trim())
        .unwrap_or_else(|_| json!({"ok": true, "raw": output.stdout.trim()}));
    Ok(json!({
        "backend": runtime.id,
        "family": runtime.family,
        "accelerator": accelerator,
        "compatible": true,
        "inference_kind": "neural",
        "outpaint_available": false,
        "elapsed_ms": output.elapsed_ms,
        "details": parsed,
    }))
}

/// Run a portable UniformCli runtime for upscaling.
pub fn run_uniform_upscale(
    runtime: &DiscoveredRuntime,
    accelerator: AcceleratorKind,
    model: &str,
    device_id: Option<&str>,
    image: &DynamicImage,
    temp_root: &Path,
    job: &Arc<Job>,
) -> Result<DynamicImage, String> {
    local::safe_file(&runtime.executable)?;
    job.check()?;
    let work = tempfile::Builder::new()
        .prefix("still-rt-")
        .tempdir_in(temp_root)
        .map_err(|e| e.to_string())?;
    let input = work.path().join("input.png");
    let output = work.path().join("output.png");
    image
        .save_with_format(&input, image::ImageFormat::Png)
        .map_err(|e| e.to_string())?;
    let accel_str = match accelerator {
        AcceleratorKind::Gpu => "gpu",
        AcceleratorKind::Npu => "npu",
        AcceleratorKind::Tpu => "tpu",
        AcceleratorKind::Cpu => "cpu",
    };
    let in_s = input.to_string_lossy().into_owned();
    let out_s = output.to_string_lossy().into_owned();
    let mut args = vec![
        "--input",
        &in_s,
        "--output",
        &out_s,
        "--accelerator",
        accel_str,
        "--tile",
        "256",
    ];
    let effective_model = if model.trim().is_empty() {
        runtime
            .models
            .first()
            .map(String::as_str)
            .unwrap_or("default")
    } else {
        model.trim()
    };
    args.extend(["--model", effective_model]);
    if let Some(dev) = device_id.filter(|d| !d.trim().is_empty()) {
        args.extend(["--device", dev]);
    }
    let outcome = run_bounded_process(&runtime.executable, &args, Duration::from_secs(600), job)?;
    if !outcome.success {
        return Err(format!(
            "Portable runtime '{}' failed: {}",
            runtime.id, outcome.stderr
        ));
    }
    let result = read_image(&output)?;
    let (rw, rh) = result.dimensions();
    if rw == 0 || rh == 0 {
        return Err("Portable runtime produced empty output".into());
    }
    Ok(result)
}

struct ProcessOutcome {
    success: bool,
    stdout: String,
    stderr: String,
    elapsed_ms: u64,
}

fn run_bounded_process(
    executable: &Path,
    args: &[&str],
    timeout: Duration,
    job: &Arc<Job>,
) -> Result<ProcessOutcome, String> {
    let mut cmd = Command::new(executable);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000 | 0x0000_4000);
    }
    cmd.args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(parent) = executable.parent() {
        cmd.current_dir(parent);
    }
    let mut child = cmd
        .spawn()
        .map_err(|e| format!("Could not launch portable runtime: {e}"))?;
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let out_reader = std::thread::spawn(move || read_bounded(stdout, 16384));
    let err_reader = std::thread::spawn(move || read_bounded(stderr, 16384));

    let started = Instant::now();
    let success = loop {
        if job.check().is_err() {
            let _ = child.kill();
            let _ = child.wait();
            let _ = out_reader.join();
            let _ = err_reader.join();
            return Err("Image enhancement cancelled".into());
        }
        if started.elapsed() > timeout {
            let _ = child.kill();
            let _ = child.wait();
            let _ = out_reader.join();
            let _ = err_reader.join();
            return Err("Portable runtime timed out".into());
        }
        match child.try_wait() {
            Ok(Some(status)) => break status.success(),
            Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            Err(_) => break false,
        }
    };
    let _ = child.wait();
    Ok(ProcessOutcome {
        success,
        stdout: out_reader.join().unwrap_or_default(),
        stderr: err_reader.join().unwrap_or_default(),
        elapsed_ms: started.elapsed().as_millis() as u64,
    })
}

fn read_bounded(stream: Option<impl Read>, limit: usize) -> String {
    let Some(mut stream) = stream else {
        return String::new();
    };
    let mut buf = Vec::new();
    let mut chunk = [0u8; 4096];
    // Always drain to EOF so verbose child processes never receive SIGPIPE
    // while keeping captured diagnostics strictly bounded to `limit` bytes.
    loop {
        match stream.read(&mut chunk) {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                if buf.len() < limit {
                    let take = n.min(limit - buf.len());
                    buf.extend_from_slice(&chunk[..take]);
                }
            }
        }
    }
    String::from_utf8_lossy(&buf).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::enhancement::hardware::{AcceleratorDevice, CpuInfo};

    fn sample_hw(has_gpu: bool, has_npu: bool, has_tpu: bool) -> HardwareInventory {
        HardwareInventory {
            os: "linux".into(),
            arch: "aarch64".into(),
            cpu: CpuInfo {
                brand: "Test ARM64 CPU".into(),
                arch: "aarch64".into(),
                logical_cores: 8,
                simd: vec!["neon".into()],
            },
            gpus: if has_gpu {
                vec![AcceleratorDevice {
                    id: "gpu:0".into(),
                    kind: AcceleratorKind::Gpu,
                    name: "Discrete GPU".into(),
                    vendor: "AMD".into(),
                    driver_or_api: "vulkan".into(),
                    memory_bytes: Some(8 << 30),
                    discrete: true,
                    fingerprint: None,
                }]
            } else {
                vec![]
            },
            npus: if has_npu {
                vec![AcceleratorDevice {
                    id: "npu:0".into(),
                    kind: AcceleratorKind::Npu,
                    name: "Intel AI Boost NPU".into(),
                    vendor: "Intel".into(),
                    driver_or_api: "openvino_npu".into(),
                    memory_bytes: None,
                    discrete: false,
                    fingerprint: None,
                }]
            } else {
                vec![]
            },
            tpus: if has_tpu {
                vec![AcceleratorDevice {
                    id: "tpu:0".into(),
                    kind: AcceleratorKind::Tpu,
                    name: "Google Coral USB Accelerator".into(),
                    vendor: "Google".into(),
                    driver_or_api: "edgetpu".into(),
                    memory_bytes: None,
                    discrete: true,
                    fingerprint: None,
                }]
            } else {
                vec![]
            },
            has_cuda: false,
            has_vulkan: has_gpu,
            has_metal: false,
            has_directml: false,
        }
    }

    #[test]
    fn auto_falls_back_cleanly_to_builtin_cpu_when_no_runtimes_installed() {
        let hw = sample_hw(true, true, true);
        let plan = select_execution_plan(AcceleratorPreference::Auto, "", &hw, &[]);
        assert_eq!(plan.backend, "cpu_spatial");
        assert_eq!(plan.accelerator, AcceleratorKind::Cpu);
        assert!(plan.fallback_reason.is_some());
    }

    #[test]
    fn auto_prefers_gpu_then_npu_then_tpu_when_runtimes_available() {
        let hw = sample_hw(true, true, true);
        let ort_npu = DiscoveredRuntime {
            id: "openvino".into(),
            family: "openvino".into(),
            name: "OpenVINO".into(),
            executable: PathBuf::from("/tmp/still-sr-openvino"),
            accelerators: vec![AcceleratorKind::Npu, AcceleratorKind::Cpu],
            protocol: RuntimeProtocol::UniformCli,
            models: vec!["esrgan".into()],
            verified: true,
        };
        let tpu_rt = DiscoveredRuntime {
            id: "edgetpu".into(),
            family: "edgetpu".into(),
            name: "EdgeTPU".into(),
            executable: PathBuf::from("/tmp/still-sr-edgetpu"),
            accelerators: vec![AcceleratorKind::Tpu],
            protocol: RuntimeProtocol::UniformCli,
            models: vec!["esrgan".into()],
            verified: true,
        };
        let plan = select_execution_plan(
            AcceleratorPreference::Auto,
            "",
            &hw,
            &[tpu_rt.clone(), ort_npu.clone()],
        );
        assert_eq!(plan.backend, "openvino");
        assert_eq!(plan.accelerator, AcceleratorKind::Npu);

        let tpu_plan =
            select_execution_plan(AcceleratorPreference::Tpu, "", &hw, &[tpu_rt, ort_npu]);
        assert_eq!(tpu_plan.backend, "edgetpu");
        assert_eq!(tpu_plan.accelerator, AcceleratorKind::Tpu);
    }

    #[test]
    fn discovers_portable_runtime_in_stilldata_runtimes_directory() {
        let tmp = tempfile::tempdir().unwrap();
        let ort_dir = tmp.path().join("runtimes/onnxruntime");
        fs::create_dir_all(ort_dir.join("models")).unwrap();
        let exe_name = if cfg!(windows) {
            "still-sr-ort.exe"
        } else {
            "still-sr-ort"
        };
        let exe_path = ort_dir.join(exe_name);
        fs::write(&exe_path, b"stub").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&exe_path, fs::Permissions::from_mode(0o755)).unwrap();
        }
        fs::write(ort_dir.join("models/realesrgan.onnx"), b"stub").unwrap();
        let desc = ImageEnhancementDescription {
            modes: Default::default(),
            resources: vec![],
            models: vec![],
        };
        let runtimes = discover(
            tmp.path(),
            "org.wallpaper.processor.super-resolution",
            &desc,
        );
        assert_eq!(runtimes.len(), 1);
        assert_eq!(runtimes[0].id, "onnxruntime");
        assert_eq!(runtimes[0].models, vec!["realesrgan"]);
        assert_eq!(runtimes[0].protocol, RuntimeProtocol::UniformCli);
    }
}
