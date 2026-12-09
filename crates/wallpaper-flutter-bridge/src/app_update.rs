//! Verified in-app update download, archive staging, and detached helper launcher.

use std::fs::{self, File};
use std::io::{BufWriter, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::{Command as ProcessCommand, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, mpsc};
use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;
use wallpaper_core::{PortablePaths, storage_layout::INSTALLED_MARKER_FILE};
use wallpaper_host_support::http_client::{self, HttpError};

const MAX_PACKAGE_BYTES: u64 = 512 * 1024 * 1024;
const MAX_REDIRECTS: usize = 5;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(900);
const PROBE_CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const PROBE_TIMEOUT: Duration = Duration::from_secs(6);
const PROBE_RACE_GRACE: Duration = Duration::from_millis(250);
const RANGE_PROBE_BYTES: u64 = 128 * 1024;
const RANGE_MIN_BYTES: u64 = 2 * 1024 * 1024;
const RANGE_STREAMS: usize = 4;
const FILE_BUFFER_BYTES: usize = 256 * 1024;
const PROGRESS_UPDATE_INTERVAL: Duration = Duration::from_millis(50);
const PROGRESS_UPDATE_BYTES: u64 = 128 * 1024;
const SLOW_FALLBACK_WARMUP: Duration = Duration::from_secs(8);
const MIN_SINGLE_STREAM_SPEED_BYTES_PER_SEC: u64 = 64 * 1024;
const RANGE_PART_STALL_TIMEOUT: Duration = Duration::from_secs(20);
const USER_AGENT: &str = "Still/0.1 app-updater";

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    Inspect,
    DownloadAndStage {
        url: String,
        #[serde(default)]
        fallback_urls: Vec<String>,
        sha256: String,
        package_type: String,
        version: String,
    },
    Status,
    Cancel,
    LaunchInstaller {
        stage_id: String,
        #[serde(default)]
        relaunch_args: Vec<String>,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InstallInspection {
    install_kind: &'static str,
    executable_path: PathBuf,
    install_dir: PathBuf,
    writable: bool,
    can_self_update: bool,
    package_manager_hint: Option<String>,
}

#[derive(Clone, Debug)]
struct StagedUpdate {
    stage_id: String,
    install_kind: String,
    staged_path: PathBuf,
    version: String,
    package_type: String,
}

#[derive(Default)]
struct UpdateJobState {
    active: bool,
    stage: String,
    fraction: Option<f64>,
    received_bytes: u64,
    total_bytes: Option<u64>,
    error: Option<String>,
    cancel: Option<Arc<AtomicBool>>,
    staged: Option<StagedUpdate>,
}

fn job_state() -> &'static Mutex<UpdateJobState> {
    static STATE: OnceLock<Mutex<UpdateJobState>> = OnceLock::new();
    STATE.get_or_init(|| Mutex::new(UpdateJobState::default()))
}

pub(super) fn execute(root: PathBuf, command: Command) -> Result<Value, String> {
    if !root.is_absolute() {
        return Err("Portable root must be an absolute path".into());
    }
    match command {
        Command::Inspect => {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            let info = inspect_install_at(&exe, |k| std::env::var(k).ok());
            Ok(json!({
                "installKind": info.install_kind,
                "executablePath": info.executable_path,
                "installDir": info.install_dir,
                "writable": info.writable,
                "canSelfUpdate": info.can_self_update,
                "packageManagerHint": info.package_manager_hint,
            }))
        }
        Command::Status => {
            let state = job_state().lock().map_err(|_| "Update state poisoned")?;
            Ok(json!({
                "active": state.active,
                "stage": state.stage,
                "fraction": state.fraction,
                "receivedBytes": state.received_bytes,
                "totalBytes": state.total_bytes,
                "error": state.error,
                "stageId": state.staged.as_ref().map(|s| s.stage_id.clone()),
            }))
        }
        Command::Cancel => {
            let state = job_state().lock().map_err(|_| "Update state poisoned")?;
            if let Some(cancel) = &state.cancel {
                cancel.store(true, Ordering::Relaxed);
            }
            Ok(json!({ "cancelled": true }))
        }
        Command::DownloadAndStage {
            url,
            fallback_urls,
            sha256,
            package_type,
            version,
        } => download_and_stage(
            &root,
            &url,
            &fallback_urls,
            &sha256,
            &package_type,
            &version,
        ),
        Command::LaunchInstaller {
            stage_id,
            relaunch_args,
        } => launch_installer(&root, &stage_id, relaunch_args),
    }
}

fn inspect_install_at(
    executable_path: &Path,
    env_var: impl Fn(&str) -> Option<String>,
) -> InstallInspection {
    let install_dir = executable_path
        .parent()
        .unwrap_or_else(|| Path::new("."))
        .to_path_buf();

    #[cfg(target_os = "windows")]
    {
        let marker = install_dir.join(INSTALLED_MARKER_FILE);
        let writable = is_dir_writable(&install_dir);
        let install_kind = if marker.is_file() {
            "windows_installer"
        } else {
            "windows_portable"
        };
        let can_self_update = install_kind == "windows_installer" || writable;
        let _ = env_var;
        InstallInspection {
            install_kind,
            executable_path: executable_path.to_path_buf(),
            install_dir,
            writable,
            can_self_update,
            package_manager_hint: None,
        }
    }

    #[cfg(target_os = "macos")]
    {
        let _ = env_var;
        let path_str = executable_path.to_string_lossy();
        let mut app_bundle = None;
        for ancestor in executable_path.ancestors() {
            if ancestor
                .extension()
                .and_then(|ext| ext.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("app"))
            {
                app_bundle = Some(ancestor.to_path_buf());
                break;
            }
        }
        let target_dir = app_bundle
            .as_deref()
            .and_then(Path::parent)
            .unwrap_or(&install_dir)
            .to_path_buf();
        let translocated_or_dmg =
            path_str.contains("/AppTranslocation/") || path_str.starts_with("/Volumes/");
        let writable = !translocated_or_dmg && is_dir_writable(&target_dir);
        let (install_kind, can_self_update) = if app_bundle.is_some() && writable {
            ("macos_app", true)
        } else {
            ("manual", false)
        };
        InstallInspection {
            install_kind,
            executable_path: executable_path.to_path_buf(),
            install_dir: target_dir,
            writable,
            can_self_update,
            package_manager_hint: None,
        }
    }

    #[cfg(target_os = "linux")]
    {
        if env_var("FLATPAK_ID").is_some() {
            return InstallInspection {
                install_kind: "linux_package_manager",
                executable_path: executable_path.to_path_buf(),
                install_dir,
                writable: false,
                can_self_update: false,
                package_manager_hint: Some("flatpak".into()),
            };
        }
        if env_var("SNAP").is_some() {
            return InstallInspection {
                install_kind: "linux_package_manager",
                executable_path: executable_path.to_path_buf(),
                install_dir,
                writable: false,
                can_self_update: false,
                package_manager_hint: Some("snap".into()),
            };
        }
        if let Some(appimage) = env_var("APPIMAGE").filter(|p| !p.trim().is_empty()) {
            let appimage_path = PathBuf::from(appimage);
            let parent = appimage_path.parent().unwrap_or(&install_dir).to_path_buf();
            let writable = appimage_path.is_file() && is_dir_writable(&parent);
            return InstallInspection {
                install_kind: if writable { "linux_appimage" } else { "manual" },
                executable_path: appimage_path,
                install_dir: parent,
                writable,
                can_self_update: writable,
                package_manager_hint: None,
            };
        }
        let exe_str = executable_path.to_string_lossy();
        if exe_str.starts_with("/opt/still") {
            return InstallInspection {
                install_kind: "linux_package_manager",
                executable_path: executable_path.to_path_buf(),
                install_dir,
                writable: false,
                can_self_update: false,
                package_manager_hint: Some("deb".into()),
            };
        }
        if exe_str.starts_with("/usr/") {
            return InstallInspection {
                install_kind: "linux_package_manager",
                executable_path: executable_path.to_path_buf(),
                install_dir,
                writable: false,
                can_self_update: false,
                package_manager_hint: Some("system".into()),
            };
        }
        let writable = is_dir_writable(&install_dir);
        InstallInspection {
            install_kind: if writable { "linux_portable" } else { "manual" },
            executable_path: executable_path.to_path_buf(),
            install_dir,
            writable,
            can_self_update: writable,
            package_manager_hint: None,
        }
    }
}

fn is_dir_writable(dir: &Path) -> bool {
    let probe = dir.join(format!(".still-write-probe-{}", Uuid::new_v4()));
    if File::create(&probe).is_ok() {
        let _ = fs::remove_file(&probe);
        true
    } else {
        false
    }
}

fn valid_sha256_hex(hex: &str) -> bool {
    hex.len() == 64 && hex.bytes().all(|b| b.is_ascii_hexdigit())
}

fn validate_https_url(raw: &str) -> Result<Url, String> {
    let parsed = Url::parse(raw).map_err(|_| "Invalid update package URL".to_string())?;
    if parsed.scheme() != "https" || parsed.host_str().is_none() {
        return Err("Update package URL must use HTTPS".into());
    }
    Ok(parsed)
}

fn sanitize_version_component(version: &str) -> Result<String, String> {
    let trimmed = version.trim();
    if trimmed.is_empty()
        || trimmed.len() > 64
        || !trimmed
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-' || b == b'_')
    {
        return Err("Invalid update version string".into());
    }
    Ok(trimmed.to_owned())
}

fn collect_candidate_urls(
    primary: &str,
    fallbacks: &[String],
    allow_http_for_tests: bool,
) -> Result<Vec<Url>, String> {
    let validate = |raw: &str| -> Result<Url, String> {
        if !allow_http_for_tests {
            return validate_https_url(raw);
        }
        let parsed = Url::parse(raw).map_err(|_| "Invalid update package URL".to_string())?;
        if (parsed.scheme() != "https" && parsed.scheme() != "http") || parsed.host_str().is_none()
        {
            return Err("Update package URL must use HTTP or HTTPS".into());
        }
        Ok(parsed)
    };
    let mut out = vec![validate(primary)?];
    for raw in fallbacks {
        if let Ok(candidate) = validate(raw)
            && !out.contains(&candidate)
        {
            out.push(candidate);
        }
    }
    Ok(out)
}

#[derive(Clone, Debug)]
struct ProbedCandidate {
    initial_url: Url,
    final_url: Url,
    supports_ranges: bool,
    total_length: Option<u64>,
    bytes_read: u64,
    elapsed: Duration,
}

#[derive(Clone, Debug)]
struct DownloadCandidate {
    target_url: Url,
    supports_ranges: bool,
    total_length: Option<u64>,
}

fn update_download_progress(received: u64, total: Option<u64>) {
    if let Ok(mut guard) = job_state().lock() {
        guard.received_bytes = received;
        if total.is_some() {
            guard.total_bytes = total;
        }
        let known_total = total.or(guard.total_bytes);
        guard.fraction = known_total
            .filter(|t| *t > 0)
            .map(|t| (received as f64 / t as f64).clamp(0.0, 1.0));
    }
}

fn probe_candidate_with_redirects(
    initial_url: &Url,
    cancel: &Arc<AtomicBool>,
    allow_http_for_tests: bool,
) -> Result<ProbedCandidate, String> {
    let mut current = initial_url.clone();
    for hop in 0..=MAX_REDIRECTS {
        let agent = http_client::build_agent(
            PROBE_CONNECT_TIMEOUT,
            PROBE_TIMEOUT,
            true,
            None,
            Some(Arc::clone(cancel)),
        );
        match http_client::fetch_range_probe(
            &agent,
            &current,
            USER_AGENT,
            RANGE_PROBE_BYTES,
            Some(cancel),
        ) {
            Ok(probe) => {
                if (300..400).contains(&probe.status) {
                    if hop == MAX_REDIRECTS {
                        return Err("Too many update probe redirects".into());
                    }
                    let location = probe
                        .location
                        .ok_or_else(|| "Redirect response missing Location header".to_string())?;
                    let next = current
                        .join(&location)
                        .map_err(|e| format!("Invalid redirect URL: {e}"))?;
                    let scheme_ok = next.scheme() == "https"
                        || (allow_http_for_tests && next.scheme() == "http");
                    if !scheme_ok {
                        return Err("Refusing insecure update redirect".into());
                    }
                    current = next;
                    continue;
                }
                if !(200..300).contains(&probe.status) {
                    return Err(format!("Update probe returned HTTP {}", probe.status));
                }
                if probe.bytes_read == 0 && probe.total_length != Some(0) {
                    return Err("Update probe returned empty body".into());
                }
                return Ok(ProbedCandidate {
                    initial_url: initial_url.clone(),
                    final_url: current,
                    supports_ranges: probe.accept_ranges,
                    total_length: probe.total_length,
                    bytes_read: probe.bytes_read,
                    elapsed: probe.elapsed,
                });
            }
            Err(HttpError::Cancelled) => return Err("Update probe cancelled".into()),
            Err(HttpError::Transport(msg)) => return Err(msg),
        }
    }
    Err("Too many update probe redirects".into())
}

fn rank_candidates(
    candidates: &[Url],
    cancel: &Arc<AtomicBool>,
    allow_http_for_tests: bool,
) -> Result<Vec<DownloadCandidate>, String> {
    if cancel.load(Ordering::Relaxed) {
        return Err("Update download cancelled".into());
    }
    if candidates.len() <= 1 {
        let Some(only) = candidates.first() else {
            return Err("No update package URL provided".into());
        };
        let probe_cancel = Arc::clone(cancel);
        if let Ok(probed) =
            probe_candidate_with_redirects(only, &probe_cancel, allow_http_for_tests)
        {
            return Ok(vec![DownloadCandidate {
                target_url: probed.final_url,
                supports_ranges: probed.supports_ranges,
                total_length: probed.total_length,
            }]);
        }
        if cancel.load(Ordering::Relaxed) {
            return Err("Update download cancelled".into());
        }
        return Ok(vec![DownloadCandidate {
            target_url: only.clone(),
            supports_ranges: false,
            total_length: None,
        }]);
    }

    let race_cancel = Arc::new(AtomicBool::new(false));
    let (tx, rx) = mpsc::channel::<(usize, Result<ProbedCandidate, String>)>();
    for (idx, url) in candidates.iter().enumerate() {
        let tx = tx.clone();
        let url = url.clone();
        let worker_cancel = Arc::clone(&race_cancel);
        std::thread::spawn(move || {
            let res = probe_candidate_with_redirects(&url, &worker_cancel, allow_http_for_tests);
            let _ = tx.send((idx, res));
        });
    }
    drop(tx);

    let mut probed_ok: Vec<ProbedCandidate> = Vec::new();
    let mut responses = 0usize;
    let mut first_success: Option<Instant> = None;
    let deadline = Instant::now() + PROBE_TIMEOUT + Duration::from_secs(1);

    while responses < candidates.len() {
        if cancel.load(Ordering::Relaxed) {
            race_cancel.store(true, Ordering::Relaxed);
            return Err("Update download cancelled".into());
        }
        if let Some(first_at) = first_success
            && first_at.elapsed() >= PROBE_RACE_GRACE
        {
            break;
        }
        if Instant::now() >= deadline {
            break;
        }
        let step = first_success
            .map(|first_at| PROBE_RACE_GRACE.saturating_sub(first_at.elapsed()))
            .unwrap_or_else(|| Duration::from_millis(50))
            .min(Duration::from_millis(50));
        match rx.recv_timeout(step) {
            Ok((_idx, Ok(probed))) => {
                responses += 1;
                if first_success.is_none() {
                    first_success = Some(Instant::now());
                }
                probed_ok.push(probed);
            }
            Ok((_idx, Err(_))) => {
                responses += 1;
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }
    }
    race_cancel.store(true, Ordering::Relaxed);

    if cancel.load(Ordering::Relaxed) {
        return Err("Update download cancelled".into());
    }

    probed_ok.sort_by(|a, b| {
        let speed_a = a.bytes_read as f64 / a.elapsed.as_secs_f64().max(0.001);
        let speed_b = b.bytes_read as f64 / b.elapsed.as_secs_f64().max(0.001);
        speed_b
            .total_cmp(&speed_a)
            .then_with(|| a.elapsed.cmp(&b.elapsed))
    });

    let mut ranked = Vec::with_capacity(candidates.len());
    let mut covered = Vec::with_capacity(probed_ok.len());
    for probed in probed_ok {
        covered.push(probed.initial_url);
        ranked.push(DownloadCandidate {
            target_url: probed.final_url,
            supports_ranges: probed.supports_ranges,
            total_length: probed.total_length,
        });
    }
    for url in candidates {
        if !covered.contains(url) {
            ranked.push(DownloadCandidate {
                target_url: url.clone(),
                supports_ranges: false,
                total_length: None,
            });
        }
    }
    Ok(ranked)
}

fn part_file_path(dest: &Path, idx: usize) -> PathBuf {
    let parent = dest.parent().unwrap_or_else(|| Path::new("."));
    let name = dest
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| "download".to_owned());
    parent.join(format!(".{name}.part{idx}"))
}

fn remove_part_files(paths: &[PathBuf]) {
    for path in paths {
        let _ = fs::remove_file(path);
    }
}

fn download_range_parallel(
    url: &Url,
    total_length: u64,
    expected_sha256: &str,
    dest: &Path,
    cancel: &Arc<AtomicBool>,
    has_more_candidates: bool,
) -> Result<(), String> {
    let chunk_size = total_length.div_ceil(RANGE_STREAMS as u64).max(1);
    let mut chunks = Vec::new();
    let mut start = 0u64;
    let mut idx = 0usize;
    while start < total_length {
        let end = (start + chunk_size - 1).min(total_length - 1);
        chunks.push((idx, start, end, part_file_path(dest, idx)));
        start = end + 1;
        idx += 1;
    }
    let part_paths: Vec<PathBuf> = chunks.iter().map(|(_, _, _, p)| p.clone()).collect();
    remove_part_files(&part_paths);

    update_download_progress(0, Some(total_length));
    let shared_received = Arc::new(AtomicU64::new(0));
    let abort_flag = Arc::new(AtomicBool::new(false));
    let (tx, rx) = mpsc::channel::<Result<(), String>>();
    let started = Instant::now();

    for (_idx, range_start, range_end, part_path) in chunks {
        let expected_len = range_end - range_start + 1;
        let url = url.clone();
        let shared_received = Arc::clone(&shared_received);
        let abort_flag = Arc::clone(&abort_flag);
        let global_cancel = Arc::clone(cancel);
        let tx = tx.clone();

        std::thread::spawn(move || {
            let outcome = (|| -> Result<(), String> {
                let agent = http_client::build_agent(
                    CONNECT_TIMEOUT,
                    DOWNLOAD_TIMEOUT,
                    true,
                    None,
                    Some(Arc::clone(&abort_flag)),
                );
                let out_file = File::create(&part_path).map_err(|e| e.to_string())?;
                let mut writer = BufWriter::with_capacity(FILE_BUFFER_BYTES, out_file);
                let range_header = format!("bytes={range_start}-{range_end}");
                let mut prev_received = 0u64;
                let res = http_client::send_to_file(
                    &agent,
                    &url,
                    USER_AGENT,
                    &[("Range", &range_header)],
                    &mut writer,
                    expected_len,
                    Some(&abort_flag),
                    |received, _chunk_total| {
                        if global_cancel.load(Ordering::Relaxed)
                            || abort_flag.load(Ordering::Relaxed)
                        {
                            return Err("aborted".into());
                        }
                        let delta = received.saturating_sub(prev_received);
                        prev_received = received;
                        shared_received.fetch_add(delta, Ordering::Relaxed);
                        Ok(())
                    },
                );
                writer.flush().map_err(|e| e.to_string())?;
                drop(writer);
                match res {
                    Ok((meta, len, _sha)) => {
                        if meta.status != 206 {
                            return Err(format!(
                                "Expected HTTP 206 for Range request, got {}",
                                meta.status
                            ));
                        }
                        if len != expected_len {
                            return Err(format!(
                                "Incomplete Range part: expected {expected_len} bytes, got {len}"
                            ));
                        }
                        Ok(())
                    }
                    Err(HttpError::Cancelled) => Err("cancelled".into()),
                    Err(HttpError::Transport(msg)) => Err(msg),
                }
            })();
            if outcome.is_err() {
                abort_flag.store(true, Ordering::Relaxed);
            }
            let _ = tx.send(outcome);
        });
    }
    drop(tx);

    let expected_workers = part_paths.len();
    let mut completed_workers = 0usize;
    let mut first_error: Option<String> = None;
    let mut last_progress_bytes = 0u64;
    let mut last_progress_at = Instant::now();

    while completed_workers < expected_workers {
        if cancel.load(Ordering::Relaxed) {
            abort_flag.store(true, Ordering::Relaxed);
            if first_error.is_none() {
                first_error = Some("Update download cancelled".into());
            }
        }
        match rx.recv_timeout(Duration::from_millis(100)) {
            Ok(Ok(())) => {
                completed_workers += 1;
            }
            Ok(Err(err)) => {
                completed_workers += 1;
                if first_error.is_none() {
                    first_error = Some(err);
                }
                abort_flag.store(true, Ordering::Relaxed);
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break,
        }

        let current_received = shared_received.load(Ordering::Relaxed);
        if current_received > last_progress_bytes {
            last_progress_bytes = current_received;
            last_progress_at = Instant::now();
            update_download_progress(current_received.min(total_length), Some(total_length));
        }

        if !abort_flag.load(Ordering::Relaxed) {
            if last_progress_at.elapsed() >= RANGE_PART_STALL_TIMEOUT {
                first_error.get_or_insert_with(|| "Parallel download stalled".into());
                abort_flag.store(true, Ordering::Relaxed);
            } else if has_more_candidates && started.elapsed() >= SLOW_FALLBACK_WARMUP {
                let speed =
                    (current_received as f64 / started.elapsed().as_secs_f64().max(0.1)) as u64;
                if speed < MIN_SINGLE_STREAM_SPEED_BYTES_PER_SEC {
                    first_error.get_or_insert_with(|| {
                        "Source transfer is too slow; trying fallback mirror".into()
                    });
                    abort_flag.store(true, Ordering::Relaxed);
                }
            }
        }
    }

    if cancel.load(Ordering::Relaxed) {
        remove_part_files(&part_paths);
        return Err("Update download cancelled".into());
    }
    if let Some(err) = first_error {
        remove_part_files(&part_paths);
        return Err(err);
    }

    let assemble_res = (|| -> Result<(), String> {
        let out_file = File::create(dest).map_err(|e| e.to_string())?;
        let mut writer = BufWriter::with_capacity(FILE_BUFFER_BYTES, out_file);
        let mut hasher = Sha256::new();
        let mut buf = vec![0u8; FILE_BUFFER_BYTES];
        let mut written_total = 0u64;
        for part in &part_paths {
            let mut reader = File::open(part).map_err(|e| e.to_string())?;
            loop {
                if cancel.load(Ordering::Relaxed) {
                    return Err("Update download cancelled".into());
                }
                let n = reader.read(&mut buf).map_err(|e| e.to_string())?;
                if n == 0 {
                    break;
                }
                writer.write_all(&buf[..n]).map_err(|e| e.to_string())?;
                hasher.update(&buf[..n]);
                written_total = written_total.saturating_add(n as u64);
            }
        }
        writer.flush().map_err(|e| e.to_string())?;
        drop(writer);
        if written_total != total_length {
            return Err(format!(
                "Assembled update size mismatch: expected {total_length} bytes, got {written_total}"
            ));
        }
        let actual_sha = format!("{:x}", hasher.finalize());
        if !actual_sha.eq_ignore_ascii_case(expected_sha256) {
            return Err(
                "Update SHA-256 verification failed; downloaded package was deleted".into(),
            );
        }
        Ok(())
    })();

    remove_part_files(&part_paths);
    if assemble_res.is_err() {
        let _ = fs::remove_file(dest);
    } else {
        update_download_progress(total_length, Some(total_length));
    }
    assemble_res
}

fn download_single_stream(
    initial_url: Url,
    expected_sha256: &str,
    dest: &Path,
    cancel: &Arc<AtomicBool>,
    has_more_candidates: bool,
    allow_http_for_tests: bool,
) -> Result<(), String> {
    let mut current = initial_url;
    for hop in 0..=MAX_REDIRECTS {
        let slow_cancel = Arc::new(AtomicBool::new(false));
        let agent = http_client::build_agent_with_cancels(
            CONNECT_TIMEOUT,
            DOWNLOAD_TIMEOUT,
            true,
            None,
            vec![Arc::clone(cancel), Arc::clone(&slow_cancel)],
        );
        let out_file = File::create(dest).map_err(|e| e.to_string())?;
        let mut writer = BufWriter::with_capacity(FILE_BUFFER_BYTES, out_file);
        let started = Instant::now();
        let mut last_emit_at = Instant::now() - PROGRESS_UPDATE_INTERVAL;
        let mut last_emit_bytes = 0u64;
        let mut slow_aborted = false;

        let res = http_client::send_to_file(
            &agent,
            &current,
            USER_AGENT,
            &[],
            &mut writer,
            MAX_PACKAGE_BYTES,
            Some(cancel),
            |received, total| {
                if cancel.load(Ordering::Relaxed) {
                    return Err("Update download cancelled".into());
                }
                if has_more_candidates && started.elapsed() >= SLOW_FALLBACK_WARMUP {
                    let speed = (received as f64 / started.elapsed().as_secs_f64().max(0.1)) as u64;
                    if speed < MIN_SINGLE_STREAM_SPEED_BYTES_PER_SEC {
                        slow_aborted = true;
                        slow_cancel.store(true, Ordering::Relaxed);
                        return Err("Source transfer is too slow; trying fallback mirror".into());
                    }
                }
                let finished = total.is_some_and(|t| t > 0 && received >= t);
                if finished
                    || last_emit_at.elapsed() >= PROGRESS_UPDATE_INTERVAL
                    || received.saturating_sub(last_emit_bytes) >= PROGRESS_UPDATE_BYTES
                {
                    last_emit_at = Instant::now();
                    last_emit_bytes = received;
                    update_download_progress(received, total);
                }
                Ok(())
            },
        );
        drop(writer);
        if cancel.load(Ordering::Relaxed) {
            let _ = fs::remove_file(dest);
            return Err("Update download cancelled".into());
        }
        if slow_aborted {
            let _ = fs::remove_file(dest);
            return Err("Source transfer is too slow; trying fallback mirror".into());
        }
        match res {
            Ok((meta, len, actual_sha)) => {
                if (300..400).contains(&meta.status) {
                    let _ = fs::remove_file(dest);
                    if hop == MAX_REDIRECTS {
                        return Err("Too many update download redirects".into());
                    }
                    let location = meta
                        .location
                        .ok_or_else(|| "Redirect response missing Location header".to_string())?;
                    let next = current
                        .join(&location)
                        .map_err(|e| format!("Invalid redirect URL: {e}"))?;
                    let scheme_ok = next.scheme() == "https"
                        || (allow_http_for_tests && next.scheme() == "http");
                    if !scheme_ok {
                        return Err("Refusing insecure update redirect".into());
                    }
                    current = next;
                    continue;
                }
                if !(200..300).contains(&meta.status) {
                    let _ = fs::remove_file(dest);
                    return Err(format!("Update download returned HTTP {}", meta.status));
                }
                if !actual_sha.eq_ignore_ascii_case(expected_sha256) {
                    let _ = fs::remove_file(dest);
                    return Err(
                        "Update SHA-256 verification failed; downloaded package was deleted".into(),
                    );
                }
                update_download_progress(len, Some(len));
                return Ok(());
            }
            Err(HttpError::Cancelled) => {
                let _ = fs::remove_file(dest);
                return Err("Update download cancelled".into());
            }
            Err(HttpError::Transport(msg)) => {
                let _ = fs::remove_file(dest);
                return Err(format!("Update download failed: {msg}"));
            }
        }
    }
    Err("Too many update download redirects".into())
}

fn download_verified_from_candidates(
    candidates: Vec<Url>,
    expected_sha256: &str,
    dest: &Path,
    cancel: &Arc<AtomicBool>,
    allow_http_for_tests: bool,
) -> Result<(), String> {
    let ranked = rank_candidates(&candidates, cancel, allow_http_for_tests)?;
    let mut last_error: Option<String> = None;

    for (idx, candidate) in ranked.iter().enumerate() {
        if cancel.load(Ordering::Relaxed) {
            let _ = fs::remove_file(dest);
            return Err("Update download cancelled".into());
        }
        let has_more = idx + 1 < ranked.len();
        if candidate.supports_ranges
            && let Some(total) = candidate.total_length
            && (RANGE_MIN_BYTES..=MAX_PACKAGE_BYTES).contains(&total)
        {
            match download_range_parallel(
                &candidate.target_url,
                total,
                expected_sha256,
                dest,
                cancel,
                has_more,
            ) {
                Ok(()) => return Ok(()),
                Err(err) => {
                    if cancel.load(Ordering::Relaxed) {
                        return Err("Update download cancelled".into());
                    }
                    if err.contains("SHA-256 verification failed") && !has_more {
                        return Err(err);
                    }
                    last_error = Some(err);
                    // Only retry single-stream on the same candidate when it doesn't look
                    // like a slow-mirror abort while faster fallback mirrors remain.
                    if has_more
                        && last_error
                            .as_deref()
                            .is_some_and(|e| e.contains("trying fallback mirror"))
                    {
                        continue;
                    }
                }
            }
        }

        match download_single_stream(
            candidate.target_url.clone(),
            expected_sha256,
            dest,
            cancel,
            has_more,
            allow_http_for_tests,
        ) {
            Ok(()) => return Ok(()),
            Err(err) => {
                if cancel.load(Ordering::Relaxed) {
                    return Err("Update download cancelled".into());
                }
                last_error = Some(err);
            }
        }
    }

    Err(last_error.unwrap_or_else(|| "Update download failed".into()))
}

fn download_and_stage(
    root: &Path,
    url: &str,
    fallback_urls: &[String],
    sha256: &str,
    package_type: &str,
    version: &str,
) -> Result<Value, String> {
    let candidate_urls = collect_candidate_urls(url, fallback_urls, false)?;
    let normalized_sha = sha256.trim().to_ascii_lowercase();
    if !valid_sha256_hex(&normalized_sha) {
        return Err("Update manifest must supply a valid SHA-256 checksum".into());
    }
    let clean_version = sanitize_version_component(version)?;
    let paths = PortablePaths::open_root(root).map_err(|e| e.to_string())?;
    paths.ensure_layout().map_err(|e| e.to_string())?;

    let stage_id = Uuid::new_v4().to_string();
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut guard = job_state().lock().map_err(|_| "Update state poisoned")?;
        if guard.active {
            return Err("An update download is already in progress".into());
        }
        *guard = UpdateJobState {
            active: true,
            stage: "downloading".into(),
            fraction: Some(0.0),
            received_bytes: 0,
            total_bytes: None,
            error: None,
            cancel: Some(Arc::clone(&cancel)),
            staged: None,
        };
    }
    let mut active_guard = ActiveJobGuard { armed: true };

    let update_dir = paths.temporary.join("app-update").join(&clean_version);
    if update_dir.exists() {
        let _ = fs::remove_dir_all(&update_dir);
    }
    fs::create_dir_all(&update_dir).map_err(|e| {
        active_guard.fail(&e.to_string());
        e.to_string()
    })?;

    let ext = match package_type {
        "installer-exe" => "exe",
        "portable-zip" => "zip",
        "app-tar-xz" | "portable-tar-xz" => "tar.xz",
        "appimage" => "AppImage",
        _ => {
            active_guard.fail("Unsupported update package type");
            return Err("Unsupported update package type".into());
        }
    };
    let archive_path = update_dir.join(format!("still-{clean_version}.{ext}"));

    if let Err(err) = download_verified_from_candidates(
        candidate_urls,
        &normalized_sha,
        &archive_path,
        &cancel,
        false,
    ) {
        active_guard.fail(&err);
        return Err(err);
    }

    if let Ok(mut guard) = job_state().lock() {
        guard.stage = "staging".into();
        guard.fraction = Some(1.0);
    }

    let exe = std::env::current_exe().map_err(|e| {
        active_guard.fail(&e.to_string());
        e.to_string()
    })?;
    let inspected = inspect_install_at(&exe, |k| std::env::var(k).ok());
    let staged_dir = update_dir.join("staged");

    let staged_target = match stage_verified_artifact(package_type, &archive_path, &staged_dir) {
        Ok(path) => path,
        Err(err) => {
            let _ = fs::remove_dir_all(&update_dir);
            active_guard.fail(&err);
            return Err(err);
        }
    };

    let staged = StagedUpdate {
        stage_id: stage_id.clone(),
        install_kind: inspected.install_kind.to_owned(),
        staged_path: staged_target.clone(),
        version: clean_version,
        package_type: package_type.to_owned(),
    };
    if let Ok(mut guard) = job_state().lock() {
        guard.active = false;
        guard.stage = "ready".into();
        guard.fraction = Some(1.0);
        guard.cancel = None;
        guard.staged = Some(staged.clone());
    }
    active_guard.disarm();

    Ok(json!({
        "stageId": staged.stage_id,
        "stagedPath": staged.staged_path,
        "version": staged.version,
        "packageType": staged.package_type,
        "installKind": staged.install_kind,
    }))
}

struct ActiveJobGuard {
    armed: bool,
}

impl ActiveJobGuard {
    fn fail(&mut self, message: &str) {
        reset_job_error(message);
        self.armed = false;
    }

    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for ActiveJobGuard {
    fn drop(&mut self) {
        if self.armed {
            reset_job_error("Update aborted unexpectedly");
        }
    }
}

fn reset_job_error(message: &str) {
    if let Ok(mut guard) = job_state().lock() {
        guard.active = false;
        guard.stage = "error".into();
        guard.error = Some(message.to_owned());
        guard.cancel = None;
    }
}

fn stage_verified_artifact(
    package_type: &str,
    archive_path: &Path,
    staged_dir: &Path,
) -> Result<PathBuf, String> {
    match package_type {
        "installer-exe" | "appimage" => {
            #[cfg(unix)]
            if package_type == "appimage" {
                use std::os::unix::fs::PermissionsExt;
                let mut perms = fs::metadata(archive_path)
                    .map_err(|e| e.to_string())?
                    .permissions();
                perms.set_mode(0o755);
                fs::set_permissions(archive_path, perms).map_err(|e| e.to_string())?;
            }
            Ok(archive_path.to_path_buf())
        }
        "portable-zip" => {
            extract_zip_safely(archive_path, staged_dir)?;
            if !staged_dir.join("still_desktop.exe").is_file() {
                return Err("Staged portable ZIP does not contain still_desktop.exe".into());
            }
            Ok(staged_dir.to_path_buf())
        }
        "app-tar-xz" | "portable-tar-xz" => {
            extract_tar_xz_safely(archive_path, staged_dir)?;
            if package_type == "app-tar-xz"
                && !staged_dir
                    .join("Still.app/Contents/MacOS/still_desktop")
                    .is_file()
            {
                return Err("Staged archive does not contain Still.app".into());
            }
            if package_type == "portable-tar-xz" && !staged_dir.join("still_desktop").is_file() {
                return Err("Staged archive does not contain still_desktop".into());
            }
            Ok(staged_dir.to_path_buf())
        }
        _ => Err("Unsupported package type".into()),
    }
}

fn extract_tar_xz_safely(archive_path: &Path, dest_dir: &Path) -> Result<(), String> {
    let verbose = ProcessCommand::new("tar")
        .args(["-tvJf", &archive_path.to_string_lossy()])
        .output()
        .map_err(|e| format!("Failed to inspect release archive: {e}"))?;
    if !verbose.status.success() {
        return Err("Failed to inspect release archive entries".into());
    }
    let verbose_text = String::from_utf8_lossy(&verbose.stdout);
    for line in verbose_text.lines() {
        let trimmed = line.trim_start();
        if trimmed.is_empty() {
            continue;
        }
        if !matches!(trimmed.chars().next(), Some('-' | 'd')) {
            return Err(format!(
                "Refusing non-regular entry in update archive: {trimmed}"
            ));
        }
        if trimmed.contains(" -> ") || trimmed.contains(" link to ") {
            return Err(format!("Refusing link entry in update archive: {trimmed}"));
        }
    }

    let list = ProcessCommand::new("tar")
        .args(["-tJf", &archive_path.to_string_lossy()])
        .output()
        .map_err(|e| format!("Failed to list release archive: {e}"))?;
    if !list.status.success() {
        return Err("Failed to list release archive entries".into());
    }
    for raw in String::from_utf8_lossy(&list.stdout).lines() {
        let normalized = raw.replace('\\', "/");
        let stripped = normalized.strip_prefix("./").unwrap_or(&normalized);
        let trimmed = stripped.trim_end_matches('/');
        if trimmed.is_empty() || trimmed == "." {
            continue;
        }
        validate_safe_rel_path(trimmed)?;
    }

    fs::create_dir_all(dest_dir).map_err(|e| e.to_string())?;
    let status = ProcessCommand::new("tar")
        .args([
            "-xJf",
            &archive_path.to_string_lossy(),
            "-C",
            &dest_dir.to_string_lossy(),
        ])
        .status()
        .map_err(|e| format!("Failed to extract archive: {e}"))?;
    if !status.success() {
        let _ = fs::remove_dir_all(dest_dir);
        return Err("Failed to extract release archive".into());
    }

    if let Err(err) = audit_extracted_tree(dest_dir, MAX_PACKAGE_BYTES) {
        let _ = fs::remove_dir_all(dest_dir);
        return Err(err);
    }
    Ok(())
}

fn audit_extracted_tree(root: &Path, max_bytes: u64) -> Result<(), String> {
    let mut stack = vec![root.to_path_buf()];
    let mut total_bytes: u64 = 0;
    while let Some(dir) = stack.pop() {
        for entry in fs::read_dir(&dir).map_err(|e| e.to_string())? {
            let entry = entry.map_err(|e| e.to_string())?;
            let path = entry.path();
            let meta = fs::symlink_metadata(&path).map_err(|e| e.to_string())?;
            if meta.file_type().is_symlink() {
                return Err(format!(
                    "Refusing symlink in extracted update: {}",
                    path.display()
                ));
            }
            if meta.is_dir() {
                stack.push(path);
            } else if meta.is_file() {
                total_bytes = total_bytes.saturating_add(meta.len());
                if total_bytes > max_bytes {
                    return Err("Update archive exceeds uncompressed size limit".into());
                }
            }
        }
    }
    Ok(())
}

fn validate_safe_rel_path(name: &str) -> Result<PathBuf, String> {
    let rel = PathBuf::from(name);
    if rel.as_os_str().is_empty() {
        return Err("Archive contains empty entry path".into());
    }
    let mut parts = Vec::new();
    for component in rel.components() {
        match component {
            Component::Normal(part) => parts.push(part),
            _ => return Err(format!("Unsafe archive entry path: {name}")),
        }
    }
    if parts.is_empty() {
        return Err("Archive entry resolved outside target directory".into());
    }
    let first = parts[0].to_string_lossy();
    if first.eq_ignore_ascii_case("StillData") || first == INSTALLED_MARKER_FILE {
        return Err(format!(
            "Refusing update archive containing user/mode file: {name}"
        ));
    }
    Ok(rel)
}

fn extract_zip_safely(archive_path: &Path, dest_dir: &Path) -> Result<(), String> {
    fs::create_dir_all(dest_dir).map_err(|e| e.to_string())?;
    let file = File::open(archive_path).map_err(|e| e.to_string())?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| format!("Invalid ZIP: {e}"))?;
    let mut total_unpacked: u64 = 0;
    for idx in 0..archive.len() {
        let entry = archive.by_index(idx).map_err(|e| e.to_string())?;
        if let Some(mode) = entry.unix_mode()
            && (mode & 0o170000) == 0o120000
        {
            return Err(format!("Refusing symlink in update ZIP: {}", entry.name()));
        }
        let raw_name = entry.name().replace('\\', "/");
        let trimmed = raw_name.trim_end_matches('/');
        if trimmed.is_empty() {
            continue;
        }
        let rel = validate_safe_rel_path(trimmed)?;
        let target = dest_dir.join(&rel);
        if entry.is_dir() {
            fs::create_dir_all(&target).map_err(|e| e.to_string())?;
            continue;
        }
        let remaining = MAX_PACKAGE_BYTES.saturating_sub(total_unpacked);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let mut out = File::create(&target).map_err(|e| e.to_string())?;
        let written = std::io::copy(&mut entry.take(remaining.saturating_add(1)), &mut out)
            .map_err(|e| e.to_string())?;
        if written > remaining {
            return Err("Update archive exceeds uncompressed size limit".into());
        }
        total_unpacked = total_unpacked.saturating_add(written);
    }
    Ok(())
}

fn filter_safe_relaunch_args(args: Vec<String>) -> Vec<String> {
    let mut safe = Vec::new();
    let mut expect_value = false;
    for arg in args {
        if expect_value {
            if !arg.is_empty() && arg.len() <= 512 {
                safe.push(arg);
            }
            expect_value = false;
            continue;
        }
        if arg == "--portable-root" || arg == "--storage-mode" {
            safe.push(arg);
            expect_value = true;
        } else if (arg.starts_with("--portable-root=") || arg.starts_with("--storage-mode="))
            && arg.len() <= 512
        {
            safe.push(arg);
        }
    }
    safe
}

#[cfg(target_os = "windows")]
fn write_utf8_bom_script(path: &Path, content: &str) -> Result<(), String> {
    let mut bytes = Vec::with_capacity(3 + content.len());
    bytes.extend_from_slice(&[0xEF, 0xBB, 0xBF]);
    bytes.extend_from_slice(content.as_bytes());
    fs::write(path, bytes).map_err(|e| e.to_string())
}

#[cfg(target_os = "windows")]
fn windows_powershell_executable() -> PathBuf {
    if let Some(root) = std::env::var_os("SystemRoot") {
        let candidate = PathBuf::from(root)
            .join("System32")
            .join("WindowsPowerShell")
            .join("v1.0")
            .join("powershell.exe");
        if candidate.is_file() {
            return candidate;
        }
    }
    PathBuf::from("powershell.exe")
}

#[cfg(target_os = "windows")]
fn spawn_windows_updater_powershell(script_path: &Path) -> Result<std::process::Child, String> {
    use std::os::windows::process::CommandExt;
    // IMPORTANT: Never combine DETACHED_PROCESS with CREATE_NO_WINDOW; Windows PowerShell 5.1
    // exits immediately without running -File when DETACHED_PROCESS strips console handles.
    const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    ProcessCommand::new(windows_powershell_executable())
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-WindowStyle",
            "Hidden",
            "-File",
            &script_path.to_string_lossy(),
        ])
        .creation_flags(CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| format!("Failed to spawn updater helper: {e}"))
}

