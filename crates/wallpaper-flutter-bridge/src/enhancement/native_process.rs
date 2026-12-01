use super::Job;
use std::{
    fs,
    io::Read,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::Arc,
    time::{Duration, Instant},
};

pub struct Request<'a> {
    pub executable: &'a Path,
    pub models: &'a Path,
    pub model: &'a str,
    pub scale: u8,
    pub input: &'a Path,
    pub output: &'a Path,
    pub device: Option<u32>,
    pub timeout: Duration,
}
pub struct Outcome {
    pub success: bool,
    pub diagnostics: String,
    pub elapsed_ms: u64,
    pub observed_peak_process_memory_bytes: Option<u64>,
}
pub fn require_inventory_protocol(runtime_sha256: &str) -> Result<(), String> {
    // Verified legacy 20220424 Windows/Linux/macOS archives. A changed runtime
    // must explicitly validate this adapter before inventory output is trusted.
    if matches!(
        runtime_sha256,
        "abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d"
            | "e5aa6eb131234b87c0c51f82b89390f5e3e642b7b70f2b9bbe95b6a285a40c96"
            | "e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a"
    ) {
        Ok(())
    } else {
        Err("This NCNN runtime has no verified device-inventory adapter".into())
    }
}
impl Outcome {
    pub fn require_success(&self) -> Result<(), String> {
        if self.success {
            Ok(())
        } else {
            Err(format!(
                "NCNN inference failed: {}",
                self.diagnostics.chars().take(1200).collect::<String>()
            ))
        }
    }
}

fn command(path: &Path) -> Command {
    let mut command = Command::new(path);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x08000000 | 0x00004000);
    }
    command.env("OMP_NUM_THREADS", "2");
    command
}
#[cfg(windows)]
fn strip_verbatim(path: &Path) -> PathBuf {
    if let Some(raw) = path.to_str() {
        if let Some(unc) = raw.strip_prefix(r"\\?\UNC\") {
            return PathBuf::from(format!(r"\\{unc}"));
        }
        if let Some(stripped) = raw.strip_prefix(r"\\?\") {
            return PathBuf::from(stripped);
        }
    }
    path.to_path_buf()
}

#[cfg(windows)]
fn short_path_if_long(path: &Path) -> PathBuf {
    use std::ffi::OsString;
    use std::os::windows::ffi::{OsStrExt, OsStringExt};

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetShortPathNameW(
            lpsz_short_path: *const u16,
            lpsz_long_path: *mut u16,
            cch_buffer: u32,
        ) -> u32;
    }

    let cleaned = strip_verbatim(path);
    if cleaned.as_os_str().len() <= 200 {
        return cleaned;
    }
    let raw = cleaned.as_os_str();
    let mut wide: Vec<u16> = if cleaned.is_absolute() {
        let mut extended = OsString::from(r"\\?\");
        extended.push(raw);
        extended.encode_wide().collect()
    } else {
        raw.encode_wide().collect()
    };
    wide.push(0);
    let required = unsafe { GetShortPathNameW(wide.as_ptr(), std::ptr::null_mut(), 0) };
    if required == 0 {
        return cleaned;
    }
    let mut buf = vec![0u16; required as usize];
    let written = unsafe { GetShortPathNameW(wide.as_ptr(), buf.as_mut_ptr(), required) };
    if written == 0 || written >= required {
        return cleaned;
    }
    let resolved = OsString::from_wide(&buf[..written as usize]);
    strip_verbatim(Path::new(&resolved))
}

#[cfg(not(windows))]
fn short_path_if_long(path: &Path) -> PathBuf {
    path.to_path_buf()
}

// Legacy NCNN Windows binaries concatenate `<models>/<model>.param` into a
// Win32 MAX_PATH (260) buffer without longPathAware. Keep all paths passed to
// the binary safely under 260 characters by automatically staging into a short
// system temp directory whenever any argument exceeds the safe threshold.
const NCNN_SAFE_MODEL_DIR_MAX: usize = 215;

