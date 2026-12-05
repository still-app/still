use crate::{DriverManifest, DriverOperation, Result, invalid, manifest::is_link};
use std::{
    collections::BTreeMap,
    io::Read,
    path::Path,
    process::{Command, Stdio},
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};
use wallpaper_core::private_storage::ensure_private_directory;

fn output(
    mut stream: impl Read + Send + 'static,
    limit: usize,
    send: mpsc::Sender<Result<Vec<u8>>>,
) {
    thread::spawn(move || {
        let mut bytes = Vec::new();
        let mut buffer = [0u8; 8192];
        let result = (|| -> Result<Vec<u8>> {
            loop {
                let count = stream.read(&mut buffer)?;
                if count == 0 {
                    return Ok(bytes);
                }
                if bytes.len() + count > limit {
                    return Err(invalid("Driver output exceeded its byte limit"));
                }
                bytes.extend_from_slice(&buffer[..count]);
            }
        })();
        let _ = send.send(result);
    });
}

pub(crate) const ALLOWED_ENV_KEYS: &[&str] = &[
    "PATH",
    "PATHEXT",
    "SystemRoot",
    "WINDIR",
    "ComSpec",
    "USER",
    "LOGNAME",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "DISPLAY",
    "WAYLAND_DISPLAY",
    "XAUTHORITY",
    "DBUS_SESSION_BUS_ADDRESS",
    "XDG_CURRENT_DESKTOP",
    "XDG_SESSION_DESKTOP",
    "XDG_SESSION_TYPE",
    "XDG_RUNTIME_DIR",
    "GDK_SCALE",
    "GDK_DPI_SCALE",
    "DESKTOP_SESSION",
    "GDMSESSION",
    "HYPRLAND_INSTANCE_SIGNATURE",
    "SWAYSOCK",
    "I3SOCK",
    "NIRI_SOCKET",
    "SCROLLSOCK",
    "RIVER_SOCKET",
    "E_IPC_SOCKET",
    "E_START",
    "FLATPAK_ID",
    "SNAP",
    "XDG_DATA_DIRS",
    "XDG_CONFIG_DIRS",
    "GSETTINGS_SCHEMA_DIR",
    "GSETTINGS_BACKEND",
    "DCONF_PROFILE",
    "KDE_FULL_SESSION",
    "KDE_SESSION_VERSION",
    "TDE_FULL_SESSION",
    "TDEHOME",
    "DCOPSERVER",
    "ICEAUTHORITY",
    "AWESOME_SOCK",
    "SWWW_SOCKET",
    "AWWW_SOCKET",
    "WPAPERD_SOCKET",
    "DMS_SOCKET",
    "QUICKSHELL_CONFIG_NAME",
    "NOCTALIA_CONFIG_DIR",
    "QT_QPA_PLATFORM",
];

pub(crate) fn is_allowed_env_key(key: &str) -> bool {
    #[cfg(windows)]
    {
        ALLOWED_ENV_KEYS
            .iter()
            .any(|allowed| allowed.eq_ignore_ascii_case(key))
    }
    #[cfg(not(windows))]
    {
        ALLOWED_ENV_KEYS.contains(&key)
    }
}

fn env_key_matches(existing: &std::ffi::OsStr, target: &str) -> bool {
    #[cfg(windows)]
    {
        existing
            .to_str()
            .is_some_and(|s| s.eq_ignore_ascii_case(target))
    }
    #[cfg(not(windows))]
    {
        existing == std::ffi::OsStr::new(target)
    }
}

fn remove_env_key(env: &mut BTreeMap<std::ffi::OsString, std::ffi::OsString>, key: &str) {
    let keys_to_remove: Vec<_> = env
        .keys()
        .filter(|existing| env_key_matches(existing, key))
        .cloned()
        .collect();
    for existing in keys_to_remove {
        env.remove(&existing);
    }
}

fn insert_env_key(
    env: &mut BTreeMap<std::ffi::OsString, std::ffi::OsString>,
    key: &str,
    value: std::ffi::OsString,
) {
    remove_env_key(env, key);
    env.insert(key.into(), value);
}

