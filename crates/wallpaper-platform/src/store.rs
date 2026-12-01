use crate::{Result, invalid, manifest::regular};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
};
use wallpaper_core::private_storage::{ensure_private_directory, protect_private_file};

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Selection {
    Automatic,
    Manual(String),
    Disabled,
}

pub(crate) fn private_write(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(path)?;
    protect_private_file(path, false)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    Ok(())
}

pub(crate) fn read_json(path: &Path) -> Result<Option<Value>> {
    let meta = match regular(path) {
        Ok(meta) => meta,
        Err(crate::PlatformError::Io(e)) if e.kind() == std::io::ErrorKind::NotFound => {
            return Ok(None);
        }
        Err(e) => return Err(e),
    };
    if meta.len() > 1024 * 1024 {
        return Err(invalid(format!(
            "JSON file exceeds 1 MiB: {}",
            path.display()
        )));
    }
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(1024 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > 1024 * 1024 {
        return Err(invalid("JSON file exceeded its size limit"));
    }
    Ok(serde_json::from_slice(&bytes).ok())
}

fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(suffix);
    name.into()
}

pub(crate) fn atomic_write(path: &Path, value: &Value) -> Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| invalid("Missing storage directory"))?;
    ensure_private_directory(parent, true)?;
    if path.exists() {
        regular(path)?;
    }
    let temp = parent.join(format!(".driver-{}.tmp", uuid::Uuid::new_v4()));
    let backup = sibling(path, ".bak");
    private_write(&temp, &serde_json::to_vec(value)?)?;
    let mut moved = false;
    let result = (|| -> Result<()> {
        if backup.exists() {
            regular(&backup)?;
            fs::remove_file(&backup)?;
        }
        if path.exists() {
            fs::rename(path, &backup)?;
            moved = true;
        }
        if let Err(error) = fs::rename(&temp, path) {
            if moved {
                fs::rename(&backup, path)?;
            }
            return Err(error.into());
        }
        if moved {
            fs::remove_file(&backup)?;
        }
        Ok(())
    })();
    let _ = fs::remove_file(&temp);
    result
}

fn recover<T>(path: &Path, parse: impl Fn(&Value) -> Option<T>) -> Result<Option<T>> {
    if let Some(value) = read_json(path)?.as_ref().and_then(&parse) {
        return Ok(Some(value));
    }
    let backup = sibling(path, ".bak");
    let Some(value) = read_json(&backup)? else {
        return Ok(None);
    };
    let Some(parsed) = parse(&value) else {
        return Ok(None);
    };
    atomic_write(path, &value)?;
    Ok(Some(parsed))
}

pub(crate) fn trust(root: &Path) -> Result<BTreeMap<String, String>> {
    Ok(
        recover(&root.join("permissions/platform-drivers.json"), |value| {
            Some(
                value
                    .as_object()?
                    .iter()
                    .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_owned())))
                    .collect(),
            )
        })?
        .unwrap_or_default(),
    )
}
pub(crate) fn write_trust(root: &Path, trust: &BTreeMap<String, String>) -> Result<()> {
    atomic_write(
        &root.join("permissions/platform-drivers.json"),
        &serde_json::to_value(trust)?,
    )
}
pub(crate) fn selection(root: &Path) -> Result<Selection> {
    Ok(recover(
        &root.join("permissions/active-platform-driver.json"),
        |value| {
            let version = value.get("schemaVersion")?.as_u64()?;
            if ![1, 2].contains(&version) {
                return None;
            }
            let id = match value.get("activeDriverId") {
                None | Some(Value::Null) => None,
                Some(Value::String(id)) if !id.is_empty() => Some(id.clone()),
                _ => return None,
            };
            let mode = if version == 1 {
                if id.is_some() { "manual" } else { "automatic" }
            } else {
                value.get("mode")?.as_str()?
            };
            match mode {
                "automatic" => Some(Selection::Automatic),
                "disabled" => Some(Selection::Disabled),
                "manual" => id.map(Selection::Manual),
                _ => None,
            }
        },
    )?
    .unwrap_or(Selection::Automatic))
}
pub(crate) fn write_selection(root: &Path, selection: &Selection) -> Result<()> {
    let (mode, id) = match selection {
        Selection::Automatic => ("automatic", None),
        Selection::Disabled => ("disabled", None),
        Selection::Manual(id) => ("manual", Some(id)),
    };
    atomic_write(
        &root.join("permissions/active-platform-driver.json"),
        &json!({"schemaVersion":2,"mode":mode,"activeDriverId":id}),
    )
}
