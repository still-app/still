use std::{
    collections::{BTreeMap, HashMap},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, OnceLock, RwLock},
    time::UNIX_EPOCH,
};

use base64::Engine as _;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;
use wallpaper_plugin_sdk::{
    AuthorizationDescriptor, ConfigSchema, ConfigUiSchema, ContentPolicyDescription,
    ImageProcessorDescription, PLUGIN_API_VERSION, PluginManifest, SourceCapabilities,
    TextProcessorDescription, UiExtension, WidgetDescription, supports_plugin_api,
};

const MAX_MODULE_BYTES: u64 = 16 * 1024 * 1024;
const MAX_LOGO_BYTES: u64 = 256 * 1024;
const MAX_LOGO_CACHE_ENTRIES: usize = 32;
const MAX_I18N_CACHE_ENTRIES: usize = 32;
pub(crate) const MAX_I18N_BYTES: u64 = 64 * 1024;
pub(crate) const MAX_I18N_FILES: usize = 32;

static LOGO_DATA_URL_CACHE: OnceLock<RwLock<HashMap<[u8; 32], String>>> = OnceLock::new();

fn logo_data_url_cache() -> &'static RwLock<HashMap<[u8; 32], String>> {
    LOGO_DATA_URL_CACHE.get_or_init(|| RwLock::new(HashMap::new()))
}

type I18nFileStamp = (String, u64, u128);
type CachedI18nEntry = (Vec<I18nFileStamp>, BTreeMap<String, PluginLocaleBundle>);

static I18N_PACKAGE_CACHE: OnceLock<RwLock<HashMap<PathBuf, CachedI18nEntry>>> = OnceLock::new();

fn i18n_package_cache() -> &'static RwLock<HashMap<PathBuf, CachedI18nEntry>> {
    I18N_PACKAGE_CACHE.get_or_init(|| RwLock::new(HashMap::new()))
}

pub(crate) fn trim_package_caches() {
    if let Ok(mut guard) = logo_data_url_cache().write() {
        guard.clear();
    }
    if let Ok(mut guard) = i18n_package_cache().write() {
        guard.clear();
    }
}

#[cfg(test)]
pub(crate) fn clear_logo_cache() {
    if let Ok(mut guard) = logo_data_url_cache().write() {
        guard.clear();
    }
}

#[cfg(test)]
pub(crate) fn clear_i18n_cache() {
    if let Ok(mut guard) = i18n_package_cache().write() {
        guard.clear();
    }
}