struct ResolvedArgs {
    executable: PathBuf,
    working_dir: PathBuf,
    models: PathBuf,
    input: PathBuf,
    output: PathBuf,
    staged_output_target: Option<PathBuf>,
    _staged_work: Option<tempfile::TempDir>,
}

fn ensure_staged_dir(slot: &mut Option<tempfile::TempDir>) -> Result<PathBuf, String> {
    if slot.is_none() {
        *slot = Some(
            tempfile::Builder::new()
                .prefix("st-m-")
                .tempdir()
                .map_err(|e| e.to_string())?,
        );
    }
    Ok(short_path_if_long(slot.as_ref().unwrap().path()))
}

fn resolve_process_args(
    executable: &Path,
    models: &Path,
    model: &str,
    input: &Path,
    output: &Path,
) -> Result<ResolvedArgs, String> {
    let exec_dir = executable.parent().ok_or("Invalid executable path")?;
    let short_exec_dir = short_path_if_long(exec_dir);
    let executable_arg = short_path_if_long(executable);
    let mut staged_work: Option<tempfile::TempDir> = None;

    let mut input_arg = short_path_if_long(input);
    if input_arg.as_os_str().len() > NCNN_SAFE_MODEL_DIR_MAX {
        let dir = ensure_staged_dir(&mut staged_work)?;
        let ext = input.extension().and_then(|e| e.to_str()).unwrap_or("png");
        let staged_in = dir.join(format!("in.{ext}"));
        fs::copy(input, &staged_in).map_err(|e| e.to_string())?;
        input_arg = staged_in;
    }

    // `output` does not exist yet on Windows so GetShortPathNameW(output) fails;
    // shorten its existing parent directory and re-append the file name instead.
    let mut output_arg = match (output.parent(), output.file_name()) {
        (Some(parent), Some(name)) => short_path_if_long(parent).join(name),
        _ => short_path_if_long(output),
    };
    let mut staged_output_target = None;
    if output_arg.as_os_str().len() > NCNN_SAFE_MODEL_DIR_MAX {
        let dir = ensure_staged_dir(&mut staged_work)?;
        output_arg = dir.join("out.png");
        staged_output_target = Some(output.to_path_buf());
    }

    let short_models = short_path_if_long(models);
    let max_model_file_len = model.len() + ".param".len() + 2;
    let working_dir = if short_exec_dir.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX {
        short_exec_dir.clone()
    } else {
        ensure_staged_dir(&mut staged_work)?
    };

    // Prefer a direct child path (e.g. `models`) ONLY when the combined
    // working_dir + child + model filename stays safely below Windows MAX_PATH.
    if staged_work.is_none()
        && let Ok(rel) = models.strip_prefix(exec_dir)
        && !rel.as_os_str().is_empty()
        && working_dir.as_os_str().len() + 1 + rel.as_os_str().len() + max_model_file_len < 256
    {
        return Ok(ResolvedArgs {
            executable: executable_arg,
            working_dir,
            models: rel.to_path_buf(),
            input: input_arg,
            output: output_arg,
            staged_output_target,
            _staged_work: staged_work,
        });
    }

    if short_models.as_os_str().len() + max_model_file_len < 256
        && short_models.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX
    {
        return Ok(ResolvedArgs {
            executable: executable_arg,
            working_dir,
            models: short_models,
            input: input_arg,
            output: output_arg,
            staged_output_target,
            _staged_work: staged_work,
        });
    }

    // Deep portable root fallback: stage the verified selected model pair into
    // a short system temp directory so NCNN opens `<temp>/<model>.param` well
    // below MAX_PATH regardless of how deeply StillData is nested.
    let dir = ensure_staged_dir(&mut staged_work)?;
    let param_src = models.join(format!("{model}.param"));
    let bin_src = models.join(format!("{model}.bin"));
    fs::copy(&param_src, dir.join(format!("{model}.param"))).map_err(|e| e.to_string())?;
    fs::copy(&bin_src, dir.join(format!("{model}.bin"))).map_err(|e| e.to_string())?;
    Ok(ResolvedArgs {
        executable: executable_arg,
        working_dir,
        models: dir,
        input: input_arg,
        output: output_arg,
        staged_output_target,
        _staged_work: staged_work,
    })
}

