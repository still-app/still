use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
    sync::Arc,
};

use serde::Serialize;
use wallpaper_plugin_sdk::SourcePlugin;

mod installer;
mod package;
mod validation;
mod wasm;

#[cfg(test)]
mod tests;

pub use installer::{
    PluginInstallResult, PluginUninstallResult, install_package, install_package_with_config,
    uninstall_package, uninstall_package_with_cleanup,
};
pub use package::{
    PluginFieldTranslation, PluginLocaleBundle, PluginLocaleMetadata, PluginPackageManifest,
    RegistryError, SourceDescriptor, package_manifest_id,
};

/// Clears compiled Wasm modules, descriptions, logos, and locale caches to
/// release memory when the desktop UI hides to tray or becomes idle.
pub fn trim_caches() {
    wasm::trim_wasm_caches();
    package::trim_package_caches();
}

use wasm::{DiskDescriptorCache, WasmSourcePlugin};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PluginLoadIssue {
    pub package: PathBuf,
    pub error: String,
}

/// Registry of packages installed under the application's portable `plugins/`
/// directory. Source implementations are never linked into the application.
pub struct PluginRegistry {
    root: PathBuf,
    plugins: BTreeMap<String, Arc<WasmSourcePlugin>>,
    issues: Vec<PluginLoadIssue>,
}

impl PluginRegistry {
    /// Loads only the requested plugin, without describing or compiling other
    /// installed modules. Directory names do not determine plugin identity.
    ///
    /// Unknown IDs yield an empty registry. A matching but invalid package, or
    /// multiple manifests claiming the ID, is an error. Unreadable/malformed
    /// manifests whose identity cannot be established are reported as issues.
    pub fn discover_selected(
        root: impl Into<PathBuf>,
        plugin_id: &str,
    ) -> Result<Self, RegistryError> {
        let root = root.into();
        fs::create_dir_all(&root)?;
        let mut issues = Vec::new();
        let mut matches = Vec::new();
        let mut packages = fs::read_dir(&root)?.collect::<Result<Vec<_>, _>>()?;
        packages.sort_by_key(|entry| entry.file_name());
        for entry in packages {
            if !entry.file_type()?.is_dir() {
                continue;
            }
            let package = entry.path();
            // Read just the identity here: incomplete matching manifests must
            // still be selected and rejected by the full package validator.
            let document = fs::read_to_string(package.join("plugin.toml"))
                .map_err(RegistryError::from)
                .and_then(|source| {
                    toml::from_str::<toml::Value>(&source).map_err(RegistryError::from)
                });
            match document {
                Ok(document)
                    if document.get("id").and_then(toml::Value::as_str) == Some(plugin_id) =>
                {
                    matches.push(package);
                }
                Ok(_) => {}
                Err(error) => issues.push(PluginLoadIssue {
                    package,
                    error: error.to_string(),
                }),
            }
        }
        if matches.len() > 1 {
            return Err(RegistryError::InvalidPackage(format!(
                "duplicate plugin id {plugin_id}"
            )));
        }
        let mut plugins = BTreeMap::new();
        if let Some(package) = matches.pop() {
            let mut disk_cache = DiskDescriptorCache::load(&root);
            let (plugin, cache_miss) =
                WasmSourcePlugin::load_with_cache(&package, Some(&disk_cache.entries))?;
            if plugin.descriptor.manifest.id != plugin_id {
                return Err(RegistryError::InvalidPackage(
                    "plugin identity changed during discovery".into(),
                ));
            }
            if cache_miss {
                disk_cache.entries.insert(
                    plugin.module_sha256_hex().to_owned(),
                    plugin.raw_description.clone(),
                );
                disk_cache.save(&root);
            }
            plugins.insert(plugin_id.to_owned(), Arc::new(plugin));
        }
        Ok(Self {
            root,
            plugins,
            issues,
        })
    }

    pub fn discover(root: impl Into<PathBuf>) -> Result<Self, RegistryError> {
        let root = root.into();
        fs::create_dir_all(&root)?;
        let mut disk_cache = DiskDescriptorCache::load(&root);
        let mut active_entries = BTreeMap::new();
        let mut any_miss = false;
        let mut plugins = BTreeMap::new();
        let mut issues = Vec::new();

        let mut packages = fs::read_dir(&root)?.collect::<Result<Vec<_>, _>>()?;
        packages.sort_by_key(|entry| entry.file_name());
        for entry in packages {
            let package = entry.path();
            if !entry.file_type()?.is_dir() {
                continue;
            }
            match WasmSourcePlugin::load_with_cache(&package, Some(&disk_cache.entries)) {
                Ok((plugin, cache_miss)) => {
                    any_miss |= cache_miss;
                    let id = plugin.descriptor.manifest.id.clone();
                    let sha = plugin.module_sha256_hex().to_owned();
                    let raw_description = plugin.raw_description.clone();
                    if plugins.insert(id.clone(), Arc::new(plugin)).is_some() {
                        issues.push(PluginLoadIssue {
                            package,
                            error: format!("duplicate plugin id {id}"),
                        });
                    } else {
                        active_entries.insert(sha, raw_description);
                    }
                }
                Err(error) => issues.push(PluginLoadIssue {
                    package,
                    error: error.to_string(),
                }),
            }
        }
        if any_miss
            || disk_cache.entries.len() != active_entries.len()
            || !disk_cache.entries.keys().eq(active_entries.keys())
        {
            disk_cache.entries = active_entries;
            disk_cache.save(&root);
        }

        Ok(Self {
            root,
            plugins,
            issues,
        })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn descriptors(&self) -> Vec<SourceDescriptor> {
        self.plugins
            .values()
            .map(|plugin| plugin.descriptor.clone())
            .collect()
    }

    pub fn find(&self, id: &str) -> Option<Arc<dyn SourcePlugin>> {
        self.plugins
            .get(id)
            .cloned()
            .map(|plugin| plugin as Arc<dyn SourcePlugin>)
    }

    pub fn issues(&self) -> &[PluginLoadIssue] {
        &self.issues
    }
}
