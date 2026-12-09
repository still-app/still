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
pub enum Selection {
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
    let bytes_val: Value = serde_json::from_slice(&bytes)
        .map_err(|error| invalid(format!("Invalid JSON in {}: {error}", path.display())))?;
    Ok(Some(bytes_val))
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
    let primary_err = match read_json(path) {
        Ok(Some(value)) => {
            if let Some(parsed) = parse(&value) {
                return Ok(Some(parsed));
            }
            Some(invalid(format!("Invalid schema in {}", path.display())))
        }
        Ok(None) => None,
        Err(error) => Some(error),
    };
    let backup = sibling(path, ".bak");
    match read_json(&backup) {
        Ok(Some(value)) => {
            if let Some(parsed) = parse(&value) {
                atomic_write(path, &value)?;
                return Ok(Some(parsed));
            }
            Err(invalid(format!("Invalid schema in {}", backup.display())))
        }
        Ok(None) => match primary_err {
            Some(error) => Err(error),
            None => Ok(None),
        },
        Err(backup_err) => Err(primary_err.unwrap_or(backup_err)),
    }
}

fn permissions_config_dir(root: &Path) -> Result<PathBuf> {
    wallpaper_core::storage_layout::StorageLayout::open(root)
        .map(|layout| layout.config)
        .map_err(|error| invalid(error.to_string()))
}

fn parse_trust_map(value: &Value) -> Option<BTreeMap<String, String>> {
    Some(
        value
            .as_object()?
            .iter()
            .filter_map(|(k, v)| v.as_str().map(|s| (k.clone(), s.to_owned())))
            .collect(),
    )
}

fn parse_selection(value: &Value) -> Option<Selection> {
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
}

pub(crate) fn trust(root: &Path) -> Result<BTreeMap<String, String>> {
    let config_dir = permissions_config_dir(root)?;
    let primary_path = config_dir.join("permissions/platform-drivers.json");
    if config_dir == root || primary_path.exists() || sibling(&primary_path, ".bak").exists() {
        return Ok(recover(&primary_path, parse_trust_map)?.unwrap_or_default());
    }
    Ok(recover(
        &root.join("permissions/platform-drivers.json"),
        parse_trust_map,
    )?
    .unwrap_or_default())
}

pub(crate) fn write_trust(root: &Path, trust: &BTreeMap<String, String>) -> Result<()> {
    let config_dir = permissions_config_dir(root)?;
    atomic_write(
        &config_dir.join("permissions/platform-drivers.json"),
        &serde_json::to_value(trust)?,
    )
}

pub fn selection(root: &Path) -> Result<Selection> {
    let config_dir = permissions_config_dir(root)?;
    let primary_path = config_dir.join("permissions/active-platform-driver.json");
    if config_dir == root || primary_path.exists() || sibling(&primary_path, ".bak").exists() {
        return Ok(recover(&primary_path, parse_selection)?.unwrap_or(Selection::Automatic));
    }
    if let Some(selected) = recover(
        &root.join("permissions/active-platform-driver.json"),
        parse_selection,
    )? {
        return Ok(selected);
    }
    Ok(Selection::Automatic)
}

pub(crate) fn write_selection(root: &Path, selection: &Selection) -> Result<()> {
    let (mode, id) = match selection {
        Selection::Automatic => ("automatic", None),
        Selection::Disabled => ("disabled", None),
        Selection::Manual(id) => ("manual", Some(id)),
    };
    let config_dir = permissions_config_dir(root)?;
    atomic_write(
        &config_dir.join("permissions/active-platform-driver.json"),
        &json!({"schemaVersion":2,"mode":mode,"activeDriverId":id}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_core::storage_layout::{LAYOUT_FILE, STORAGE_SCHEMA, StorageLayout, StorageMode};

    #[test]
    fn trust_and_selection_read_installed_config_dir_and_fallback_to_portable() {
        let base = tempfile::tempdir().unwrap();
        let data_dir = base.path().join("data");
        let config_dir = base.path().join("config");
        let state_dir = base.path().join("state");
        let cache_dir = base.path().join("cache");
        let temp_dir = cache_dir.join("temp");
        for dir in [&data_dir, &config_dir, &state_dir, &cache_dir, &temp_dir] {
            fs::create_dir_all(dir).unwrap();
        }
        let layout = StorageLayout {
            schema_version: STORAGE_SCHEMA,
            mode: StorageMode::Installed,
            root: data_dir.clone(),
            config: config_dir.clone(),
            data: data_dir.clone(),
            cache: cache_dir,
            state: state_dir,
            temporary: temp_dir,
            runtime: None,
        };
        fs::write(
            data_dir.join(LAYOUT_FILE),
            serde_json::to_vec(&layout).unwrap(),
        )
        .unwrap();

        let mut expected_trust = BTreeMap::new();
        expected_trust.insert("org.still.platform.windows".to_owned(), "abc123".to_owned());
        write_trust(&data_dir, &expected_trust).unwrap();
        assert!(
            config_dir
                .join("permissions/platform-drivers.json")
                .is_file()
        );
        assert_eq!(trust(&data_dir).unwrap(), expected_trust);

        write_selection(
            &data_dir,
            &Selection::Manual("org.still.platform.windows".into()),
        )
        .unwrap();
        assert!(
            config_dir
                .join("permissions/active-platform-driver.json")
                .is_file()
        );
        assert_eq!(
            selection(&data_dir).unwrap(),
            Selection::Manual("org.still.platform.windows".into())
        );

        let portable_dir = tempfile::tempdir().unwrap();
        write_trust(portable_dir.path(), &expected_trust).unwrap();
        assert_eq!(trust(portable_dir.path()).unwrap(), expected_trust);
        assert_eq!(
            selection(portable_dir.path()).unwrap(),
            Selection::Automatic
        );

        // Revoking all drivers in installed mode writes `{}` to config_dir and must NOT
        // resurrect drivers from a legacy data_dir trust file.
        let legacy_dir = data_dir.join("permissions");
        fs::create_dir_all(&legacy_dir).unwrap();
        fs::write(
            legacy_dir.join("platform-drivers.json"),
            r#"{"org.still.platform.legacy":"deadbeef"}"#,
        )
        .unwrap();
        write_trust(&data_dir, &BTreeMap::new()).unwrap();
        assert!(trust(&data_dir).unwrap().is_empty());

        // Corrupt trust file with no backup propagates an explicit error instead of
        // silently resetting to empty defaults.
        fs::write(
            config_dir.join("permissions/platform-drivers.json"),
            "{broken",
        )
        .unwrap();
        assert!(trust(&data_dir).is_err());
    }
}
