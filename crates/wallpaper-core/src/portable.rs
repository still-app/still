use std::fs;
use std::path::{Path, PathBuf};

use serde::Serialize;
use thiserror::Error;

/// Classified profile paths sharing one data anchor and root lease.
///
/// By default that directory is `StillData/` next to the running executable. There
/// is deliberately no fallback to an operating-system profile directory: a
/// read-only application directory is an explicit startup error.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PortablePaths {
    pub root: PathBuf,
    pub database: PathBuf,
    pub source_cache: PathBuf,
    pub source_files: PathBuf,
    pub thumbnail_cache: PathBuf,
    pub favorites: PathBuf,
    pub plugins: PathBuf,
    pub logs: PathBuf,
    pub temporary: PathBuf,
    pub automation: PathBuf,
    pub layout: crate::storage_layout::StorageLayout,
}

impl PortablePaths {
    pub fn discover(root_override: Option<PathBuf>) -> Result<Self, PortablePathError> {
        let resolved =
            crate::storage_layout::resolve_storage(crate::storage_layout::ResolveStorageRequest {
                root: root_override,
                mode: None,
                executable: None,
                operating_system: None,
                environment: None,
            })?;
        Ok(Self::from_layout(resolved.layout))
    }

    /// Explicit portable layout, useful for new isolated profiles and tests.
    /// Production access to an existing root must use `open_root`.
    pub fn from_root(root: impl Into<PathBuf>) -> Self {
        Self::from_layout(crate::storage_layout::StorageLayout::portable(root))
    }

    pub fn open_root(root: impl Into<PathBuf>) -> Result<Self, PortablePathError> {
        Ok(Self::from_layout(
            crate::storage_layout::StorageLayout::open(root)?,
        ))
    }

    pub fn from_layout(layout: crate::storage_layout::StorageLayout) -> Self {
        Self {
            database: layout.data.join("wallpaper.db"),
            source_cache: layout.cache.join("sources"),
            source_files: layout.data.join("sources"),
            thumbnail_cache: layout.cache.join("thumbnails"),
            favorites: layout.data.join("favorites"),
            plugins: layout.data.join("plugins"),
            logs: layout.state.join("logs"),
            temporary: layout.temporary.clone(),
            automation: layout.config.join("automation.json"),
            root: layout.root.clone(),
            layout,
        }
    }

    pub fn ensure_layout(&self) -> Result<(), PortablePathError> {
        for directory in [
            &self.layout.config,
            &self.layout.data,
            &self.layout.cache,
            &self.layout.state,
        ] {
            crate::private_storage::ensure_private_directory(directory, false).map_err(
                |source| PortablePathError::CreateDirectory {
                    path: directory.clone(),
                    source,
                },
            )?;
        }
        crate::private_storage::ensure_private_directory(&self.root, false).map_err(|source| {
            PortablePathError::CreateDirectory {
                path: self.root.clone(),
                source,
            }
        })?;
        crate::private_storage::ensure_private_directory(&self.temporary, true).map_err(
            |source| PortablePathError::CreateDirectory {
                path: self.temporary.clone(),
                source,
            },
        )?;
        for directory in [
            &self.source_cache,
            &self.source_files,
            &self.thumbnail_cache,
            &self.favorites,
            &self.plugins,
            &self.logs,
        ] {
            fs::create_dir_all(directory).map_err(|source| PortablePathError::CreateDirectory {
                path: directory.clone(),
                source,
            })?;
        }
        Ok(())
    }

    pub fn contains(&self, path: &Path) -> bool {
        [
            &self.layout.config,
            &self.layout.data,
            &self.layout.cache,
            &self.layout.state,
            &self.temporary,
        ]
        .iter()
        .any(|directory| path.starts_with(directory))
    }
}

#[cfg(test)]
fn configured_root(explicit: Option<PathBuf>, environment: Option<PathBuf>) -> Option<PathBuf> {
    explicit.or_else(|| environment.filter(|path| !path.as_os_str().is_empty()))
}