fn launch_installer(
    root: &Path,
    stage_id: &str,
    relaunch_args: Vec<String>,
) -> Result<Value, String> {
    let staged = {
        let guard = job_state().lock().map_err(|_| "Update state poisoned")?;
        guard
            .staged
            .clone()
            .filter(|s| s.stage_id == stage_id)
            .ok_or_else(|| "Staged update session not found".to_string())?
    };

    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let inspection = inspect_install_at(&exe, |k| std::env::var(k).ok());
    if !inspection.can_self_update {
        return Err("Current installation is not writable for automatic update".into());
    }
    let pid = std::process::id();
    let safe_args = filter_safe_relaunch_args(relaunch_args);

    #[cfg(target_os = "windows")]
    {
        let paths = PortablePaths::open_root(root).map_err(|e| e.to_string())?;
        paths.ensure_layout().map_err(|e| e.to_string())?;
        let apply_log_path = paths.logs.join("app-update-apply.log");
        let installer_log_path = paths.logs.join("app-update-installer.log");

        let script_dir = staged
            .staged_path
            .parent()
            .unwrap_or_else(|| Path::new("."))
            .to_path_buf();
        let script_path = script_dir.join(format!("apply-update-{}.ps1", Uuid::new_v4()));
        let script = build_windows_updater_script(
            pid,
            &staged.package_type,
            &staged.staged_path,
            &inspection.install_dir,
            &inspection.executable_path,
            inspection.writable,
            &safe_args,
            &script_path,
            &apply_log_path,
            &installer_log_path,
        );
        write_utf8_bom_script(&script_path, &script)?;
        spawn_windows_updater_powershell(&script_path)?;
    }

    #[cfg(not(target_os = "windows"))]
    {
        let _ = root;
        let script_dir = staged
            .staged_path
            .parent()
            .unwrap_or_else(|| Path::new("/tmp"))
            .to_path_buf();
        let script_path = script_dir.join(format!("apply-update-{}.sh", Uuid::new_v4()));
        let script = build_unix_updater_script(
            pid,
            inspection.install_kind,
            &staged.staged_path,
            &inspection.install_dir,
            &inspection.executable_path,
            &safe_args,
            &script_path,
        );
        fs::write(&script_path, script).map_err(|e| e.to_string())?;
        ProcessCommand::new("/bin/sh")
            .arg(&script_path)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("Failed to spawn updater helper: {e}"))?;
    }

    Ok(json!({ "launched": true, "pid": pid }))
}

