//! Managed local offline story translation runtime discovery & ephemeral lifecycle.
//!
//! Discovers an optional portable OpenAI-compatible local server (`llama-server`
//! or `still-translate-server`) under `<data_dir>/runtimes/story-translation/`
//! and quantized `.gguf` models under `<data_dir>/models/story-translation/`.
//!
//! When invoked for translation, the worker binds strictly to `127.0.0.1:<ephemeral>`,
//! serves the single offline request, and is terminated and reaped on drop so zero
//! RAM/VRAM remains pinned when idle or disabled.

use super::{Configuration, Execution, api};
use serde_json::{Value, json};
use std::{
    fs,
    net::TcpListener,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{Arc, atomic::AtomicBool},
    time::{Duration, Instant},
};
use wallpaper_core::PortablePaths;

#[cfg(windows)]
const SERVER_BINARIES: &[&str] = &["still-translate-server.exe", "llama-server.exe"];
#[cfg(not(windows))]
const SERVER_BINARIES: &[&str] = &["still-translate-server", "llama-server"];

pub(super) struct ManagedServer {
    child: Child,
    pub endpoint: String,
    pub model: String,
}

impl Drop for ManagedServer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn data_root(root: &Path) -> Result<PathBuf, String> {
    Ok(PortablePaths::open_root(root)
        .map_err(|e| e.to_string())?
        .layout
        .data)
}

fn runtime_dir(data: &Path) -> PathBuf {
    data.join("runtimes").join("story-translation")
}

fn models_dir(data: &Path) -> PathBuf {
    data.join("models").join("story-translation")
}

fn find_server_binary(data: &Path) -> Option<PathBuf> {
    let dir = runtime_dir(data);
    for name in SERVER_BINARIES {
        let path = dir.join(name);
        if fs::symlink_metadata(&path).is_ok_and(|meta| meta.is_file()) {
            return Some(path);
        }
    }
    None
}

fn list_gguf_models(data: &Path) -> Vec<(String, PathBuf, u64)> {
    let dir = models_dir(data);
    let Ok(entries) = fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut found = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if let Ok(meta) = fs::symlink_metadata(&path)
            && meta.is_file()
            && path
                .extension()
                .and_then(|e| e.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("gguf"))
            && let Some(stem) = path.file_stem().and_then(|s| s.to_str())
        {
            found.push((stem.to_owned(), path, meta.len()));
        }
    }
    found.sort_by(|a, b| a.0.cmp(&b.0));
    found
}

fn directory_bytes(dir: &Path) -> u64 {
    fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| fs::symlink_metadata(e.path()).ok())
        .filter(|m| m.is_file())
        .map(|m| m.len())
        .sum()
}

/// Reports hardware recommendation, discovered local runtime & models, and disk usage.
pub(super) fn status(root: &Path) -> Result<Value, String> {
    let data = data_root(root)?;
    let hw = wallpaper_imaging::enhancement::hardware::detect();
    let binary = find_server_binary(&data);
    let models = list_gguf_models(&data);
    let recommended_threads = hw.cpu.logical_cores.clamp(2, 8);
    let recommended_gpu_layers = if hw.gpus.is_empty() { 0 } else { 99 };
    let runtime_bytes = directory_bytes(&runtime_dir(&data));
    let model_bytes: u64 = models.iter().map(|(_, _, sz)| *sz).sum();
    Ok(json!({
        "ready": binary.is_some() && !models.is_empty(),
        "runtime_installed": binary.is_some(),
        "runtime_path": binary.as_ref().and_then(|p| p.file_name()).and_then(|n| n.to_str()),
        "models": models.iter().map(|(id, _, sz)| json!({"id": id, "bytes": sz})).collect::<Vec<_>>(),
        "disk_bytes": runtime_bytes.saturating_add(model_bytes),
        "recommended_threads": recommended_threads,
        "recommended_gpu_layers": recommended_gpu_layers,
        "has_gpu": !hw.gpus.is_empty(),
        "runtime_dir": runtime_dir(&data).to_string_lossy(),
        "models_dir": models_dir(&data).to_string_lossy(),
    }))
}