pub(crate) fn default_root(executable: &Path, macos: bool) -> Result<PathBuf, PortablePathError> {
    let directory = executable
        .parent()
        .ok_or(PortablePathError::ExecutableHasNoParent)?;
    let parent = if macos
        && directory.file_name().is_some_and(|name| name == "MacOS")
        && directory
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|name| name == "Contents")
        && directory
            .parent()
            .and_then(Path::parent)
            .and_then(Path::file_name)
            .is_some_and(|name| name.to_string_lossy().ends_with(".app"))
    {
        directory
            .parent()
            .and_then(Path::parent)
            .and_then(Path::parent)
            .ok_or(PortablePathError::ExecutableHasNoParent)?
    } else {
        directory
    };
    let preferred = parent.join("StillData");
    let legacy = parent.join("data");
    let selection_error = |reason: String| PortablePathError::RootSelection {
        preferred: preferred.clone(),
        legacy: legacy.clone(),
        reason,
    };
    let preferred_selected = active_root_selected(&preferred).map_err(&selection_error)?;
    let legacy_selected = active_root_selected(&legacy).map_err(&selection_error)?;
    if preferred_selected && legacy_selected {
        return Err(selection_error(
            "both directories have an active-root.json selection".into(),
        ));
    }
    if preferred_selected {
        return Ok(preferred);
    }
    if legacy_selected {
        return Ok(legacy);
    }
    let preferred_has_data = contains_persistent_data(&preferred)?;
    let legacy_has_data = contains_persistent_data(&legacy)?;
    if preferred_has_data
        && legacy_has_data
        && fs::canonicalize(&preferred).map_err(|source| PortablePathError::InspectDirectory {
            path: preferred.clone(),
            source,
        })? != fs::canonicalize(&legacy).map_err(|source| {
            PortablePathError::InspectDirectory {
                path: legacy.clone(),
                source,
            }
        })?
    {
        return Err(PortablePathError::ConflictingDataRoots { preferred, legacy });
    }
    Ok(if legacy_has_data && !preferred_has_data {
        legacy
    } else {
        preferred
    })
}

fn active_root_selected(root: &Path) -> Result<bool, String> {
    let marker = root.join("active-root.json");
    let metadata = match fs::symlink_metadata(&marker) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error.to_string()),
    };
    if !metadata.is_file() || metadata.len() > 4096 {
        return Err("active-root.json must be a regular file of at most 4 KiB".into());
    }
    use std::io::Read;
    let mut input = Vec::new();
    fs::File::open(&marker)
        .map_err(|error| error.to_string())?
        .take(4097)
        .read_to_end(&mut input)
        .map_err(|error| error.to_string())?;
    if input.len() > 4096 {
        return Err("active-root.json exceeds 4 KiB".into());
    }
    let value: serde_json::Value = serde_json::from_slice(&input)
        .map_err(|_| "invalid active-root.json selection".to_owned())?;
    if value
        .get("schemaVersion")
        .and_then(serde_json::Value::as_u64)
        != Some(1)
    {
        return Err("invalid active-root.json schemaVersion".into());
    }
    let selected = value
        .get("selectedRoot")
        .and_then(serde_json::Value::as_str)
        .map(Path::new)
        .filter(|path| path.is_absolute())
        .ok_or("invalid active-root.json selectedRoot")?;
    if fs::canonicalize(selected).map_err(|error| error.to_string())?
        != fs::canonicalize(root).map_err(|error| error.to_string())?
    {
        return Err("active-root.json does not match its data directory".into());
    }
    Ok(true)
}

/// Strip the Windows verbatim `\\?\` prefix produced by `fs::canonicalize` when
/// the resulting standard path stays safely below Win32 MAX_PATH (248 chars).
pub fn clean_windows_path(path: PathBuf) -> PathBuf {
    #[cfg(windows)]
    {
        if let Some(raw) = path.to_str() {
            if let Some(unc) = raw.strip_prefix(r"\\?\UNC\") {
                let normalized = format!(r"\\{unc}");
                if normalized.len() < 248 {
                    return PathBuf::from(normalized);
                }
            } else if let Some(stripped) = raw.strip_prefix(r"\\?\")
                && stripped.len() < 248
            {
                return PathBuf::from(stripped);
            }
        }
    }
    path
}

pub(crate) fn contains_persistent_data(root: &Path) -> Result<bool, PortablePathError> {
    for marker in [
        "wallpaper.db",
        "wallpaper.db-wal",
        "state.json",
        "state.json.bak",
        "settings.json",
        "settings.json.bak",
        "automation.json",
        "automation.json.bak",
        "library",
        "sources",
        "favorites",
        "plugins",
        "drivers",
        "driver-data",
        "permissions",
        "sync",
        "backups",
        "exports",
        "models",
        "runtimes",
        "plugin-data",
        "plugin-config",
        "plugin-state",
    ] {
        if contains_file(&root.join(marker))? {
            return Ok(true);
        }
    }
    Ok(false)
}

fn contains_file(path: &Path) -> Result<bool, PortablePathError> {
    let inspect = |source| PortablePathError::InspectDirectory {
        path: path.to_owned(),
        source,
    };
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(inspect(error)),
    };
    if !metadata.is_dir() {
        return Ok(true);
    }
    for entry in fs::read_dir(path).map_err(inspect)? {
        if contains_file(&entry.map_err(inspect)?.path())? {
            return Ok(true);
        }
    }
    Ok(false)
}

