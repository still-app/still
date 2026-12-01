//! One profile identity, with classified storage for installed Linux applications.
//!
//! Resolution is read-only. Creating or migrating a profile is an explicit step
//! under its root lease; a failed portable write never selects a second profile.

use std::{
    collections::BTreeMap,
    env, fs,
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Write;
use thiserror::Error;

pub const LAYOUT_FILE: &str = ".still-storage.json";
pub const STORAGE_SCHEMA: u32 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StorageMode {
    Portable,
    Installed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum StorageClass {
    Config,
    Data,
    Cache,
    State,
    Runtime,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct StorageLayout {
    pub schema_version: u32,
    pub mode: StorageMode,
    pub root: PathBuf,
    pub config: PathBuf,
    pub data: PathBuf,
    pub cache: PathBuf,
    pub state: PathBuf,
    pub temporary: PathBuf,
    pub runtime: Option<PathBuf>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ResolveStorageRequest {
    pub mode: Option<StorageMode>,
    pub root: Option<PathBuf>,
    pub executable: Option<PathBuf>,
    pub operating_system: Option<String>,
    pub environment: Option<BTreeMap<String, String>>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StorageResolution {
    pub layout: StorageLayout,
    pub warnings: Vec<String>,
}

#[derive(Debug, Error)]
pub enum StorageLayoutError {
    #[error("could not resolve storage paths: {0}")]
    Resolve(String),
    #[error("Conflicting data roots: {preferred} and {legacy}: {reason}")]
    Conflict {
        preferred: PathBuf,
        legacy: PathBuf,
        reason: String,
    },
    #[error("invalid storage profile: {0}")]
    Invalid(String),
    #[error("storage I/O at {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
}

impl StorageLayout {
    pub fn portable(root: impl Into<PathBuf>) -> Self {
        let root = root.into();
        Self {
            schema_version: STORAGE_SCHEMA,
            mode: StorageMode::Portable,
            config: root.clone(),
            data: root.clone(),
            state: root.clone(),
            cache: root.join("cache"),
            temporary: root.join("temp"),
            runtime: None,
            root,
        }
    }

    pub fn directory(&self, class: StorageClass) -> Result<&Path, StorageLayoutError> {
        Ok(match class {
            StorageClass::Config => &self.config,
            StorageClass::Data => &self.data,
            StorageClass::Cache => &self.cache,
            StorageClass::State => &self.state,
            StorageClass::Runtime => self.runtime.as_deref().ok_or_else(|| {
                StorageLayoutError::Resolve(
                    "No private session runtime directory is available".into(),
                )
            })?,
        })
    }

    pub fn plugin_directory(
        &self,
        class: StorageClass,
        id: &str,
    ) -> Result<PathBuf, StorageLayoutError> {
        if id.is_empty()
            || id.len() > 160
            || !id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
            || matches!(id, "." | "..")
        {
            return Err(StorageLayoutError::Invalid(
                "Invalid plugin storage namespace".into(),
            ));
        }
        let namespace = match class {
            StorageClass::Config => "plugin-config",
            StorageClass::State => "plugin-state",
            _ => "plugin-data",
        };
        Ok(self.directory(class)?.join(namespace).join(id))
    }

    /// Existing profiles keep their layout regardless of a later environment.
    /// A portable manifest stores no absolute paths and survives moving its root.
    pub fn open(root: impl Into<PathBuf>) -> Result<Self, StorageLayoutError> {
        let root = root.into();
        let portable = |root: PathBuf| {
            let mut layout = Self::portable(root);
            layout.runtime = session_runtime(&layout.root, &env::vars().collect()).0;
            layout
        };
        let path = root.join(LAYOUT_FILE);
        let metadata = match fs::symlink_metadata(&path) {
            Ok(value) => value,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(portable(root));
            }
            Err(source) => return Err(StorageLayoutError::Io { path, source }),
        };
        if !metadata.is_file() || metadata.len() > 16 * 1024 {
            return Err(StorageLayoutError::Invalid(
                "Storage layout must be a regular file of at most 16 KiB".into(),
            ));
        }
        let bytes = fs::read(&path).map_err(|source| StorageLayoutError::Io {
            path: path.clone(),
            source,
        })?;
        let value: serde_json::Value = serde_json::from_slice(&bytes)
            .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?;
        if value.get("schemaVersion").and_then(|v| v.as_u64()) != Some(u64::from(STORAGE_SCHEMA)) {
            return Err(StorageLayoutError::Invalid(
                "Unsupported storage layout schema".into(),
            ));
        }
        if value.get("mode").and_then(|v| v.as_str()) == Some("portable") {
            if value.as_object().is_none_or(|object| object.len() != 2) {
                return Err(StorageLayoutError::Invalid(
                    "Portable layout must not pin absolute paths".into(),
                ));
            }
            return Ok(portable(root));
        }
        let layout: Self = serde_json::from_value(value)
            .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?;
        layout.validate()?;
        if !same_directory_or_path(&layout.root, &root) {
            return Err(StorageLayoutError::Invalid(
                "Installed layout belongs to another data root".into(),
            ));
        }
        let mut layout = layout;
        // Runtime is session-scoped, never pinned in an installed manifest.
        layout.runtime = session_runtime(&layout.root, &env::vars().collect()).0;
        Ok(layout)
    }

    /// Caller holds the data anchor's exclusive root lease. Bind each owned
    /// category before publishing the manifest, so two profiles cannot share
    /// mutable directories behind independent leases.
    pub fn prepare(&self) -> Result<(), StorageLayoutError> {
        self.validate()?;
        let target = self.root.join(LAYOUT_FILE);
        if !target.exists()
            && self.mode == StorageMode::Installed
            && crate::portable::contains_persistent_data(&self.root)
                .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?
        {
            return Err(StorageLayoutError::Invalid(
                "Existing unclassified data must be explicitly backed up and migrated before using installed storage".into()));
        }
        for directory in [
            &self.data,
            &self.config,
            &self.cache,
            &self.state,
            &self.temporary,
        ] {
            if self.mode == StorageMode::Installed
                && fs::symlink_metadata(directory)
                    .is_ok_and(|metadata| metadata.file_type().is_symlink())
            {
                return Err(StorageLayoutError::Invalid(
                    "Installed categories cannot be symbolic links".into(),
                ));
            }
            crate::private_storage::ensure_private_directory(directory, false).map_err(
                |source| StorageLayoutError::Io {
                    path: directory.clone(),
                    source,
                },
            )?;
        }
        // Detect physical aliases after new directories exist, before ownership
        // markers or a layout are published.
        self.validate()?;
        let anchor = self
            .root
            .canonicalize()
            .map_err(|source| StorageLayoutError::Io {
                path: self.root.clone(),
                source,
            })?;
        if self.mode == StorageMode::Installed {
            for directory in [&self.config, &self.cache, &self.state] {
                bind_directory(directory, &anchor)?;
            }
        }
        if let Some(runtime) = &self.runtime {
            // Reject a pre-existing alias at our own namespace boundary too.
            let namespace = runtime
                .parent()
                .ok_or_else(|| StorageLayoutError::Invalid("Invalid runtime namespace".into()))?;
            crate::private_storage::ensure_private_directory(namespace, true).map_err(
                |source| StorageLayoutError::Io {
                    path: namespace.to_owned(),
                    source,
                },
            )?;
            crate::private_storage::ensure_private_directory(runtime, true).map_err(|source| {
                StorageLayoutError::Io {
                    path: runtime.clone(),
                    source,
                }
            })?;
        }
        if target.exists() {
            let previous = Self::open(&self.root)?;
            if previous.mode != self.mode
                || previous.config != self.config
                || previous.data != self.data
                || previous.cache != self.cache
                || previous.state != self.state
            {
                return Err(StorageLayoutError::Invalid(
                    "Profile layout changed; use an explicit migration".into(),
                ));
            }
            return Ok(());
        }
        let value = if self.mode == StorageMode::Portable {
            serde_json::json!({"schemaVersion": STORAGE_SCHEMA, "mode":"portable"})
        } else {
            let mut value = serde_json::to_value(self)
                .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?;
            value["runtime"] = serde_json::Value::Null;
            value
        };
        write_new_private(
            &target,
            &serde_json::to_vec(&value)
                .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?,
        )
    }

    pub fn validate(&self) -> Result<(), StorageLayoutError> {
        if self.schema_version != STORAGE_SCHEMA || self.root != self.data {
            return Err(StorageLayoutError::Invalid(
                "Invalid profile data anchor".into(),
            ));
        }
        for path in [
            &self.root,
            &self.config,
            &self.data,
            &self.cache,
            &self.state,
            &self.temporary,
        ] {
            if !path.is_absolute() {
                return Err(StorageLayoutError::Invalid(
                    "Storage directories must be absolute".into(),
                ));
            }
        }
        if self
            .runtime
            .as_ref()
            .is_some_and(|path| !path.is_absolute())
        {
            return Err(StorageLayoutError::Invalid(
                "Runtime directory must be absolute".into(),
            ));
        }
        if self.mode == StorageMode::Portable {
            let expected = Self::portable(self.root.clone());
            if self.config != expected.config
                || self.data != expected.data
                || self.cache != expected.cache
                || self.state != expected.state
                || self.temporary != expected.temporary
            {
                return Err(StorageLayoutError::Invalid(
                    "Portable categories must remain inside their data root".into(),
                ));
            }
        } else if self.temporary != self.cache.join("temp") {
            return Err(StorageLayoutError::Invalid(
                "Installed temporary storage must belong to the cache category".into(),
            ));
        }
        if self.mode == StorageMode::Installed {
            let roots = [&self.data, &self.config, &self.cache, &self.state];
            for (index, left) in roots.iter().enumerate() {
                for right in roots.iter().skip(index + 1) {
                    if left.starts_with(right)
                        || right.starts_with(left)
                        || same_directory_or_path(left, right)
                    {
                        return Err(StorageLayoutError::Invalid(
                            "Installed storage categories must not overlap".into(),
                        ));
                    }
                }
            }
        }
        Ok(())
    }
}

pub fn resolve_storage(
    request: ResolveStorageRequest,
) -> Result<StorageResolution, StorageLayoutError> {
    let environment = request.environment.unwrap_or_else(|| env::vars().collect());
    let system = request
        .operating_system
        .as_deref()
        .unwrap_or(env::consts::OS);
    let mode = match request.mode {
        Some(mode) => mode,
        // An explicit profile anchor wins over environment defaults, including
        // autostart entries which reopen a pinned installed layout by its root.
        None if request.root.is_some() => StorageMode::Portable,
        None => match environment.get("STILL_STORAGE_MODE").map(String::as_str) {
            None | Some("") | Some("portable") => StorageMode::Portable,
            Some("installed") => StorageMode::Installed,
            Some(_) => {
                return Err(StorageLayoutError::Resolve(
                    "STILL_STORAGE_MODE must be portable or installed".into(),
                ));
            }
        },
    };
    let explicit = request.root.or_else(|| {
        environment
            .get("STILL_DATA_DIR")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    });
    if let Some(root) = explicit {
        if mode == StorageMode::Installed {
            return Err(StorageLayoutError::Resolve(
                "Choose either an installed profile or an explicit portable root".into(),
            ));
        }
        let root = if root.is_absolute() {
            root
        } else {
            env::current_dir()
                .map_err(|error| StorageLayoutError::Resolve(error.to_string()))?
                .join(root)
        };
        return Ok(StorageResolution {
            layout: {
                let mut layout = StorageLayout::open(root)?;
                layout.runtime = session_runtime(&layout.root, &environment).0;
                layout
            },
            warnings: vec![],
        });
    }
    if mode == StorageMode::Portable {
        let executable = match request.executable.clone() {
            Some(path) => path,
            None => env::current_exe()
                .map_err(|error| StorageLayoutError::Resolve(error.to_string()))?,
        };
        let root = super::portable::default_root(&executable, system == "macos")
            .map_err(root_selection_error)?;
        return Ok(StorageResolution {
            layout: {
                let mut layout = StorageLayout::open(root)?;
                layout.runtime = session_runtime(&layout.root, &environment).0;
                layout
            },
            warnings: vec![],
        });
    }
    if system != "linux" {
        return Err(StorageLayoutError::Resolve(
            "Installed XDG storage is available on Linux".into(),
        ));
    }
    let home = environment
        .get("HOME")
        .filter(|value| Path::new(value).is_absolute());
    let base = |key: &str, fallback: &str| -> Result<PathBuf, StorageLayoutError> {
        if let Some(value) = environment
            .get(key)
            .filter(|value| Path::new(value).is_absolute())
        {
            return Ok(Path::new(value).join("still"));
        }
        home.map(|home| Path::new(home).join(fallback).join("still"))
            .ok_or_else(|| {
                StorageLayoutError::Resolve(format!(
                    "{key} is not absolute and HOME is unavailable"
                ))
            })
    };
    let data = base("XDG_DATA_HOME", ".local/share")?;
    if data.join(LAYOUT_FILE).exists() {
        let mut layout = StorageLayout::open(&data)?;
        layout.runtime = session_runtime(&layout.root, &environment).0;
        if layout.mode != StorageMode::Installed {
            return Err(StorageLayoutError::Resolve(
                "This directory already contains a portable profile; migrate it explicitly".into(),
            ));
        }
        return Ok(StorageResolution {
            layout,
            warnings: vec![],
        });
    }
    // Selecting installed storage must not hide an existing portable library.
    let executable = match request.executable {
        Some(path) => path,
        None => {
            env::current_exe().map_err(|error| StorageLayoutError::Resolve(error.to_string()))?
        }
    };
    let portable =
        super::portable::default_root(&executable, false).map_err(root_selection_error)?;
    if super::portable::contains_persistent_data(&portable)
        .map_err(|error| StorageLayoutError::Resolve(error.to_string()))?
        && !same_directory_or_path(&portable, &data)
    {
        return Err(StorageLayoutError::Resolve(format!(
            "An existing portable profile is at {}; keep using that root or migrate its verified backup into installed storage",
            portable.display()
        )));
    }
    let config = base("XDG_CONFIG_HOME", ".config")?;
    let cache = base("XDG_CACHE_HOME", ".cache")?;
    let state = base("XDG_STATE_HOME", ".local/state")?;
    let (runtime, warnings) = session_runtime(&data, &environment);
    let layout = StorageLayout {
        schema_version: STORAGE_SCHEMA,
        mode,
        root: data.clone(),
        config,
        temporary: cache.join("temp"),
        data,
        cache,
        state,
        runtime,
    };
    layout.validate()?;
    Ok(StorageResolution { layout, warnings })
}

fn root_selection_error(error: crate::portable::PortablePathError) -> StorageLayoutError {
    match error {
        crate::portable::PortablePathError::ConflictingDataRoots { preferred, legacy } => {
            StorageLayoutError::Conflict {
                preferred,
                legacy,
                reason: "Choose the existing profile explicitly; no data was moved".into(),
            }
        }
        crate::portable::PortablePathError::RootSelection {
            preferred,
            legacy,
            reason,
        } => StorageLayoutError::Conflict {
            preferred,
            legacy,
            reason,
        },
        other => StorageLayoutError::Resolve(other.to_string()),
    }
}

fn same_directory_or_path(left: &Path, right: &Path) -> bool {
    match (left.canonicalize(), right.canonicalize()) {
        (Ok(left), Ok(right)) => left == right,
        _ => left == right,
    }
}

fn session_runtime(
    root: &Path,
    environment: &BTreeMap<String, String>,
) -> (Option<PathBuf>, Vec<String>) {
    let parent = environment
        .get("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute());
    let valid = parent.as_ref().is_some_and(|path| {
        let Ok(metadata) = fs::symlink_metadata(path) else {
            return false;
        };
        if !metadata.is_dir() {
            return false;
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            metadata.uid() == unsafe { libc::geteuid() } && metadata.mode() & 0o777 == 0o700
        }
        #[cfg(not(unix))]
        {
            false
        }
    });
    if !valid {
        return (None, vec!["A private XDG_RUNTIME_DIR is unavailable; session files are disabled, persistent data and root coordination remain available".into()]);
    }
    let identity = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    let digest = Sha256::digest(identity.to_string_lossy().as_bytes());
    let key: String = digest[..12]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    (parent.map(|path| path.join("still").join(key)), vec![])
}

fn bind_directory(directory: &Path, anchor: &Path) -> Result<(), StorageLayoutError> {
    let marker = directory.join(".still-profile.json");
    let document = serde_json::to_vec(&serde_json::json!({"schemaVersion":1,"dataRoot":anchor}))
        .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?;
    match fs::symlink_metadata(&marker) {
        Ok(metadata) if metadata.is_file() && metadata.len() < 16 * 1024 => {
            let bytes = fs::read(&marker).map_err(|source| StorageLayoutError::Io {
                path: marker.clone(),
                source,
            })?;
            let value: serde_json::Value = serde_json::from_slice(&bytes)
                .map_err(|error| StorageLayoutError::Invalid(error.to_string()))?;
            if value != serde_json::json!({"schemaVersion":1,"dataRoot":anchor}) {
                return Err(StorageLayoutError::Invalid(format!(
                    "{} belongs to another data profile",
                    directory.display()
                )));
            }
            Ok(())
        }
        Ok(_) => Err(StorageLayoutError::Invalid(
            "Invalid category ownership marker".into(),
        )),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            write_new_private(&marker, &document)
        }
        Err(source) => Err(StorageLayoutError::Io {
            path: marker,
            source,
        }),
    }
}

fn write_new_private(path: &Path, bytes: &[u8]) -> Result<(), StorageLayoutError> {
    let mut options = fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(path)
        .map_err(|source| StorageLayoutError::Io {
            path: path.into(),
            source,
        })?;
    file.write_all(bytes)
        .and_then(|_| file.sync_all())
        .map_err(|source| StorageLayoutError::Io {
            path: path.into(),
            source,
        })?;
    crate::private_storage::protect_private_file(path, false).map_err(|source| {
        StorageLayoutError::Io {
            path: path.into(),
            source,
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn request(home: &Path) -> ResolveStorageRequest {
        ResolveStorageRequest {
            mode: Some(StorageMode::Installed),
            root: None,
            executable: Some(home.join("bin/still")),
            operating_system: Some("linux".into()),
            environment: Some(BTreeMap::from([(
                "HOME".into(),
                home.to_string_lossy().into(),
            )])),
        }
    }
    #[test]
    fn installed_resolution_is_read_only_and_ignores_relative_xdg() {
        let dir = tempfile::tempdir().unwrap();
        let mut input = request(dir.path());
        input
            .environment
            .as_mut()
            .unwrap()
            .insert("XDG_CONFIG_HOME".into(), "relative".into());
        let layout = resolve_storage(input).unwrap().layout;
        assert_eq!(layout.config, dir.path().join(".config/still"));
        assert_eq!(layout.data, dir.path().join(".local/share/still"));
        assert_eq!(layout.cache, dir.path().join(".cache/still"));
        assert_eq!(layout.state, dir.path().join(".local/state/still"));
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }
    #[test]
    fn installed_manifest_pins_categories_and_prevents_unclassified_or_shared_data() {
        let dir = tempfile::tempdir().unwrap();
        let input = request(dir.path());
        let layout = resolve_storage(input.clone()).unwrap().layout;
        layout.prepare().unwrap();
        fs::write(layout.config.join("settings.json"), "settings").unwrap();
        let mut changed = input;
        changed.environment.as_mut().unwrap().insert(
            "XDG_CONFIG_HOME".into(),
            dir.path().join("new").to_string_lossy().into(),
        );
        assert_eq!(
            resolve_storage(changed).unwrap().layout.config,
            layout.config
        );
        let mut other = layout.clone();
        other.root = dir.path().join("other");
        other.data = other.root.clone();
        assert!(
            other
                .prepare()
                .unwrap_err()
                .to_string()
                .contains("another data profile")
        );
        let mut unclassified = layout;
        unclassified.root = dir.path().join("legacy");
        unclassified.data = unclassified.root.clone();
        fs::create_dir(&unclassified.data).unwrap();
        fs::write(unclassified.data.join("wallpaper.db"), "old").unwrap();
        assert!(
            unclassified
                .prepare()
                .unwrap_err()
                .to_string()
                .contains("explicitly")
        );
    }
    #[test]
    fn portable_moves_without_pinned_absolute_paths_and_conflicts_are_explicit() {
        let dir = tempfile::tempdir().unwrap();
        let original = StorageLayout::portable(dir.path().join("portable"));
        original.prepare().unwrap();
        fs::write(original.config.join("settings.json"), "keep").unwrap();
        let moved = dir.path().join("moved");
        fs::rename(&original.root, &moved).unwrap();
        assert_eq!(StorageLayout::open(&moved).unwrap().config, moved);
        let portable = dir.path().join("bin/StillData");
        fs::create_dir_all(&portable).unwrap();
        fs::write(portable.join("settings.json"), "keep").unwrap();
        assert!(
            resolve_storage(request(dir.path()))
                .unwrap_err()
                .to_string()
                .contains("existing portable")
        );
    }
    #[cfg(unix)]
    #[test]
    fn runtime_is_private_session_scoped_and_not_pinned() {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let dir = tempfile::tempdir().unwrap();
        let runtime = dir.path().join("runtime");
        fs::create_dir(&runtime).unwrap();
        fs::set_permissions(&runtime, fs::Permissions::from_mode(0o700)).unwrap();
        let mut input = request(dir.path());
        input
            .environment
            .as_mut()
            .unwrap()
            .insert("XDG_RUNTIME_DIR".into(), runtime.to_string_lossy().into());
        let layout = resolve_storage(input).unwrap().layout;
        assert!(!layout.runtime.as_ref().unwrap().exists());
        layout.prepare().unwrap();
        assert_eq!(
            fs::metadata(layout.runtime.unwrap())
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o700
        );
        let document: serde_json::Value =
            serde_json::from_slice(&fs::read(layout.root.join(LAYOUT_FILE)).unwrap()).unwrap();
        assert!(document["runtime"].is_null());
        let bad = dir.path().join("linked");
        symlink(&runtime, &bad).unwrap();
        assert!(
            session_runtime(
                &layout.root,
                &BTreeMap::from([("XDG_RUNTIME_DIR".into(), bad.to_string_lossy().into())])
            )
            .0
            .is_none()
        );
    }
}