pub(super) fn remove_runtime(root: &Path) -> Result<Value, String> {
    let data = data_root(root)?;
    let mut removed_bytes = 0u64;
    for dir in [runtime_dir(&data), models_dir(&data)] {
        if dir.is_dir() {
            removed_bytes = removed_bytes.saturating_add(directory_bytes(&dir));
            fs::remove_dir_all(&dir).map_err(|e| e.to_string())?;
        }
    }
    Ok(json!({"removed": true, "freed_bytes": removed_bytes}))
}

fn reserve_loopback_port() -> Result<u16, String> {
    let listener = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
    Ok(listener.local_addr().map_err(|e| e.to_string())?.port())
}

/// Spawns the managed local translation runtime on an ephemeral loopback port,
/// waits for `/v1/models` readiness (honoring cancellation), and returns a RAII guard
/// that terminates and reaps the child process on drop.
pub(super) fn start_ephemeral(
    root: &Path,
    preferred_model: &str,
    cancel: &Arc<AtomicBool>,
) -> Result<ManagedServer, String> {
    let data = data_root(root)?;
    let binary = find_server_binary(&data).ok_or(
        "Managed offline translation runtime is not installed in StillData/runtimes/story-translation/",
    )?;
    let models = list_gguf_models(&data);
    let (model_id, model_path, _) = models
        .iter()
        .find(|(id, _, _)| !preferred_model.is_empty() && id == preferred_model)
        .or_else(|| models.first())
        .ok_or(
            "No offline GGUF translation model is installed in StillData/models/story-translation/",
        )?;

    let hw = wallpaper_imaging::enhancement::hardware::detect();
    let threads = hw.cpu.logical_cores.clamp(2, 8).to_string();
    let gpu_layers = if hw.gpus.is_empty() { "0" } else { "99" };
    let port = reserve_loopback_port()?;
    let endpoint = format!("http://127.0.0.1:{port}/v1");

    let mut cmd = Command::new(&binary);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000 | 0x00004000);
    }
    let child = cmd
        .args([
            "--host",
            "127.0.0.1",
            "--port",
            &port.to_string(),
            "--model",
        ])
        .arg(model_path)
        .args(["--threads", &threads, "--n-gpu-layers", gpu_layers])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "Could not start managed offline translation runtime".to_owned())?;

    let mut server = ManagedServer {
        child,
        endpoint: endpoint.clone(),
        model: model_id.clone(),
    };
    let probe_config = Configuration {
        execution: Execution::LocalService,
        endpoint,
        model: model_id.clone(),
    };
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        api::check(cancel)?;
        if let Ok(Some(_)) = server.child.try_wait() {
            return Err("Managed offline translation runtime exited before becoming ready".into());
        }
        if api::probe(&probe_config, None, cancel).is_ok() {
            return Ok(server);
        }
        if Instant::now() > deadline {
            return Err("Timed out waiting for managed offline translation runtime".into());
        }
        std::thread::sleep(Duration::from_millis(120));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn status_reports_not_ready_when_runtime_and_models_are_absent_and_cleans_up() {
        let root = tempfile::tempdir().unwrap();
        let st = status(root.path()).unwrap();
        assert_eq!(st["ready"], false);
        assert_eq!(st["runtime_installed"], false);
        assert_eq!(st["models"].as_array().unwrap().len(), 0);
        assert!(st["recommended_threads"].as_u64().unwrap() >= 2);
        let cancel = Arc::new(AtomicBool::new(false));
        assert!(start_ephemeral(root.path(), "", &cancel).is_err());

        // Seed a dummy model & confirm status + remove_runtime frees it cleanly.
        let data = data_root(root.path()).unwrap();
        fs::create_dir_all(models_dir(&data)).unwrap();
        fs::write(models_dir(&data).join("qwen2.5-3b-q4.gguf"), vec![7u8; 64]).unwrap();
        let st2 = status(root.path()).unwrap();
        assert_eq!(st2["ready"], false); // binary still missing
        assert_eq!(st2["models"][0]["id"], "qwen2.5-3b-q4");
        assert_eq!(st2["disk_bytes"], 64);

        let removed = remove_runtime(root.path()).unwrap();
        assert_eq!(removed["removed"], true);
        assert_eq!(removed["freed_bytes"], 64);
        assert_eq!(status(root.path()).unwrap()["disk_bytes"], 0);
    }
}