pub(crate) fn build_driver_env<I>(
    parent_env: I,
    api_version: u32,
    session_environment: bool,
    data: &Path,
) -> BTreeMap<std::ffi::OsString, std::ffi::OsString>
where
    I: IntoIterator<Item = (std::ffi::OsString, std::ffi::OsString)>,
{
    let parent: BTreeMap<std::ffi::OsString, std::ffi::OsString> = parent_env.into_iter().collect();
    let mut env: BTreeMap<std::ffi::OsString, std::ffi::OsString> = parent
        .iter()
        .filter(|(key, _)| key.to_str().is_some_and(is_allowed_env_key))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    insert_env_key(
        &mut env,
        "STILL_PLATFORM_DRIVER_API",
        api_version.to_string().into(),
    );
    insert_env_key(
        &mut env,
        "STILL_PLATFORM_DRIVER_DATA",
        data.as_os_str().to_owned(),
    );
    for (key, sub) in [
        ("HOME", "home"),
        ("USERPROFILE", "home"),
        ("XDG_CONFIG_HOME", "config"),
        ("XDG_CACHE_HOME", "cache"),
        ("XDG_DATA_HOME", "share"),
        ("TMPDIR", "tmp"),
        ("TMP", "tmp"),
        ("TEMP", "tmp"),
    ] {
        insert_env_key(&mut env, key, data.join(sub).into_os_string());
    }
    if session_environment {
        for key in [
            "HOME",
            "USERPROFILE",
            "APPDATA",
            "LOCALAPPDATA",
            "XDG_CONFIG_HOME",
            "XDG_CACHE_HOME",
            "XDG_DATA_HOME",
        ] {
            remove_env_key(&mut env, key);
            if let Some((_, value)) = parent.iter().find(|(k, _)| env_key_matches(k, key)) {
                env.insert(key.into(), value.clone());
            }
        }
    }
    env
}

fn ensure_driver_dir(path: &Path) -> Result<()> {
    match std::fs::symlink_metadata(path) {
        Ok(meta) if meta.is_dir() && !is_link(&meta) => Ok(()),
        _ => Ok(ensure_private_directory(path, true)?),
    }
}