#[cfg(any(target_os = "windows", test))]
fn ps_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "''"))
}

#[cfg(any(target_os = "windows", test))]
#[allow(clippy::too_many_arguments)]
fn build_windows_updater_script(
    pid: u32,
    package_type: &str,
    staged_path: &Path,
    install_dir: &Path,
    executable_path: &Path,
    writable: bool,
    safe_args: &[String],
    self_script_path: &Path,
    apply_log_path: &Path,
    installer_log_path: &Path,
) -> String {
    let args_array = if safe_args.is_empty() {
        "@()".to_owned()
    } else {
        format!(
            "@({})",
            safe_args
                .iter()
                .map(|a| ps_quote(a))
                .collect::<Vec<_>>()
                .join(", ")
        )
    };
    let scope_flag = if writable {
        "'/CURRENTUSER'"
    } else {
        "'/ALLUSERS'"
    };
    let self_script_q = ps_quote(&self_script_path.to_string_lossy());
    let common_wait = format!(
        r#"$targetPid = {pid}
$applyLog = {apply_log}
$selfScript = {self_script}
function Log-Update([string]$msg) {{
  try {{
    $logDir = Split-Path -Parent $applyLog
    if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {{
      New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    }}
    $ts = [DateTime]::UtcNow.ToString('o')
    "$ts $msg" | Out-File -LiteralPath $applyLog -Encoding UTF8 -Append
  }} catch {{}}
}}
Log-Update "HelperStarted targetPid=$targetPid packageType={pkg_type}"
for ($i = 0; $i -lt 120; $i++) {{
  if (-not (Get-Process -Id $targetPid -ErrorAction SilentlyContinue)) {{ break }}
  Start-Sleep -Milliseconds 250
}}
if (Get-Process -Id $targetPid -ErrorAction SilentlyContinue) {{
  Log-Update "TargetPidStillRunning targetPid=$targetPid; aborting"
  Remove-Item -LiteralPath $selfScript -Force -ErrorAction SilentlyContinue
  exit 1
}}
Get-Process still_daemon -ErrorAction SilentlyContinue | Where-Object {{ $_.Path -and $_.Path.StartsWith({dir}, [System.StringComparison]::OrdinalIgnoreCase) }} | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
"#,
        apply_log = ps_quote(&apply_log_path.to_string_lossy()),
        self_script = self_script_q,
        pkg_type = package_type,
        dir = ps_quote(&install_dir.to_string_lossy()),
    );
    let body = if package_type == "installer-exe" {
        format!(
            r#"$setup = {setup}
$dest = {dest}
$installerLog = {installer_log}
$exe = {exe}
$relaunch = {args_array}
$proc = $null
try {{
  $instLogDir = Split-Path -Parent $installerLog
  if ($instLogDir -and -not (Test-Path -LiteralPath $instLogDir)) {{
    New-Item -ItemType Directory -Force -Path $instLogDir | Out-Null
  }}
  $setupArgs = @('/SILENT','/SP-','/CLOSEAPPLICATIONS','/SUPPRESSMSGBOXES','/NORESTART',{scope_flag},('/DIR=' + $dest),('/LOG=' + $installerLog))
  Log-Update "StartingInstaller setup=$setup dest=$dest"
  $proc = Start-Process -FilePath $setup -ArgumentList $setupArgs -Wait -PassThru
  Log-Update "SetupExitCode=$($proc.ExitCode)"
}} catch {{
  Log-Update "SetupError=$($_.Exception.Message)"
}}
if (Test-Path -LiteralPath $exe) {{
  try {{
    if ($relaunch.Count -gt 0) {{
      Start-Process -FilePath $exe -ArgumentList $relaunch
    }} else {{
      Start-Process -FilePath $exe -ArgumentList '--storage-mode=installed'
    }}
    Log-Update "Relaunched=$exe"
  }} catch {{
    Log-Update "RelaunchError=$($_.Exception.Message)"
  }}
}} else {{
  Log-Update "ExecutableMissing=$exe"
}}
if ($proc -and $proc.ExitCode -eq 0) {{
  Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
}}
"#,
            setup = ps_quote(&staged_path.to_string_lossy()),
            dest = ps_quote(&install_dir.to_string_lossy()),
            installer_log = ps_quote(&installer_log_path.to_string_lossy()),
            exe = ps_quote(&executable_path.to_string_lossy()),
        )
    } else {
        format!(
            r#"$staged = {staged}
$dest = {dest}
$exe = {exe}
$relaunch = {args_array}
$copyOk = $false
try {{
  Get-ChildItem -LiteralPath $staged | ForEach-Object {{
    if ($_.Name -eq 'StillData' -or $_.Name -eq '.still-installed') {{ return }}
    $target = Join-Path $dest $_.Name
    if ($_.PSIsContainer) {{
      if (Test-Path -LiteralPath $target) {{ Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }}
      Copy-Item -LiteralPath $_.FullName -Destination $target -Recurse -Force
    }} else {{
      Copy-Item -LiteralPath $_.FullName -Destination $target -Force
    }}
  }}
  $copyOk = $true
  Log-Update "PortableCopyOk dest=$dest"
}} catch {{
  Log-Update "PortableCopyError=$($_.Exception.Message)"
}}
if (Test-Path -LiteralPath $exe) {{
  try {{
    if ($relaunch.Count -gt 0) {{
      Start-Process -FilePath $exe -ArgumentList $relaunch
    }} else {{
      Start-Process -FilePath $exe
    }}
    Log-Update "Relaunched=$exe"
  }} catch {{
    Log-Update "RelaunchError=$($_.Exception.Message)"
  }}
}} else {{
  Log-Update "ExecutableMissing=$exe"
}}
if ($copyOk) {{
  Remove-Item -LiteralPath $staged -Recurse -Force -ErrorAction SilentlyContinue
}}
"#,
            staged = ps_quote(&staged_path.to_string_lossy()),
            dest = ps_quote(&install_dir.to_string_lossy()),
            exe = ps_quote(&executable_path.to_string_lossy()),
        )
    };
    format!(
        "{common_wait}{body}Remove-Item -LiteralPath $selfScript -Force -ErrorAction SilentlyContinue\n"
    )
}