pub(crate) fn sha256_hex(digest: &[u8; 32]) -> String {
    digest.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginFieldTranslation {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub options: BTreeMap<String, String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginLocaleBundle {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub fields: BTreeMap<String, PluginFieldTranslation>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub strings: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct SourceDescriptor {
    pub widget: Option<WidgetDescription>,
    pub ui: Option<UiExtension>,
    pub text_processor: Option<TextProcessorDescription>,
    pub setup_guide: Option<wallpaper_plugin_sdk::SourceSetupGuide>,
    pub content_policy: Option<ContentPolicyDescription>,
    pub image_processor: Option<ImageProcessorDescription>,
    pub manifest: PluginManifest,
    pub capabilities: SourceCapabilities,
    pub config_schema: ConfigSchema,
    pub config_ui_schema: ConfigUiSchema,
    pub content_schema: ConfigSchema,
    pub content_ui_schema: ConfigUiSchema,
    pub authorization: Option<AuthorizationDescriptor>,
    /// Sanitized package-provided logo ready for use by an image element.
    pub logo_data_url: String,
    /// Per-locale translations loaded from `i18n/<locale>.json` (and `plugin.toml`).
    #[serde(default)]
    pub i18n: BTreeMap<String, PluginLocaleBundle>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct PluginLocaleMetadata {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PluginPackageManifest {
    #[serde(default = "default_package_kind")]
    pub kind: String,
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    pub version: String,
    pub api_version: String,
    pub config_schema_version: u32,
    pub module: String,
    pub logo: String,
    pub module_sha256: String,
    pub logo_sha256: String,
    #[serde(default)]
    pub builtin: bool,
    #[serde(default)]
    pub i18n: BTreeMap<String, PluginLocaleMetadata>,
}

fn default_package_kind() -> String {
    "source".into()
}

#[derive(Debug, Error)]
pub enum RegistryError {
    #[error("portable plugin directory cannot be read: {0}")]
    Io(#[from] std::io::Error),
    #[error("invalid plugin package manifest: {0}")]
    Manifest(#[from] toml::de::Error),
    #[error("plugin package is invalid: {0}")]
    InvalidPackage(String),
    #[error("plugin module failed: {0}")]
    Wasm(String),
    #[error("source configuration update failed: {0}")]
    Configuration(String),
    #[error("plugin protocol failed: {0}")]
    Protocol(String),
}

pub(crate) struct VerifiedModule {
    pub(crate) path: PathBuf,
    pub(crate) digest: [u8; 32],
    pub(crate) sha256_hex: String,
    pub(crate) bytes: Arc<[u8]>,
}

pub(crate) fn load_verified_module(
    package: &Path,
    package_manifest: &PluginPackageManifest,
) -> Result<VerifiedModule, RegistryError> {
    let module_path = safe_module_path(package, &package_manifest.module)?;
    let metadata = fs::metadata(&module_path)?;
    if !metadata.is_file() || metadata.len() > MAX_MODULE_BYTES {
        return Err(RegistryError::InvalidPackage(format!(
            "module must be a file no larger than {MAX_MODULE_BYTES} bytes"
        )));
    }
    let module_bytes: Arc<[u8]> = fs::read(&module_path)?.into();
    let digest: [u8; 32] = Sha256::digest(&module_bytes).into();
    let actual = sha256_hex(&digest);
    if !actual.eq_ignore_ascii_case(&package_manifest.module_sha256) {
        return Err(RegistryError::InvalidPackage(
            "module SHA-256 does not match plugin.toml".into(),
        ));
    }
    Ok(VerifiedModule {
        path: module_path,
        digest,
        sha256_hex: actual,
        bytes: module_bytes,
    })
}

pub(crate) fn load_verified_logo(
    package: &Path,
    package_manifest: &PluginPackageManifest,
) -> Result<String, RegistryError> {
    let logo_path = safe_package_path(package, &package_manifest.logo, "logo")?;
    let logo_metadata = fs::metadata(&logo_path)?;
    if !logo_metadata.is_file() || logo_metadata.len() > MAX_LOGO_BYTES {
        return Err(RegistryError::InvalidPackage(format!(
            "logo must be a file no larger than {MAX_LOGO_BYTES} bytes"
        )));
    }
    let logo_bytes = fs::read(&logo_path)?;
    let digest: [u8; 32] = Sha256::digest(&logo_bytes).into();
    let actual = sha256_hex(&digest);
    if !actual.eq_ignore_ascii_case(&package_manifest.logo_sha256) {
        return Err(RegistryError::InvalidPackage(
            "logo SHA-256 does not match plugin.toml".into(),
        ));
    }
    if let Ok(guard) = logo_data_url_cache().read()
        && let Some(cached) = guard.get(&digest)
    {
        return Ok(cached.clone());
    }
    let data_url = logo_data_url(&logo_path, &logo_bytes)?;
    if let Ok(mut guard) = logo_data_url_cache().write() {
        if guard.len() >= MAX_LOGO_CACHE_ENTRIES && !guard.contains_key(&digest) {
            guard.clear();
        }
        guard.insert(digest, data_url.clone());
    }
    Ok(data_url)
}

pub(crate) fn validate_plugin_id(id: &str) -> Result<(), RegistryError> {
    if id.is_empty()
        || id.len() > 128
        || id == "."
        || id == ".."
        || !id.chars().all(|character| {
            character.is_ascii_alphanumeric() || matches!(character, '.' | '-' | '_')
        })
    {
        return Err(RegistryError::InvalidPackage(format!(
            "invalid plugin id: {id}"
        )));
    }
    Ok(())
}

pub(crate) fn validate_package_manifest(
    manifest: &PluginPackageManifest,
) -> Result<(), RegistryError> {
    if manifest.id.is_empty()
        || manifest.name.is_empty()
        || manifest.version.is_empty()
        || manifest.logo.is_empty()
    {
        return Err(RegistryError::InvalidPackage(
            "id, name, version and logo are required".into(),
        ));
    }
    validate_plugin_id(&manifest.id)?;
    if !supports_plugin_api(&manifest.api_version) {
        return Err(RegistryError::InvalidPackage(format!(
            "plugin API {} is incompatible with host API {PLUGIN_API_VERSION}",
            manifest.api_version
        )));
    }
    Ok(())
}

pub(crate) fn parse_package_manifest(source: &str) -> Result<PluginPackageManifest, RegistryError> {
    let document: toml::Value = toml::from_str(source)?;
    if document.get("schema_version").is_some() {
        return Err(RegistryError::InvalidPackage(
            "schema_version is not part of the current package format".into(),
        ));
    }
    Ok(toml::from_str(source)?)
}

/// Reads only the declared package identifier from `plugin.toml`, if readable.
pub fn package_manifest_id(package: &Path) -> Option<String> {
    let source = fs::read_to_string(package.join("plugin.toml")).ok()?;
    let manifest = parse_package_manifest(&source).ok()?;
    (!manifest.id.is_empty()).then_some(manifest.id)
}

pub(crate) fn safe_module_path(package: &Path, module: &str) -> Result<PathBuf, RegistryError> {
    safe_package_path(package, module, "module")
}

pub(crate) fn safe_package_path(
    package: &Path,
    value: &str,
    label: &str,
) -> Result<PathBuf, RegistryError> {
    let relative = Path::new(value);
    if relative.is_absolute()
        || relative
            .components()
            .any(|part| !matches!(part, std::path::Component::Normal(_)))
    {
        return Err(RegistryError::InvalidPackage(format!(
            "{label} must be a relative filename inside its package"
        )));
    }
    Ok(package.join(relative))
}

pub(crate) fn logo_data_url(path: &Path, bytes: &[u8]) -> Result<String, RegistryError> {
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    if extension != "png" || !bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err(RegistryError::InvalidPackage(
            "logo must be a valid 64x64 PNG file".into(),
        ));
    }
    let decoded = image::load_from_memory_with_format(bytes, image::ImageFormat::Png)
        .map_err(|_| RegistryError::InvalidPackage("logo must be a valid 64x64 PNG file".into()))?;
    if decoded.width() != 64 || decoded.height() != 64 {
        return Err(RegistryError::InvalidPackage(
            "logo must be a valid 64x64 PNG file".into(),
        ));
    }
    Ok(format!(
        "data:image/png;base64,{}",
        base64::engine::general_purpose::STANDARD.encode(bytes)
    ))
}

pub(crate) fn valid_i18n_locale(locale: &str) -> bool {
    let mut parts = locale.split('-');
    let Some(lang) = parts.next() else {
        return false;
    };
    if !(2..=3).contains(&lang.len()) || !lang.bytes().all(|b| b.is_ascii_lowercase()) {
        return false;
    }
    match parts.next() {
        None => true,
        Some(subtag) => {
            parts.next().is_none()
                && (2..=8).contains(&subtag.len())
                && subtag.bytes().all(|b| b.is_ascii_alphanumeric())
        }
    }
}

pub(crate) fn valid_i18n_filename(name: &str) -> Option<String> {
    let stem = name.strip_suffix(".json")?;
    if !valid_i18n_locale(stem) {
        return None;
    }
    Some(stem.to_ascii_lowercase())
}

fn trim_non_empty(value: Option<String>) -> Option<String> {
    value.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty())
}

fn sanitize_bundle(bundle: PluginLocaleBundle) -> PluginLocaleBundle {
    let fields = bundle
        .fields
        .into_iter()
        .filter_map(|(key, field)| {
            let key = key.trim().to_owned();
            if key.is_empty() {
                return None;
            }
            let options = field
                .options
                .into_iter()
                .filter_map(|(k, v)| {
                    let k = k.trim().to_owned();
                    let v = v.trim().to_owned();
                    (!k.is_empty() && !v.is_empty()).then_some((k, v))
                })
                .collect::<BTreeMap<_, _>>();
            let cleaned = PluginFieldTranslation {
                label: trim_non_empty(field.label),
                description: trim_non_empty(field.description),
                options,
            };
            if cleaned.label.is_none()
                && cleaned.description.is_none()
                && cleaned.options.is_empty()
            {
                None
            } else {
                Some((key, cleaned))
            }
        })
        .collect();
    let strings = bundle
        .strings
        .into_iter()
        .filter_map(|(k, v)| {
            let k = k.trim().to_owned();
            let v = v.trim().to_owned();
            (!k.is_empty() && !v.is_empty()).then_some((k, v))
        })
        .collect();
    PluginLocaleBundle {
        name: trim_non_empty(bundle.name),
        description: trim_non_empty(bundle.description),
        fields,
        strings,
    }
}

pub(crate) fn load_package_i18n(
    package: &Path,
) -> Result<BTreeMap<String, PluginLocaleBundle>, RegistryError> {
    let dir = package.join("i18n");
    let dir_meta = match fs::symlink_metadata(&dir) {
        Ok(meta) => meta,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(BTreeMap::new()),
        Err(error) => return Err(RegistryError::Io(error)),
    };
    if dir_meta.file_type().is_symlink() || !dir_meta.is_dir() {
        return Err(RegistryError::InvalidPackage(
            "i18n must be a regular directory inside the plugin package".into(),
        ));
    }
    let mut entries = fs::read_dir(&dir)?.collect::<Result<Vec<_>, _>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    if entries.len() > MAX_I18N_FILES {
        return Err(RegistryError::InvalidPackage(format!(
            "i18n directory may contain at most {MAX_I18N_FILES} locale files"
        )));
    }
    let mut validated = Vec::with_capacity(entries.len());
    let mut stamps = Vec::with_capacity(entries.len());
    for entry in entries {
        let path = entry.path();
        let file_type = entry.file_type()?;
        if file_type.is_symlink() || !file_type.is_file() {
            return Err(RegistryError::InvalidPackage(
                "i18n entries must be regular JSON files".into(),
            ));
        }
        let meta = entry.metadata()?;
        if meta.len() > MAX_I18N_BYTES {
            return Err(RegistryError::InvalidPackage(format!(
                "i18n file must be no larger than {MAX_I18N_BYTES} bytes"
            )));
        }
        let file_name = entry.file_name().to_string_lossy().into_owned();
        let locale = valid_i18n_filename(&file_name).ok_or_else(|| {
            RegistryError::InvalidPackage(format!("invalid i18n locale filename: {file_name}"))
        })?;
        let modified_nanos = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        stamps.push((file_name.clone(), meta.len(), modified_nanos));
        validated.push((path, file_name, locale));
    }
    if !stamps.is_empty()
        && let Ok(guard) = i18n_package_cache().read()
        && let Some((cached_stamps, cached_bundles)) = guard.get(&dir)
        && cached_stamps == &stamps
    {
        return Ok(cached_bundles.clone());
    }
    let mut bundles = BTreeMap::new();
    for (path, file_name, locale) in validated {
        let raw = fs::read_to_string(&path)?;
        let parsed: PluginLocaleBundle = serde_json::from_str(&raw).map_err(|error| {
            RegistryError::InvalidPackage(format!("invalid i18n/{file_name}: {error}"))
        })?;
        bundles.insert(locale, sanitize_bundle(parsed));
    }
    if !stamps.is_empty()
        && let Ok(mut guard) = i18n_package_cache().write()
    {
        if guard.len() >= MAX_I18N_CACHE_ENTRIES && !guard.contains_key(&dir) {
            guard.clear();
        }
        guard.insert(dir, (stamps, bundles.clone()));
    }
    Ok(bundles)
}
