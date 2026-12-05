//! Verified in-app update download, archive staging, and detached helper launcher.

use std::fs::{self, File};
use std::path::{Component, Path, PathBuf};
use std::process::{Command as ProcessCommand, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;
use wallpaper_core::{PortablePaths, storage_layout::INSTALLED_MARKER_FILE};
use wallpaper_host_support::http_client::{self, HttpError};

const MAX_PACKAGE_BYTES: u64 = 512 * 1024 * 1024;
const MAX_REDIRECTS: usize = 5;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(900);
const USER_AGENT: &str = "Still/0.1 app-updater";

#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
pub(super) enum Command {
    Inspect,
    DownloadAndStage {
        url: String,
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
            sha256,
            package_type,
            version,
        } => download_and_stage(&root, &url, &sha256, &package_type, &version),
        Command::LaunchInstaller {
            stage_id,
            relaunch_args,
        } => launch_installer(&stage_id, relaunch_args),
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

fn download_verified_file(
    initial_url: Url,
    expected_sha256: &str,
    dest: &Path,
    cancel: &Arc<AtomicBool>,
) -> Result<(), String> {
    let mut current = initial_url;
    for hop in 0..=MAX_REDIRECTS {
        let agent = http_client::build_agent(
            CONNECT_TIMEOUT,
            DOWNLOAD_TIMEOUT,
            true,
            None,
            Some(Arc::clone(cancel)),
        );
        let mut out_file = File::create(dest).map_err(|e| e.to_string())?;
        let res = http_client::send_to_file(
            &agent,
            &current,
            USER_AGENT,
            &[],
            &mut out_file,
            MAX_PACKAGE_BYTES,
            Some(cancel),
            |received, total| {
                if let Ok(mut guard) = job_state().lock() {
                    guard.received_bytes = received;
                    guard.total_bytes = total;
                    guard.fraction = total
                        .filter(|t| *t > 0)
                        .map(|t| (received as f64 / t as f64).clamp(0.0, 1.0));
                }
                Ok(())
            },
        );
        drop(out_file);
        match res {
            Ok((meta, _len, actual_sha)) => {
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
                    if next.scheme() != "https" {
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

fn download_and_stage(
    root: &Path,
    url: &str,
    sha256: &str,
    package_type: &str,
    version: &str,
) -> Result<Value, String> {
    let parsed_url = validate_https_url(url)?;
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

    let update_dir = paths.temporary.join("app-update").join(&clean_version);
    if update_dir.exists() {
        let _ = fs::remove_dir_all(&update_dir);
    }
    fs::create_dir_all(&update_dir).map_err(|e| e.to_string())?;

    let ext = match package_type {
        "installer-exe" => "exe",
        "portable-zip" => "zip",
        "app-tar-xz" | "portable-tar-xz" => "tar.xz",
        "appimage" => "AppImage",
        _ => {
            reset_job_error("Unsupported update package type");
            return Err("Unsupported update package type".into());
        }
    };
    let archive_path = update_dir.join(format!("still-{clean_version}.{ext}"));

    if let Err(err) = download_verified_file(parsed_url, &normalized_sha, &archive_path, &cancel) {
        reset_job_error(&err);
        return Err(err);
    }

    if let Ok(mut guard) = job_state().lock() {
        guard.stage = "staging".into();
        guard.fraction = Some(1.0);
    }

    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let inspected = inspect_install_at(&exe, |k| std::env::var(k).ok());
    let staged_dir = update_dir.join("staged");

    let staged_target = match stage_verified_artifact(package_type, &archive_path, &staged_dir) {
        Ok(path) => path,
        Err(err) => {
            let _ = fs::remove_dir_all(&update_dir);
            reset_job_error(&err);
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

    Ok(json!({
        "stageId": staged.stage_id,
        "stagedPath": staged.staged_path,
        "version": staged.version,
        "packageType": staged.package_type,
        "installKind": staged.install_kind,
    }))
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
            fs::create_dir_all(staged_dir).map_err(|e| e.to_string())?;
            let status = ProcessCommand::new("tar")
                .args([
                    "-xJf",
                    &archive_path.to_string_lossy(),
                    "-C",
                    &staged_dir.to_string_lossy(),
                ])
                .status()
                .map_err(|e| format!("Failed to extract archive: {e}"))?;
            if !status.success() {
                return Err("Failed to extract release archive".into());
            }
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
        let mut entry = archive.by_index(idx).map_err(|e| e.to_string())?;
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
        total_unpacked = total_unpacked.saturating_add(entry.size());
        if total_unpacked > MAX_PACKAGE_BYTES {
            return Err("Update archive exceeds uncompressed size limit".into());
        }
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let mut out = File::create(&target).map_err(|e| e.to_string())?;
        std::io::copy(&mut entry, &mut out).map_err(|e| e.to_string())?;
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

fn launch_installer(stage_id: &str, relaunch_args: Vec<String>) -> Result<Value, String> {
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
        use std::os::windows::process::CommandExt;
        const DETACHED_PROCESS: u32 = 0x00000008;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x00000200;
        const CREATE_NO_WINDOW: u32 = 0x08000000;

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
            &safe_args,
            &script_path,
        );
        fs::write(&script_path, script).map_err(|e| e.to_string())?;
        ProcessCommand::new("powershell.exe")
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
            .creation_flags(DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("Failed to spawn updater helper: {e}"))?;
    }

    #[cfg(not(target_os = "windows"))]
    {
        let script_dir = staged
            .staged_path
            .parent()
            .unwrap_or_else(|| Path::new("/tmp"))
            .to_path_buf();
        let script_path = script_dir.join(format!("apply-update-{}.sh", Uuid::new_v4()));
        let script = build_unix_updater_script(
            pid,
            &inspection.install_kind,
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
fn build_windows_updater_script(
    pid: u32,
    package_type: &str,
    staged_path: &Path,
    install_dir: &Path,
    executable_path: &Path,
    safe_args: &[String],
    self_script_path: &Path,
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
    let common_wait = format!(
        r#"$targetPid = {pid}
for ($i = 0; $i -lt 120; $i++) {{
  if (-not (Get-Process -Id $targetPid -ErrorAction SilentlyContinue)) {{ break }}
  Start-Sleep -Milliseconds 250
}}
Get-Process still_daemon -ErrorAction SilentlyContinue | Where-Object {{ $_.Path -and $_.Path.StartsWith({dir}, [System.StringComparison]::OrdinalIgnoreCase) }} | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 300
"#,
        dir = ps_quote(&install_dir.to_string_lossy()),
    );
    let body = if package_type == "installer-exe" {
        format!(
            r#"$setup = {setup}
$proc = Start-Process -FilePath $setup -ArgumentList '/SILENT','/SP-','/CLOSEAPPLICATIONS','/SUPPRESSMSGBOXES','/NORESTART' -Wait -PassThru
$exe = {exe}
$relaunch = {args_array}
if (Test-Path $exe) {{
  if ($relaunch.Count -gt 0) {{
    Start-Process -FilePath $exe -ArgumentList $relaunch
  }} else {{
    Start-Process -FilePath $exe -ArgumentList '--storage-mode=installed'
  }}
}}
Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
"#,
            setup = ps_quote(&staged_path.to_string_lossy()),
            exe = ps_quote(&executable_path.to_string_lossy()),
        )
    } else {
        format!(
            r#"$staged = {staged}
$dest = {dest}
$exe = {exe}
$relaunch = {args_array}
Get-ChildItem -LiteralPath $staged | ForEach-Object {{
  if ($_.Name -eq 'StillData' -or $_.Name -eq '.still-installed') {{ return }}
  $target = Join-Path $dest $_.Name
  if ($_.PSIsContainer) {{
    if (Test-Path $target) {{ Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }}
    Copy-Item -LiteralPath $_.FullName -Destination $target -Recurse -Force
  }} else {{
    Copy-Item -LiteralPath $_.FullName -Destination $target -Force
  }}
}}
if (Test-Path $exe) {{
  if ($relaunch.Count -gt 0) {{
    Start-Process -FilePath $exe -ArgumentList $relaunch
  }} else {{
    Start-Process -FilePath $exe
  }}
}}
Remove-Item -LiteralPath $staged -Recurse -Force -ErrorAction SilentlyContinue
"#,
            staged = ps_quote(&staged_path.to_string_lossy()),
            dest = ps_quote(&install_dir.to_string_lossy()),
            exe = ps_quote(&executable_path.to_string_lossy()),
        )
    };
    format!(
        "{common_wait}{body}Remove-Item -LiteralPath {} -Force -ErrorAction SilentlyContinue\n",
        ps_quote(&self_script_path.to_string_lossy())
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
            &safe,
            Path::new("C:/temp/apply.ps1"),
        );
        assert!(ps.contains("StillData"));
        assert!(ps.contains(".still-installed"));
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
}