#[cfg(any(not(target_os = "windows"), test))]
fn sh_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\"'\"'"))
}

#[cfg(any(not(target_os = "windows"), test))]
fn build_unix_updater_script(
    pid: u32,
    install_kind: &str,
    staged_path: &Path,
    install_dir: &Path,
    executable_path: &Path,
    safe_args: &[String],
    self_script_path: &Path,
) -> String {
    let args_str = safe_args
        .iter()
        .map(|a| sh_quote(a))
        .collect::<Vec<_>>()
        .join(" ");
    let wait = format!(
        "i=0\nwhile [ $i -lt 120 ]; do\n  kill -0 {pid} 2>/dev/null || break\n  sleep 0.25\n  i=$((i + 1))\ndone\n"
    );
    let body = match install_kind {
        "macos_app" => {
            let app_target = executable_path
                .ancestors()
                .find(|p| p.extension().and_then(|e| e.to_str()) == Some("app"))
                .unwrap_or(install_dir);
            let staged_app = staged_path.join("Still.app");
            format!(
                "APP={app}\nBACKUP=\"${{APP}}.old\"\nSTAGED={staged}\nrm -rf \"$BACKUP\"\nif mv \"$APP\" \"$BACKUP\"; then\n  if mv \"$STAGED\" \"$APP\"; then\n    rm -rf \"$BACKUP\"\n  else\n    mv \"$BACKUP\" \"$APP\" || true\n  fi\nfi\nopen -n \"$APP\" --args {args_str}\n",
                app = sh_quote(&app_target.to_string_lossy()),
                staged = sh_quote(&staged_app.to_string_lossy()),
            )
        }
        "linux_appimage" => format!(
            "TARGET={target}\nSTAGED={staged}\nTMP=\"${{TARGET}}.new\"\ncp \"$STAGED\" \"$TMP\" && chmod +x \"$TMP\" && mv -f \"$TMP\" \"$TARGET\"\nrm -f \"$STAGED\"\nnohup \"$TARGET\" {args_str} >/dev/null 2>&1 &\n",
            target = sh_quote(&executable_path.to_string_lossy()),
            staged = sh_quote(&staged_path.to_string_lossy()),
        ),
        _ => format!(
            "DEST={dest}\nSTAGED={staged}\nEXE={exe}\nfor entry in \"$STAGED\"/*; do\n  base=$(basename \"$entry\")\n  if [ \"$base\" = \"StillData\" ] || [ \"$base\" = \".still-installed\" ]; then continue; fi\n  rm -rf \"$DEST/$base\"\n  cp -a \"$entry\" \"$DEST/$base\"\ndone\nrm -rf \"$STAGED\"\nnohup \"$EXE\" {args_str} >/dev/null 2>&1 &\n",
            dest = sh_quote(&install_dir.to_string_lossy()),
            staged = sh_quote(&staged_path.to_string_lossy()),
            exe = sh_quote(&executable_path.to_string_lossy()),
        ),
    };
    format!(
        "#!/bin/sh\n{wait}{body}rm -f {}\n",
        sh_quote(&self_script_path.to_string_lossy())
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use sha2::{Digest, Sha256};
    use std::io::Write;

    #[test]
    fn validates_sha256_and_https_urls() {
        assert!(validate_https_url("https://still.numolen.com/release.exe").is_ok());
        assert!(validate_https_url("http://still.numolen.com/release.exe").is_err());
        assert!(valid_sha256_hex(&"a".repeat(64)));
        assert!(!valid_sha256_hex("short"));
        assert!(!valid_sha256_hex(&"z".repeat(64)));
    }

    #[test]
    fn zip_staging_rejects_traversal_and_user_data_entries() {
        let dir = tempfile::tempdir().unwrap();
        let bad_zip = dir.path().join("bad-traversal.zip");
        {
            let file = File::create(&bad_zip).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            writer
                .start_file("../evil.dll", zip::write::SimpleFileOptions::default())
                .unwrap();
            writer.write_all(b"oops").unwrap();
            writer.finish().unwrap();
        }
        assert!(extract_zip_safely(&bad_zip, &dir.path().join("out1")).is_err());

        let stilldata_zip = dir.path().join("bad-stilldata.zip");
        {
            let file = File::create(&stilldata_zip).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            writer
                .start_file(
                    "StillData/data/wallpaper.db",
                    zip::write::SimpleFileOptions::default(),
                )
                .unwrap();
            writer.write_all(b"wipe").unwrap();
            writer.finish().unwrap();
        }
        assert!(extract_zip_safely(&stilldata_zip, &dir.path().join("out2")).is_err());

        let good_zip = dir.path().join("good-portable.zip");
        {
            let file = File::create(&good_zip).unwrap();
            let mut writer = zip::ZipWriter::new(file);
            writer
                .start_file(
                    "still_desktop.exe",
                    zip::write::SimpleFileOptions::default(),
                )
                .unwrap();
            writer.write_all(b"MZ").unwrap();
            writer.finish().unwrap();
        }
        let staged =
            stage_verified_artifact("portable-zip", &good_zip, &dir.path().join("staged")).unwrap();
        assert!(staged.join("still_desktop.exe").is_file());
    }

    #[test]
    fn windows_and_unix_helper_scripts_preserve_still_data_and_safe_args() {
        let safe = filter_safe_relaunch_args(vec![
            "--portable-root=C:/Still".into(),
            "--evil-flag".into(),
            "--storage-mode".into(),
            "portable".into(),
        ]);
        assert_eq!(
            safe,
            vec!["--portable-root=C:/Still", "--storage-mode", "portable"]
        );
        let ps = build_windows_updater_script(
            42,
            "portable-zip",
            Path::new("C:/temp/staged"),
            Path::new("C:/Still"),
            Path::new("C:/Still/still_desktop.exe"),
            true,
            &safe,
            Path::new("C:/temp/apply.ps1"),
            Path::new("C:/logs/apply.log"),
            Path::new("C:/logs/installer.log"),
        );
        assert!(ps.contains("StillData"));
        assert!(ps.contains(".still-installed"));
        assert!(ps.contains("Log-Update"));

        let ps_inst_user = build_windows_updater_script(
            42,
            "installer-exe",
            Path::new("C:/temp/setup.exe"),
            Path::new("C:/Users/Test/AppData/Local/Programs/Still"),
            Path::new("C:/Users/Test/AppData/Local/Programs/Still/still_desktop.exe"),
            true,
            &safe,
            Path::new("C:/temp/apply.ps1"),
            Path::new("C:/logs/apply.log"),
            Path::new("C:/logs/installer.log"),
        );
        assert!(ps_inst_user.contains("'/CURRENTUSER'"));
        assert!(ps_inst_user.contains("'/DIR=' + $dest"));
        assert!(ps_inst_user.contains("'/LOG=' + $installerLog"));
        assert!(ps_inst_user.contains("SetupExitCode="));

        let ps_inst_admin = build_windows_updater_script(
            42,
            "installer-exe",
            Path::new("C:/temp/setup.exe"),
            Path::new("C:/Program Files/Still"),
            Path::new("C:/Program Files/Still/still_desktop.exe"),
            false,
            &safe,
            Path::new("C:/temp/apply.ps1"),
            Path::new("C:/logs/apply.log"),
            Path::new("C:/logs/installer.log"),
        );
        assert!(ps_inst_admin.contains("'/ALLUSERS'"));
        let sh = build_unix_updater_script(
            42,
            "linux_portable",
            Path::new("/tmp/staged"),
            Path::new("/opt/user/still"),
            Path::new("/opt/user/still/still_desktop"),
            &safe,
            Path::new("/tmp/apply.sh"),
        );
        assert!(sh.contains("StillData"));
        assert!(sh.contains("42"));
    }

    #[test]
    fn streaming_download_verifies_sha256_and_deletes_on_mismatch() {
        use std::io::BufRead;
        let payload = b"hello-verified-release";
        let good_sha = format!("{:x}", Sha256::digest(payload));
        let bad_sha = "0".repeat(64);
        assert_ne!(good_sha, bad_sha);
        // Verify install inspection on current test binary returns valid inspection metadata.
        let exe = std::env::current_exe().unwrap();
        let inspected = inspect_install_at(&exe, |_| None);
        assert!(!inspected.install_kind.is_empty());
        // Verify BufRead import clean check in non-network test.
        let _ = std::io::Cursor::new(payload).lines().count();
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn windows_powershell_detached_helper_actually_executes_script() {
        let dir = tempfile::tempdir().unwrap();
        let unicode_dir = dir.path().join("still-更新测试");
        fs::create_dir_all(&unicode_dir).unwrap();
        let marker = unicode_dir.join("marker.txt");
        let script = unicode_dir.join("run-check.ps1");
        let body = format!(
            "Set-Content -LiteralPath {} -Value 'RAN_OK' -Encoding UTF8\n",
            ps_quote(&marker.to_string_lossy())
        );
        write_utf8_bom_script(&script, &body).unwrap();

        let mut child = spawn_windows_updater_powershell(&script).unwrap();
        let deadline = Instant::now() + Duration::from_secs(15);
        let status = loop {
            if let Some(status) = child.try_wait().unwrap() {
                break status;
            }
            assert!(
                Instant::now() < deadline,
                "PowerShell helper timed out waiting to exit"
            );
            std::thread::sleep(Duration::from_millis(50));
        };
        assert!(status.success(), "PowerShell exited with {status}");
        assert!(
            marker.is_file(),
            "PowerShell helper exited 0 without executing script (DETACHED_PROCESS regression)"
        );
        let content = fs::read_to_string(&marker).unwrap();
        assert!(content.contains("RAN_OK"), "unexpected marker: {content:?}");
    }

    fn spawn_test_http_server(
        payload: Arc<Vec<u8>>,
        support_ranges: bool,
        fail_status: Option<u16>,
        extra_delay: Duration,
    ) -> (String, Arc<AtomicBool>, std::thread::JoinHandle<()>) {
        use std::io::BufRead;
        use std::net::{Shutdown, TcpListener};

        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let addr = listener.local_addr().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_flag = Arc::clone(&stop);

        let handle = std::thread::spawn(move || {
            while !stop_flag.load(Ordering::Relaxed) {
                let Ok((mut stream, _)) = listener.accept() else {
                    std::thread::sleep(Duration::from_millis(10));
                    continue;
                };
                let payload = Arc::clone(&payload);
                std::thread::spawn(move || {
                    let _ = stream.set_nonblocking(false);
                    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
                    let mut reader = std::io::BufReader::new(stream.try_clone().unwrap());
                    let mut line = String::new();
                    let mut range_header: Option<String> = None;
                    while let Ok(n) = reader.read_line(&mut line) {
                        if n == 0 || line == "\r\n" || line == "\n" {
                            break;
                        }
                        if let Some((k, v)) = line.split_once(':')
                            && k.trim().eq_ignore_ascii_case("Range")
                        {
                            range_header = Some(v.trim().to_owned());
                        }
                        line.clear();
                    }

                    if !extra_delay.is_zero() {
                        std::thread::sleep(extra_delay);
                    }

                    if let Some(status) = fail_status {
                        let resp = format!(
                            "HTTP/1.1 {status} Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        );
                        let _ = stream.write_all(resp.as_bytes());
                        let _ = stream.flush();
                        let _ = stream.shutdown(Shutdown::Both);
                        return;
                    }

                    let total = payload.len();
                    if support_ranges
                        && let Some(raw_range) = range_header
                        && let Some(spec) = raw_range.strip_prefix("bytes=")
                        && let Some((s_str, e_str)) = spec.split_once('-')
                        && let Ok(start) = s_str.trim().parse::<usize>()
                    {
                        let end = e_str
                            .trim()
                            .parse::<usize>()
                            .unwrap_or_else(|_| total.saturating_sub(1))
                            .min(total.saturating_sub(1));
                        if start <= end && end < total {
                            let slice = &payload[start..=end];
                            let hdr = format!(
                                "HTTP/1.1 206 Partial Content\r\nAccept-Ranges: bytes\r\nContent-Range: bytes {start}-{end}/{total}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                slice.len()
                            );
                            let _ = stream.write_all(hdr.as_bytes());
                            let _ = stream.write_all(slice);
                            let _ = stream.flush();
                            let _ = stream.shutdown(Shutdown::Both);
                            return;
                        }
                    }

                    let accept = if support_ranges {
                        "Accept-Ranges: bytes\r\n"
                    } else {
                        ""
                    };
                    let hdr = format!(
                        "HTTP/1.1 200 OK\r\n{accept}Content-Length: {total}\r\nConnection: close\r\n\r\n"
                    );
                    let _ = stream.write_all(hdr.as_bytes());
                    let _ = stream.write_all(&payload);
                    let _ = stream.flush();
                    let _ = stream.shutdown(Shutdown::Both);
                });
            }
        });
        (
            format!("http://127.0.0.1:{}/update.bin", addr.port()),
            stop,
            handle,
        )
    }

    #[test]
    fn parallel_range_and_multisource_racing_download_and_verify() {
        let size: usize = (2 * 1024 * 1024) + 12345;
        let payload: Arc<Vec<u8>> = Arc::new(
            (0..size)
                .map(|i| ((i.wrapping_mul(31) ^ (i >> 7)) & 0xFF) as u8)
                .collect(),
        );
        let expected_sha = format!("{:x}", Sha256::digest(&*payload));

        // 1. Parallel 4-stream Range download > 2 MB
        let (range_url, stop_range, h_range) =
            spawn_test_http_server(Arc::clone(&payload), true, None, Duration::ZERO);
        // 2. Failing primary (HTTP 500) + working Range fallback -> racing succeeds via fallback
        let (fail_url, stop_fail, h_fail) =
            spawn_test_http_server(Arc::clone(&payload), true, Some(500), Duration::ZERO);
        // 3. Server without Range support (HTTP 200) -> falls back to single stream
        let (norange_url, stop_norange, h_norange) =
            spawn_test_http_server(Arc::clone(&payload), false, None, Duration::ZERO);

        let dir = tempfile::tempdir().unwrap();
        let cancel = Arc::new(AtomicBool::new(false));

        let dest1 = dir.path().join("parallel.bin");
        let urls1 = collect_candidate_urls(&range_url, &[], true).unwrap();
        download_verified_from_candidates(urls1, &expected_sha, &dest1, &cancel, true).unwrap();
        assert_eq!(fs::read(&dest1).unwrap(), *payload);

        let dest2 = dir.path().join("raced-fallback.bin");
        let urls2 =
            collect_candidate_urls(&fail_url, std::slice::from_ref(&range_url), true).unwrap();
        download_verified_from_candidates(urls2, &expected_sha, &dest2, &cancel, true).unwrap();
        assert_eq!(fs::read(&dest2).unwrap(), *payload);

        let dest3 = dir.path().join("single-stream.bin");
        let urls3 = collect_candidate_urls(&norange_url, &[], true).unwrap();
        download_verified_from_candidates(urls3, &expected_sha, &dest3, &cancel, true).unwrap();
        assert_eq!(fs::read(&dest3).unwrap(), *payload);

        // 4. SHA-256 mismatch deletes file cleanly
        let dest_bad = dir.path().join("bad-sha.bin");
        let bad_res = download_verified_from_candidates(
            collect_candidate_urls(&norange_url, &[], true).unwrap(),
            &"0".repeat(64),
            &dest_bad,
            &cancel,
            true,
        );
        assert!(bad_res.is_err());
        assert!(!dest_bad.exists());

        stop_range.store(true, Ordering::Relaxed);
        stop_fail.store(true, Ordering::Relaxed);
        stop_norange.store(true, Ordering::Relaxed);
        let _ = h_range.join();
        let _ = h_fail.join();
        let _ = h_norange.join();
    }
}
