#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod service;
#[cfg(windows)]
mod windows_daemon;

use std::path::PathBuf;

use wallpaper_core::PortablePaths;
use wallpaper_core::storage_layout::{ResolveStorageRequest, StorageMode, resolve_storage};
use wallpaper_storage::RuleEvent;

use crate::service::DaemonService;

struct CliOptions {
    root: Option<PathBuf>,
    mode: Option<StorageMode>,
    chinese: Option<bool>,
    check_once: bool,
}

fn parse_args() -> Result<CliOptions, String> {
    let mut root = None;
    let mut mode = None;
    let mut chinese = None;
    let mut check_once = false;

    let mut args = std::env::args_os().skip(1);
    while let Some(arg) = args.next() {
        let text = arg.to_string_lossy();
        if text == "--portable-root" {
            let value = args
                .next()
                .ok_or_else(|| "--portable-root requires a path".to_string())?;
            root = Some(PathBuf::from(value));
        } else if let Some(value) = text.strip_prefix("--portable-root=") {
            root = Some(PathBuf::from(value));
        } else if text == "--storage-mode" {
            let value = args
                .next()
                .ok_or_else(|| "--storage-mode requires portable or installed".to_string())?;
            mode = Some(parse_mode(&value.to_string_lossy())?);
        } else if let Some(value) = text.strip_prefix("--storage-mode=") {
            mode = Some(parse_mode(value)?);
        } else if text == "--locale" {
            let value = args
                .next()
                .ok_or_else(|| "--locale requires a language tag".to_string())?;
            let lang = value.to_string_lossy();
            chinese = Some(lang.starts_with("zh"));
        } else if let Some(value) = text.strip_prefix("--locale=") {
            chinese = Some(value.starts_with("zh"));
        } else if text == "--check-once" {
            check_once = true;
        }
    }

    Ok(CliOptions {
        root,
        mode,
        chinese,
        check_once,
    })
}

fn parse_mode(value: &str) -> Result<StorageMode, String> {
    match value {
        "portable" => Ok(StorageMode::Portable),
        "installed" => Ok(StorageMode::Installed),
        _ => Err(format!("Unsupported storage mode: {value}")),
    }
}

fn resolve_paths(options: &CliOptions) -> Result<PortablePaths, String> {
    let resolution = resolve_storage(ResolveStorageRequest {
        mode: options.mode,
        root: options.root.clone(),
        executable: None,
        operating_system: None,
        environment: None,
    })
    .map_err(|error| error.to_string())?;
    Ok(PortablePaths::from_layout(resolution.layout))
}

#[cfg(not(windows))]
fn run_headless(paths: PortablePaths) -> Result<(), String> {
    let service = DaemonService::new(paths.clone());
    loop {
        let next = match service.run_event(RuleEvent::Timer, false) {
            Ok(outcome) => outcome.next_check_seconds,
            Err(err) => {
                service::log_daemon_error(&paths, "headless_timer", &err);
                60
            }
        };
        std::thread::sleep(std::time::Duration::from_secs(next.clamp(1, 3600)));
    }
}

fn main() {
    #[cfg(windows)]
    wallpaper_platform::windows_native::enable_per_monitor_dpi_awareness();

    let Ok(options) = parse_args() else {
        std::process::exit(2);
    };
    let Ok(paths) = resolve_paths(&options) else {
        std::process::exit(1);
    };
    if options.check_once {
        let service = DaemonService::new(paths.clone());
        if let Err(err) = service.run_event(RuleEvent::Timer, false) {
            service::log_daemon_error(&paths, "check_once", &err);
            std::process::exit(1);
        }
        return;
    }

    #[cfg(windows)]
    {
        if let Err(err) = windows_daemon::run(paths.clone(), options.chinese) {
            service::log_daemon_error(&paths, "windows_daemon", &err);
            std::process::exit(1);
        }
    }

    #[cfg(not(windows))]
    {
        let _ = options.chinese;
        if run_headless(paths).is_err() {
            std::process::exit(1);
        }
    }
}