// The executable is short lived. Every completion, error and cancellation waits
// for process exit; no model worker or GPU allocation survives the task.
pub fn run(request: Request<'_>, job: &Arc<Job>) -> Result<Outcome, String> {
    job.check()?;
    let Request {
        executable,
        models,
        model,
        scale,
        input,
        output,
        device,
        timeout,
    } = request;
    let scale_arg = scale.to_string();
    let resolved = resolve_process_args(executable, models, model, input, output)?;
    let mut child = command(&resolved.executable)
        .args(["-i"])
        .arg(&resolved.input)
        .arg("-o")
        .arg(&resolved.output)
        .arg("-m")
        .arg(&resolved.models)
        .args([
            "-n", model, "-s", &scale_arg, "-t", "128", "-j", "1:1:1", "-f", "png",
        ])
        .arg("-g")
        .arg(
            device
                .map(|id| id.to_string())
                .unwrap_or_else(|| "-1".into()),
        )
        .current_dir(&resolved.working_dir)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(
            |_| "Could not start NCNN runtime; check system compatibility and Vulkan drivers",
        )?;
    let stderr = child.stderr.take().ok_or("Missing runtime diagnostics")?;
    let job_copy = job.clone();
    let reader = std::thread::spawn(move || {
        let mut diagnostic = String::new();
        // Native diagnostics are untrusted bytes; lines() could allocate an
        // unbounded string before our display truncation. Keep one bounded line.
        let mut stderr = stderr;
        let mut line = Vec::new();
        let mut buffer = [0u8; 1024];
        loop {
            let n = match stderr.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(n) => n,
            };
            for byte in &buffer[..n] {
                if *byte == b'\n' || *byte == b'\r' {
                    let value = String::from_utf8_lossy(&line);
                    if let Some(percent) = value
                        .trim()
                        .strip_suffix('%')
                        .and_then(|v| v.parse::<f64>().ok())
                        .filter(|v| v.is_finite())
                    {
                        job_copy.progress("inference", Some((percent / 100.0).clamp(0.0, 1.0)));
                    }
                    if diagnostic.len() + value.len() < 16384 {
                        diagnostic.push_str(&value);
                        diagnostic.push('\n');
                    }
                    line.clear();
                } else if line.len() < 1024 {
                    line.push(*byte);
                }
            }
        }
        diagnostic
    });
    let start = Instant::now();
    let mut observed_peak_process_memory_bytes = None;
    let success = loop {
        if let Some(bytes) = process_memory(&child) {
            observed_peak_process_memory_bytes =
                Some(observed_peak_process_memory_bytes.unwrap_or(0).max(bytes));
        }
        if job.check().is_err() {
            let _ = child.kill();
            let _ = child.wait();
            let _ = reader.join();
            return Err("Image enhancement cancelled".into());
        }
        if start.elapsed() > timeout {
            let _ = child.kill();
            let _ = child.wait();
            let _ = reader.join();
            return Err("Local inference timed out".into());
        }
        match child.try_wait() {
            Ok(Some(status)) => {
                break status.success();
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(100)),
            Err(_) => break false,
        }
    };
    let _ = child.kill();
    let _ = child.wait();
    let diagnostic = reader.join().unwrap_or_default();
    job.check()?;
    if success && let Some(target) = &resolved.staged_output_target {
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        fs::copy(&resolved.output, target).map_err(|e| e.to_string())?;
    }
    Ok(Outcome {
        success,
        diagnostics: diagnostic,
        elapsed_ms: start.elapsed().as_millis() as u64,
        observed_peak_process_memory_bytes,
    })
}