#[derive(Debug, Error)]
pub enum PortablePathError {
    #[error(transparent)]
    StorageLayout(#[from] crate::storage_layout::StorageLayoutError),
    #[error("could not determine the executable path: {0}")]
    ExecutablePath(std::io::Error),
    #[error("the executable path has no parent directory")]
    ExecutableHasNoParent,
    #[error("could not determine the current directory: {0}")]
    CurrentDirectory(std::io::Error),
    #[error("could not inspect data directory {path}: {source}")]
    InspectDirectory {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error(
        "two Still data directories contain persistent data: {preferred} and {legacy}; choose one with STILL_DATA_DIR or --portable-root; no data was moved"
    )]
    ConflictingDataRoots { preferred: PathBuf, legacy: PathBuf },
    #[error(
        "could not select between Still data directories {preferred} and {legacy}: {reason}; choose one with STILL_DATA_DIR or --portable-root; no data was moved"
    )]
    RootSelection {
        preferred: PathBuf,
        legacy: PathBuf,
        reason: String,
    },
    #[error("could not create portable directory {path}: {source}")]
    CreateDirectory {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
}

#[cfg(test)]
mod tests {
    use tempfile::tempdir;

    use super::*;

    fn write_selection(root: &Path) {
        fs::create_dir_all(root).unwrap();
        fs::write(root.join("active-root.json"), serde_json::to_vec(&serde_json::json!({"schemaVersion":1, "selectedRoot": fs::canonicalize(root).unwrap()})).unwrap()).unwrap();
    }

    #[test]
    fn a_unique_valid_selection_resolves_populated_roots() {
        let directory = tempdir().unwrap();
        let preferred = directory.path().join("StillData");
        let legacy = directory.path().join("data");
        fs::create_dir_all(&preferred).unwrap();
        fs::create_dir_all(&legacy).unwrap();
        fs::write(preferred.join("state.json"), "desktop").unwrap();
        fs::write(legacy.join("wallpaper.db"), "legacy").unwrap();
        write_selection(&legacy);
        assert_eq!(
            default_root(&directory.path().join("wallpaper"), false).unwrap(),
            legacy
        );
        assert_eq!(
            fs::read_to_string(preferred.join("state.json")).unwrap(),
            "desktop"
        );
    }

    #[test]
    fn damaged_or_duplicate_markers_do_not_silently_choose_a_root() {
        let directory = tempdir().unwrap();
        let preferred = directory.path().join("StillData");
        let legacy = directory.path().join("data");
        fs::create_dir_all(&preferred).unwrap();
        let executable = directory.path().join("wallpaper");
        for document in [
            "{broken",
            r#"{"schemaVersion":1,"selectedRoot":"relative"}"#,
            r#"{"schemaVersion":2,"selectedRoot":"/wrong"}"#,
        ] {
            fs::write(preferred.join("active-root.json"), document).unwrap();
            assert!(matches!(
                default_root(&executable, false),
                Err(PortablePathError::RootSelection { .. })
            ));
        }
        write_selection(&preferred);
        write_selection(&legacy);
        assert!(matches!(
            default_root(&executable, false),
            Err(PortablePathError::RootSelection { .. })
        ));
    }

    #[test]
    fn default_discovery_is_read_only_and_uses_still_data() {
        let directory = tempdir().unwrap();
        assert_eq!(
            default_root(&directory.path().join("wallpaper"), false).unwrap(),
            directory.path().join("StillData")
        );
        assert_eq!(fs::read_dir(directory.path()).unwrap().count(), 0);
    }

