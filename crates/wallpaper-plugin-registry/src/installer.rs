use std::{
    fs,
    path::{Path, PathBuf},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use serde::Serialize;
use wallpaper_plugin_sdk::SourcePlugin;

use crate::package::{
    MAX_I18N_BYTES, MAX_I18N_FILES, RegistryError, SourceDescriptor, parse_package_manifest,
    safe_module_path, safe_package_path, valid_i18n_filename, validate_plugin_id,
};
use crate::wasm::WasmSourcePlugin;

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct PluginInstallResult {
    pub descriptor: SourceDescriptor,
    pub updated: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct PluginUninstallResult {
    pub descriptor: SourceDescriptor,
}

/// Validates and installs a package using only the application's portable
/// plugin and temporary directories. Existing versions are replaced only
/// after the staged module has successfully executed its description command.
pub fn install_package(
    source: &Path,
    plugins_root: &Path,
    temporary_root: &Path,
) -> Result<PluginInstallResult, RegistryError> {
    install_package_with_config(source, plugins_root, temporary_root, |_| Ok(()))
}

/// Keeps the previous package until the caller has committed its configuration
/// changes. A failed migration restores the previous package as well.
pub fn install_package_with_config(
    source: &Path,
    plugins_root: &Path,
    temporary_root: &Path,
    migrate: impl FnOnce(&dyn SourcePlugin) -> Result<(), String>,
) -> Result<PluginInstallResult, RegistryError> {
    let source_plugin = WasmSourcePlugin::load(source)?;
    let id = source_plugin.descriptor.manifest.id.clone();
    fs::create_dir_all(plugins_root)?;
    fs::create_dir_all(temporary_root)?;

    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let staging = temporary_root.join(format!("plugin-stage-{}-{nonce}", std::process::id()));
    fs::create_dir(&staging)?;
    let staged_plugin = match (|| -> Result<_, RegistryError> {
        let package_manifest =
            parse_package_manifest(&fs::read_to_string(source.join("plugin.toml"))?)?;
        fs::copy(source.join("plugin.toml"), staging.join("plugin.toml"))?;
        let source_module = safe_module_path(source, &package_manifest.module)?;
        let staged_module = safe_module_path(&staging, &package_manifest.module)?;
        if let Some(parent) = staged_module.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::copy(source_module, staged_module)?;
        let source_logo = safe_package_path(source, &package_manifest.logo, "logo")?;
        let staged_logo = safe_package_path(&staging, &package_manifest.logo, "logo")?;
        if let Some(parent) = staged_logo.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::copy(source_logo, staged_logo)?;
        let readme = source.join("README.md");
        if readme.is_file() {
            fs::copy(readme, staging.join("README.md"))?;
        }
        let source_i18n = source.join("i18n");
        match fs::symlink_metadata(&source_i18n) {
            Ok(meta) => {
                if meta.file_type().is_symlink() || !meta.is_dir() {
                    return Err(RegistryError::InvalidPackage(
                        "i18n must be a regular directory inside the plugin package".into(),
                    ));
                }
                let mut entries = fs::read_dir(&source_i18n)?.collect::<Result<Vec<_>, _>>()?;
                entries.sort_by_key(|entry| entry.file_name());
                if entries.len() > MAX_I18N_FILES {
                    return Err(RegistryError::InvalidPackage(format!(
                        "i18n directory may contain at most {MAX_I18N_FILES} locale files"
                    )));
                }
                let staged_i18n = staging.join("i18n");
                fs::create_dir_all(&staged_i18n)?;
                for entry in entries {
                    let path = entry.path();
                    let entry_meta = fs::symlink_metadata(&path)?;
                    if entry_meta.file_type().is_symlink()
                        || !entry_meta.is_file()
                        || entry_meta.len() > MAX_I18N_BYTES
                    {
                        return Err(RegistryError::InvalidPackage(
                            "i18n entries must be compact regular JSON files".into(),
                        ));
                    }
                    let file_name = entry.file_name().to_string_lossy().into_owned();
                    if valid_i18n_filename(&file_name).is_none() {
                        return Err(RegistryError::InvalidPackage(format!(
                            "invalid i18n locale filename: {file_name}"
                        )));
                    }
                    fs::copy(&path, staged_i18n.join(file_name))?;
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(RegistryError::Io(error)),
        }
        WasmSourcePlugin::load(&staging)
    })() {
        Ok(plugin) => plugin,
        Err(error) => {
            let _ = fs::remove_dir_all(&staging);
            return Err(error);
        }
    };

    let existing_dir = find_optional_installed_package_dir(plugins_root, &id)?;
    let destination = plugins_root.join(&id);
    let updated = existing_dir.is_some();
    let backup = temporary_root.join(format!("plugin-backup-{}-{nonce}", std::process::id()));
    if let Some(prev_dir) = &existing_dir {
        fs::rename(prev_dir, &backup)?;
    }
    if let Err(source) = fs::rename(&staging, &destination) {
        if let Some(prev_dir) = &existing_dir {
            let _ = fs::rename(&backup, prev_dir);
        }
        let _ = fs::remove_dir_all(&staging);
        return Err(RegistryError::Io(source));
    }
    if let Err(reason) = migrate(&staged_plugin) {
        let rollback = fs::rename(&destination, &staging).and_then(|_| {
            if let Some(prev_dir) = &existing_dir {
                fs::rename(&backup, prev_dir)
            } else {
                Ok(())
            }
        });
        if let Err(error) = rollback {
            return Err(RegistryError::Configuration(format!(
                "{reason}; restoring the previous package failed: {error}"
            )));
        }
        let _ = fs::remove_dir_all(&staging);
        return Err(RegistryError::Configuration(reason));
    }
    if updated {
        remove_dir_with_windows_retry(&backup);
    }

    Ok(PluginInstallResult {
        descriptor: staged_plugin.descriptor,
        updated,
    })
}

/// Safely removes an optional installed package from `plugins_root`.
/// Built-in packages cannot be uninstalled.
pub fn uninstall_package(
    plugin_id: &str,
    plugins_root: &Path,
    temporary_root: &Path,
) -> Result<PluginUninstallResult, RegistryError> {
    uninstall_package_with_cleanup(plugin_id, plugins_root, temporary_root, |_| Ok(()))
}

/// Moves the package aside atomically before running `cleanup`. If `cleanup`
/// fails, the package directory is restored to its original path.
pub fn uninstall_package_with_cleanup(
    plugin_id: &str,
    plugins_root: &Path,
    temporary_root: &Path,
    cleanup: impl FnOnce(&SourceDescriptor) -> Result<(), String>,
) -> Result<PluginUninstallResult, RegistryError> {
    validate_plugin_id(plugin_id)?;
    fs::create_dir_all(plugins_root)?;
    fs::create_dir_all(temporary_root)?;

    let package_dir = find_installed_package_dir(plugins_root, plugin_id)?;
    let package_manifest =
        parse_package_manifest(&fs::read_to_string(package_dir.join("plugin.toml"))?)?;
    if package_manifest.builtin {
        return Err(RegistryError::InvalidPackage(
            "built-in plugins cannot be uninstalled".into(),
        ));
    }
    let loaded = WasmSourcePlugin::load(&package_dir)?;
    if loaded.descriptor.manifest.builtin {
        return Err(RegistryError::InvalidPackage(
            "built-in plugins cannot be uninstalled".into(),
        ));
    }
    if loaded.descriptor.manifest.id != plugin_id {
        return Err(RegistryError::InvalidPackage(
            "plugin identity changed during uninstall".into(),
        ));
    }

    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let backup = temporary_root.join(format!("plugin-uninstall-{}-{nonce}", std::process::id()));
    fs::rename(&package_dir, &backup)?;

    if let Err(reason) = cleanup(&loaded.descriptor) {
        if let Err(restore_error) = fs::rename(&backup, &package_dir) {
            return Err(RegistryError::Configuration(format!(
                "{reason}; restoring the uninstalled package failed: {restore_error}"
            )));
        }
        return Err(RegistryError::Configuration(reason));
    }

    remove_dir_with_windows_retry(&backup);
    Ok(PluginUninstallResult {
        descriptor: loaded.descriptor,
    })
}

fn find_optional_installed_package_dir(
    plugins_root: &Path,
    plugin_id: &str,
) -> Result<Option<PathBuf>, RegistryError> {
    let mut matches = Vec::new();
    let mut packages = fs::read_dir(plugins_root)?.collect::<Result<Vec<_>, _>>()?;
    packages.sort_by_key(|entry| entry.file_name());
    for entry in packages {
        if !entry.file_type()?.is_dir() {
            continue;
        }
        let package = entry.path();
        let Ok(source) = fs::read_to_string(package.join("plugin.toml")) else {
            continue;
        };
        let Ok(document) = toml::from_str::<toml::Value>(&source) else {
            continue;
        };
        if document.get("id").and_then(toml::Value::as_str) == Some(plugin_id) {
            matches.push(package);
        }
    }
    match matches.len() {
        0 => Ok(None),
        1 => Ok(matches.pop()),
        _ => Err(RegistryError::InvalidPackage(format!(
            "duplicate plugin id {plugin_id}"
        ))),
    }
}

fn find_installed_package_dir(
    plugins_root: &Path,
    plugin_id: &str,
) -> Result<PathBuf, RegistryError> {
    find_optional_installed_package_dir(plugins_root, plugin_id)?.ok_or_else(|| {
        RegistryError::InvalidPackage(format!("plugin is not installed: {plugin_id}"))
    })
}

fn remove_dir_with_windows_retry(path: &Path) {
    for attempt in 0..5u32 {
        match fs::remove_dir_all(path) {
            Ok(()) => return,
            Err(error) if cfg!(windows) && matches!(error.raw_os_error(), Some(32 | 33)) => {
                thread::sleep(Duration::from_millis(50 << attempt));
            }
            Err(_) => return,
        }
    }
    let _ = fs::remove_dir_all(path);
}