#[cfg(windows)]
fn process_memory(child: &std::process::Child) -> Option<u64> {
    use std::os::windows::io::AsRawHandle;
    #[repr(C)]
    struct Counters {
        size: u32,
        faults: u32,
        peak: usize,
        current: usize,
        peak_paged: usize,
        paged: usize,
        peak_nonpaged: usize,
        nonpaged: usize,
        pagefile: usize,
        peak_pagefile: usize,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn K32GetProcessMemoryInfo(
            process: *mut std::ffi::c_void,
            counters: *mut Counters,
            size: u32,
        ) -> i32;
    }
    let mut counters = Counters {
        size: std::mem::size_of::<Counters>() as u32,
        faults: 0,
        peak: 0,
        current: 0,
        peak_paged: 0,
        paged: 0,
        peak_nonpaged: 0,
        nonpaged: 0,
        pagefile: 0,
        peak_pagefile: 0,
    };
    (unsafe { K32GetProcessMemoryInfo(child.as_raw_handle(), &mut counters, counters.size) } != 0)
        .then_some(counters.peak as u64)
}
#[cfg(target_os = "linux")]
fn process_memory(child: &std::process::Child) -> Option<u64> {
    std::fs::read_to_string(format!("/proc/{}/status", child.id()))
        .ok()?
        .lines()
        .find_map(|line| {
            line.strip_prefix("VmHWM:")
                .and_then(|v| v.split_whitespace().next())?
                .parse::<u64>()
                .ok()
        })
        .map(|kb| kb * 1024)
}
#[cfg(not(any(windows, target_os = "linux")))]
fn process_memory(_: &std::process::Child) -> Option<u64> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn moderate_runtime_models_use_child_path_without_dotdot_io_expansion() {
        let root = PathBuf::from(if cfg!(windows) {
            r"C:\Still\StillData"
        } else {
            "/opt/still/StillData"
        });
        let exec_dir = root
            .join("runtimes")
            .join("org.wallpaper.processor.super-resolution")
            .join("abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d");
        let executable = exec_dir.join("realesrgan-ncnn-vulkan.exe");
        let models = exec_dir.join("models");
        let input = root.join("temp").join("ncnn-123456").join("input.png");
        let output = root.join("temp").join("ncnn-123456").join("output.png");

        let resolved =
            resolve_process_args(&executable, &models, "realesrgan-x4plus", &input, &output)
                .unwrap();
        assert_eq!(resolved.working_dir, exec_dir);
        assert_eq!(resolved.models, PathBuf::from("models"));
        assert_eq!(resolved.input, input);
        assert_eq!(resolved.output, output);
        assert!(resolved._staged_work.is_none());
    }

    #[test]
    fn deeply_nested_models_stage_into_short_temp_dir_under_max_path() {
        let base = tempfile::tempdir().unwrap();
        let pad = "a".repeat(120);
        let exec_dir = base
            .path()
            .join(&pad)
            .join("StillData")
            .join("runtimes")
            .join("org.wallpaper.processor.super-resolution")
            .join("abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d");
        let models = exec_dir.join("models");
        #[cfg(windows)]
        let creation_dir = PathBuf::from(format!(r"\\?\{}", models.display()));
        #[cfg(not(windows))]
        let creation_dir = models.clone();
        fs::create_dir_all(&creation_dir).unwrap();
        fs::write(creation_dir.join("realesrgan-x4plus.param"), b"7767517\n").unwrap();
        fs::write(creation_dir.join("realesrgan-x4plus.bin"), b"1234").unwrap();
        let deep_input = creation_dir.join("input.png");
        fs::write(&deep_input, b"png").unwrap();
        let deep_output = creation_dir.join("output.png");

        let executable = exec_dir.join("realesrgan-ncnn-vulkan.exe");

        let resolved = resolve_process_args(
            &executable,
            &creation_dir,
            "realesrgan-x4plus",
            &deep_input,
            &deep_output,
        )
        .unwrap();
        assert!(resolved.working_dir.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX);
        assert!(resolved.models.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX);
        assert!(resolved.input.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX);
        assert!(resolved.output.as_os_str().len() <= NCNN_SAFE_MODEL_DIR_MAX);
        assert!(!resolved.input.to_string_lossy().starts_with(r"\\?\"));
        assert!(!resolved.output.to_string_lossy().starts_with(r"\\?\"));
        assert!(resolved.models.join("realesrgan-x4plus.param").is_file());
        assert!(resolved.models.join("realesrgan-x4plus.bin").is_file());
        assert!(resolved.input.is_file());
    }
}