pub(crate) fn run(
    manifest: &DriverManifest,
    root: &Path,
    operation: DriverOperation,
    values: &[(&str, &str)],
) -> Result<String> {
    let spec = manifest
        .commands
        .get(&operation)
        .ok_or_else(|| invalid(format!("Unsupported driver operation: {operation:?}")))?;
    let data = root.join("driver-data").join(&manifest.id);
    ensure_driver_dir(&root.join("driver-data"))?;
    ensure_driver_dir(&data)?;
    for sub in ["home", "tmp", "config", "cache", "share"] {
        ensure_driver_dir(&data.join(sub))?;
    }
    let env = build_driver_env(
        std::env::vars_os(),
        manifest.api_version,
        manifest.session_environment,
        &data,
    );
    let replacements: Vec<_> = values
        .iter()
        .map(|(key, value)| (format!("{{{key}}}"), *value))
        .collect();
    let args: Vec<_> = spec
        .arguments
        .iter()
        .map(|argument| {
            // Expand only the template: a brace sequence in a filename is data.
            let mut result = String::new();
            let mut rest = argument.as_str();
            while !rest.is_empty() {
                if let Some((marker, value)) = replacements
                    .iter()
                    .find(|(marker, _)| rest.starts_with(marker))
                {
                    result.push_str(value);
                    rest = &rest[marker.len()..];
                } else {
                    let next = rest.chars().next().unwrap();
                    result.push(next);
                    rest = &rest[next.len_utf8()..];
                }
            }
            result
        })
        .collect();
    let mut command = Command::new(manifest.executable_for(operation)?);
    command
        .args(args)
        .current_dir(&manifest.directory)
        .env_clear()
        .envs(env)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x08000000);
    }
    let mut child = command.spawn()?;
    let (stdout_tx, stdout_rx) = mpsc::channel();
    let (stderr_tx, stderr_rx) = mpsc::channel();
    output(child.stdout.take().unwrap(), 1024 * 1024, stdout_tx);
    output(child.stderr.take().unwrap(), 256 * 1024, stderr_tx);
    let deadline = Instant::now() + Duration::from_secs(spec.timeout_seconds);
    let mut stdout = None;
    let mut stderr = None;
    let mut status = None;
    let result = (|| -> Result<String> {
        loop {
            if stdout.is_none() {
                match stdout_rx.try_recv() {
                    Ok(result) => stdout = Some(result?),
                    Err(mpsc::TryRecvError::Disconnected) => {
                        return Err(invalid("Driver stdout reader ended unexpectedly"));
                    }
                    Err(mpsc::TryRecvError::Empty) => {}
                }
            }
            if stderr.is_none() {
                match stderr_rx.try_recv() {
                    Ok(result) => stderr = Some(result?),
                    Err(mpsc::TryRecvError::Disconnected) => {
                        return Err(invalid("Driver stderr reader ended unexpectedly"));
                    }
                    Err(mpsc::TryRecvError::Empty) => {}
                }
            }
            if status.is_none() {
                status = child.try_wait()?;
            }
            if let (Some(status), Some(stdout), Some(stderr)) = (&status, &stdout, &stderr) {
                if !status.success() {
                    return Err(invalid(format!(
                        "{operation:?} failed ({status}): {}",
                        String::from_utf8_lossy(stderr).trim()
                    )));
                }
                return String::from_utf8(stdout.clone())
                    .map_err(|_| invalid("Driver output is not UTF-8"));
            }
            if Instant::now() >= deadline {
                return Err(invalid(format!(
                    "{operation:?} timed out after {} seconds",
                    spec.timeout_seconds
                )));
            }
            thread::sleep(Duration::from_millis(5));
        }
    })();
    if result.is_err() {
        let _ = child.kill();
        let cleanup_deadline = Instant::now() + Duration::from_secs(2);
        while !matches!(child.try_wait(), Ok(Some(_))) && Instant::now() < cleanup_deadline {
            thread::sleep(Duration::from_millis(5));
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::OsString;

    #[test]
    fn env_allowlist_forwards_linux_session_and_compositor_vars_and_strips_secrets() {
        let required = [
            "DESKTOP_SESSION",
            "GDMSESSION",
            "HYPRLAND_INSTANCE_SIGNATURE",
            "SWAYSOCK",
            "I3SOCK",
            "NIRI_SOCKET",
            "SCROLLSOCK",
            "RIVER_SOCKET",
            "E_IPC_SOCKET",
            "E_START",
            "FLATPAK_ID",
            "SNAP",
            "XDG_DATA_DIRS",
            "XDG_CONFIG_DIRS",
            "GSETTINGS_SCHEMA_DIR",
            "GSETTINGS_BACKEND",
            "DCONF_PROFILE",
            "KDE_FULL_SESSION",
            "KDE_SESSION_VERSION",
            "TDE_FULL_SESSION",
            "TDEHOME",
            "DCOPSERVER",
            "ICEAUTHORITY",
            "AWESOME_SOCK",
            "SWWW_SOCKET",
            "AWWW_SOCKET",
            "WPAPERD_SOCKET",
            "DMS_SOCKET",
            "QUICKSHELL_CONFIG_NAME",
            "NOCTALIA_CONFIG_DIR",
            "QT_QPA_PLATFORM",
        ];
        let mut parent: Vec<(OsString, OsString)> = required
            .iter()
            .map(|k| (OsString::from(k), OsString::from(format!("val-{k}"))))
            .collect();
        parent.push((
            OsString::from("AWS_SECRET_ACCESS_KEY"),
            OsString::from("secret"),
        ));
        parent.push((OsString::from("SSH_AUTH_SOCK"), OsString::from("/tmp/ssh")));
        parent.push((OsString::from("HOME"), OsString::from("/home/alice")));

        let data = Path::new("/tmp/still-driver-test");
        let env = build_driver_env(parent.clone(), 2, false, data);
        for key in required {
            assert_eq!(
                env.get(std::ffi::OsStr::new(key)),
                Some(&OsString::from(format!("val-{key}"))),
                "expected allowlisted env var {key} to be preserved"
            );
        }
        assert!(!env.contains_key(std::ffi::OsStr::new("AWS_SECRET_ACCESS_KEY")));
        assert!(!env.contains_key(std::ffi::OsStr::new("SSH_AUTH_SOCK")));
        assert_eq!(
            env.get(std::ffi::OsStr::new("HOME")),
            Some(&data.join("home").into_os_string())
        );

        let session_env = build_driver_env(parent, 2, true, data);
        assert_eq!(
            session_env.get(std::ffi::OsStr::new("HOME")),
            Some(&OsString::from("/home/alice"))
        );
    }
}