    #[test]
    fn explicit_override_wins_and_empty_environment_is_ignored() {
        assert_eq!(
            configured_root(Some("chosen".into()), Some("environment".into())),
            Some("chosen".into())
        );
        assert_eq!(
            configured_root(None, Some("environment".into())),
            Some("environment".into())
        );
        assert_eq!(configured_root(None, Some("".into())), None);
    }

    #[test]
    fn empty_cli_layout_does_not_switch_an_existing_desktop_root() {
        let directory = tempdir().unwrap();
        let executable = directory.path().join("wallpaper");
        let preferred = directory.path().join("StillData");
        fs::create_dir_all(&preferred).unwrap();
        fs::write(preferred.join("state.json"), "desktop state").unwrap();
        PortablePaths::from_root(directory.path().join("data"))
            .ensure_layout()
            .unwrap();
        assert_eq!(default_root(&executable, false).unwrap(), preferred);
        assert_eq!(
            fs::read_to_string(preferred.join("state.json")).unwrap(),
            "desktop state"
        );
    }

    #[test]
    fn unique_legacy_persistent_files_are_retained_but_empty_layouts_are_not() {
        let directory = tempdir().unwrap();
        let executable = directory.path().join("wallpaper");
        let legacy = PortablePaths::from_root(directory.path().join("data"));
        legacy.ensure_layout().unwrap();
        fs::write(legacy.root.join("unrelated.txt"), "not Still data").unwrap();
        assert_eq!(
            default_root(&executable, false).unwrap(),
            directory.path().join("StillData")
        );
        fs::write(legacy.database, "database").unwrap();
        fs::create_dir_all(directory.path().join("StillData/library/items")).unwrap();
        assert_eq!(default_root(&executable, false).unwrap(), legacy.root);
    }

    #[test]
    fn recovery_only_and_nested_plugin_files_preserve_legacy_data() {
        let directory = tempdir().unwrap();
        let executable = directory.path().join("wallpaper");
        let legacy = directory.path().join("data");
        fs::create_dir_all(legacy.join("plugins/example")).unwrap();
        fs::write(legacy.join("plugins/example/plugin.toml"), "plugin").unwrap();
        assert_eq!(default_root(&executable, false).unwrap(), legacy);
        fs::remove_file(legacy.join("plugins/example/plugin.toml")).unwrap();
        fs::write(legacy.join("settings.json.bak"), "recovery").unwrap();
        assert_eq!(default_root(&executable, false).unwrap(), legacy);
    }

    #[test]
    fn populated_roots_conflict_without_moving_or_deleting_data() {
        let directory = tempdir().unwrap();
        let preferred = directory.path().join("StillData");
        let legacy = directory.path().join("data");
        fs::create_dir_all(&preferred).unwrap();
        fs::create_dir_all(&legacy).unwrap();
        fs::write(preferred.join("state.json"), "desktop").unwrap();
        fs::write(legacy.join("wallpaper.db"), "legacy").unwrap();
        let error = default_root(&directory.path().join("wallpaper"), false)
            .unwrap_err()
            .to_string();
        for fragment in [
            preferred.to_string_lossy().as_ref(),
            legacy.to_string_lossy().as_ref(),
            "STILL_DATA_DIR",
            "--portable-root",
        ] {
            assert!(error.contains(fragment));
        }
        assert_eq!(
            fs::read_to_string(preferred.join("state.json")).unwrap(),
            "desktop"
        );
        assert_eq!(
            fs::read_to_string(legacy.join("wallpaper.db")).unwrap(),
            "legacy"
        );
    }

    #[test]
    fn macos_data_lives_beside_the_bundle() {
        let directory = tempdir().unwrap();
        assert_eq!(
            default_root(
                &directory.path().join("Still.app/Contents/MacOS/wallpaper"),
                true
            )
            .unwrap(),
            directory.path().join("StillData")
        );
    }

    #[test]
    fn creates_every_owned_path_below_one_root() {
        let directory = tempdir().unwrap();
        let paths = PortablePaths::from_root(directory.path().join("portable"));
        paths.ensure_layout().unwrap();

        for path in [
            &paths.database,
            &paths.source_cache,
            &paths.source_files,
            &paths.thumbnail_cache,
            &paths.favorites,
            &paths.plugins,
            &paths.logs,
            &paths.temporary,
        ] {
            assert!(paths.contains(path));
        }
        assert!(paths.plugins.is_dir());
        assert!(paths.logs.is_dir());
        assert!(!paths.database.exists());
    }
}
