mod ui;
pub use ui::*;
mod text_processing;
pub use text_processing::*;
mod image_processing;
pub use image_processing::*;
mod content_policy;
pub use content_policy::*;
mod widget;
pub use widget::*;
mod widget_inputs;
pub use widget_inputs::*;
mod wire;
pub use wire::*;

use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use thiserror::Error;
use url::Url;

pub const PLUGIN_API_VERSION: &str = "1.4.0";

pub fn parse_semver(version: &str) -> Option<(u32, u32, u32)> {
    let mut parts = version.split('.');
    let major = parts.next()?.parse::<u32>().ok()?;
    let minor = parts.next()?.parse::<u32>().ok()?;
    let patch = parts.next()?.parse::<u32>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some((major, minor, patch))
}

/// 1.4 adds optional processing descriptors and commands; existing 1.3 source
/// packages keep their wire shape and remain independently installable.
pub fn supports_plugin_api(version: &str) -> bool {
    matches!(
        parse_semver(version),
        Some((1, 3, _)) | Some((1, 4..=13, 0))
    )
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PluginManifest {
    pub id: String,
    pub name: String,
    pub version: String,
    pub api_version: String,
    pub minimum_client_version: String,
    pub author: String,
    pub description: String,
    pub allowed_hosts: Vec<String>,
    #[serde(default)]
    pub repository_url: Option<Url>,
    #[serde(default)]
    pub documentation_url: Option<Url>,
    #[serde(default = "default_plugin_license")]
    pub license: String,
    #[serde(default)]
    pub update_manifest_url: Option<Url>,
    #[serde(default)]
    pub network: NetworkPolicy,
    #[serde(default)]
    pub name_i18n: BTreeMap<String, String>,
    #[serde(default)]
    pub description_i18n: BTreeMap<String, String>,
    #[serde(default)]
    pub builtin: bool,
}

fn default_plugin_license() -> String {
    "MPL-2.0".into()
}

impl PluginManifest {
    pub fn new(
        id: impl Into<String>,
        name: impl Into<String>,
        version: impl Into<String>,
        author: impl Into<String>,
        description: impl Into<String>,
        allowed_hosts: impl IntoIterator<Item = impl Into<String>>,
    ) -> Self {
        Self {
            id: id.into(),
            name: name.into(),
            version: version.into(),
            api_version: PLUGIN_API_VERSION.into(),
            minimum_client_version: "0.1.0".into(),
            author: author.into(),
            description: description.into(),
            allowed_hosts: allowed_hosts.into_iter().map(Into::into).collect(),
            repository_url: None,
            documentation_url: None,
            license: "MPL-2.0".into(),
            update_manifest_url: None,
            network: NetworkPolicy::default(),
            name_i18n: BTreeMap::new(),
            description_i18n: BTreeMap::new(),
            builtin: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NetworkPolicy {
    pub requests_per_minute: u16,
    pub max_concurrent_requests: u8,
    pub timeout_seconds: u16,
    pub max_retries: u8,
}

impl Default for NetworkPolicy {
    fn default() -> Self {
        Self {
            requests_per_minute: 30,
            max_concurrent_requests: 2,
            timeout_seconds: 20,
            max_retries: 2,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceCapabilities {
    pub list: bool,
    pub search: bool,
    pub random: bool,
    pub resolve: bool,
    /// Requests the host's portable local-folder scanner capability. The
    /// plugin still receives no filesystem access of its own.
    #[serde(default)]
    pub local_folders: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConfigSchema {
    pub version: u32,
    pub fields: Vec<ConfigField>,
}

impl Default for ConfigSchema {
    fn default() -> Self {
        Self {
            version: 1,
            fields: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConfigField {
    pub key: String,
    pub label: String,
    pub description: Option<String>,
    pub required: bool,
    pub sensitive: bool,
    #[serde(flatten)]
    pub kind: ConfigFieldKind,
}

/// Declarative presentation hints owned by the plugin. The host remains in
/// control of rendering and secret storage, while community plugins decide
/// which configuration entries appear directly on their source card.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConfigUiSchema {
    #[serde(default)]
    pub card: Vec<CardConfigItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CardConfigItem {
    pub field_key: String,
    #[serde(default)]
    pub width: CardFieldWidth,
}

impl CardConfigItem {
    pub fn new(field_key: impl Into<String>, width: CardFieldWidth) -> Self {
        Self {
            field_key: field_key.into(),
            width,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CardFieldWidth {
    #[default]
    Full,
    Half,
    Third,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ConfigFieldKind {
    Text {
        default: Option<String>,
    },
    Url {
        default: Option<Url>,
    },
    Number {
        default: Option<f64>,
    },
    NumberMap {
        minimum: i64,
        maximum: i64,
        default: i64,
    },
    Toggle {
        default: bool,
    },
    Select {
        options: Vec<SelectOption>,
    },
    MultiSelect {
        options: Vec<SelectOption>,
    },
    Color,
    Resolution,
    AspectRatio,
    SecretReference,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SelectOption {
    pub value: String,
    pub label: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceRequest {
    #[serde(default)]
    pub context: SourceExecutionContext,
    pub config: BTreeMap<String, serde_json::Value>,
    pub query: Option<String>,
    pub cursor: Option<String>,
    pub limit: u16,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceExecutionContext {
    pub requested_at: DateTime<Utc>,
    pub random_seed: u64,
}

impl Default for SourceExecutionContext {
    fn default() -> Self {
        Self {
            requested_at: DateTime::<Utc>::UNIX_EPOCH,
            random_seed: 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostHttpRequest {
    pub method: HttpMethod,
    pub url: Url,
    pub headers: BTreeMap<String, String>,
    #[serde(default)]
    pub form_fields: BTreeMap<String, String>,
    pub max_response_bytes: u64,
    #[serde(default)]
    pub network_scope: NetworkScope,
    #[serde(default)]
    pub credential_injections: Vec<CredentialInjection>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum NetworkScope {
    #[default]
    DeclaredHost,
    ConfiguredUrl {
        config_key: String,
    },
    SubdomainOf {
        parent: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CredentialInjection {
    pub config_key: String,
    pub target: CredentialTarget,
    pub required: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum CredentialTarget {
    Header { name: String, prefix: String },
    Query { name: String },
    Form { name: String },
    BasicPassword { username_config_key: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum HttpMethod {
    Get,
    Post,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuthorizationDescriptor {
    /// Config key containing the database reference for the short-lived value.
    pub access_credential_key: String,
    /// Refresh this many seconds before expiry.
    pub refresh_before_seconds: u32,
}

/// Provider-authored onboarding, rendered by any desktop host. Credential
/// groups describe alternatives, such as an access token OR an app ID/secret.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceSetupGuide {
    pub title: BTreeMap<String, String>,
    pub steps: Vec<BTreeMap<String, String>>,
    pub links: Vec<SourceSetupLink>,
    #[serde(default)]
    pub credential_groups: Vec<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceSetupLink {
    pub label: BTreeMap<String, String>,
    pub url: Url,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CredentialRefresh {
    pub access_token: String,
    pub expires_in_seconds: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostHttpResponse {
    pub status: u16,
    pub content_type: Option<String>,
    pub body: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WallpaperPage {
    pub items: Vec<WallpaperItem>,
    pub next_cursor: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WallpaperItem {
    pub id: String,
    pub title: Option<String>,
    pub description: Option<String>,
    pub author: Option<Author>,
    pub source_page_url: Url,
    pub license: Option<License>,
    pub attribution: Option<String>,
    pub published_at: Option<DateTime<Utc>>,
    pub tags: Vec<String>,
    pub content_rating: ContentRating,
    pub location: Option<Location>,
    pub variants: Vec<WallpaperVariant>,
    pub metadata: BTreeMap<String, serde_json::Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Author {
    pub name: String,
    pub url: Option<Url>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct License {
    pub name: String,
    pub url: Option<Url>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ContentRating {
    #[default]
    Safe,
    Sketchy,
    Adult,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Location {
    pub country: Option<String>,
    pub region: Option<String>,
    pub latitude: Option<f64>,
    pub longitude: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WallpaperVariant {
    pub url: Url,
    pub mime_type: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub file_size: Option<u64>,
    pub checksum: Option<String>,
}

#[derive(Debug, Error)]
pub enum PluginError {
    #[error("invalid configuration: {0}")]
    InvalidConfig(String),
    #[error("source response could not be parsed: {0}")]
    InvalidResponse(String),
    #[error("source returned HTTP status {0}")]
    HttpStatus(u16),
    #[error("source operation is not supported")]
    Unsupported,
    #[error("configuration schema {0} cannot be migrated")]
    UnsupportedConfigVersion(u32),
}

pub trait Plugin: Send + Sync {
    fn widget(&self) -> Option<WidgetDescription> {
        None
    }
    fn render_widget(
        &self,
        _request: &WidgetContentRequest,
    ) -> Result<WidgetContentResult, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn ui(&self) -> Option<UiExtension> {
        None
    }
    fn run_ui_action(&self, _request: &UiActionRequest) -> Result<UiActionResult, PluginError> {
        Err(PluginError::Unsupported)
    }
    /// Host-computed identity of the installed module, never supplied by Wasm.
    fn module_fingerprint(&self) -> Option<String> {
        None
    }
    fn text_processor(&self) -> Option<TextProcessorDescription> {
        None
    }
    fn plan_text(
        &self,
        _request: &TextProcessingRequest,
    ) -> Result<TextProcessingPlan, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn content_policy(&self) -> Option<ContentPolicyDescription> {
        None
    }
    fn order_content(&self, _request: &ContentOrderRequest) -> Result<ContentOrder, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn image_processor(&self) -> Option<ImageProcessorDescription> {
        None
    }
    fn plan_image(
        &self,
        _request: &ImageProcessingRequest,
    ) -> Result<ImageRenderPlan, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn manifest(&self) -> PluginManifest;
    fn config_schema(&self) -> ConfigSchema;
    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema::default()
    }
    /// Schema for repeatable content definitions inside one configured source
    /// instance (for example several searches or several feed URLs).
    fn content_schema(&self) -> ConfigSchema {
        let mut schema = self.config_schema();
        schema.fields.retain(|field| !field.sensitive);
        schema
    }
    fn content_ui_schema(&self) -> ConfigUiSchema {
        let keys: std::collections::HashSet<_> = self
            .content_schema()
            .fields
            .into_iter()
            .map(|field| field.key)
            .collect();
        ConfigUiSchema {
            card: self
                .config_ui_schema()
                .card
                .into_iter()
                .filter(|item| keys.contains(&item.field_key))
                .collect(),
        }
    }
    fn authorization(&self) -> Option<AuthorizationDescriptor> {
        None
    }
    fn setup_guide(&self) -> Option<SourceSetupGuide> {
        None
    }
    fn capabilities(&self) -> SourceCapabilities;
    fn kind(&self) -> PluginKind {
        if self.widget().is_some() {
            PluginKind::Widget
        } else if self.text_processor().is_some() {
            PluginKind::TextProcessor
        } else if self.content_policy().is_some() {
            PluginKind::ContentPolicy
        } else if self.image_processor().is_some() {
            PluginKind::ImageProcessor
        } else if self.ui().is_some() && self.capabilities() == SourceCapabilities::default() {
            PluginKind::Utility
        } else {
            PluginKind::Source
        }
    }
    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError>;
    fn migrate_config(
        &self,
        from_version: u32,
        config: BTreeMap<String, serde_json::Value>,
    ) -> Result<BTreeMap<String, serde_json::Value>, PluginError> {
        if from_version == self.config_schema().version {
            self.validate_config(&config)?;
            Ok(config)
        } else {
            Err(PluginError::UnsupportedConfigVersion(from_version))
        }
    }
    fn build_list_request(&self, _request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn parse_list_response(
        &self,
        _request: &SourceRequest,
        _response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn build_search_request(
        &self,
        _request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn parse_search_response(
        &self,
        _request: &SourceRequest,
        _response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn build_random_request(
        &self,
        _request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn parse_random_response(
        &self,
        _request: &SourceRequest,
        _response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn build_resolve_request(
        &self,
        _item_id: &str,
        _config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<HostHttpRequest, PluginError> {
        Err(PluginError::Unsupported)
    }
    fn parse_resolve_response(
        &self,
        _item_id: &str,
        _response: HostHttpResponse,
    ) -> Result<WallpaperItem, PluginError> {
        Err(PluginError::Unsupported)
    }

    /// Optional provider callback that must be executed when an item is
    /// downloaded. Providers such as Unsplash use this for API-compliant
    /// download tracking. The host applies the same network and credential
    /// policy as it does for discovery requests.
    fn build_download_event_request(
        &self,
        _item: &WallpaperItem,
        _config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        Ok(None)
    }
    fn build_authorization_refresh_request(
        &self,
        _config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        Ok(None)
    }
    fn parse_authorization_refresh_response(
        &self,
        _response: HostHttpResponse,
    ) -> Result<CredentialRefresh, PluginError> {
        Err(PluginError::Unsupported)
    }
}

/// Compatibility name for source plugin authors.
pub use Plugin as SourcePlugin;

pub fn host_is_allowed(manifest: &PluginManifest, request: &HostHttpRequest) -> bool {
    request.url.scheme() == "https"
        && matches!(request.network_scope, NetworkScope::DeclaredHost)
        && request
            .url
            .host_str()
            .is_some_and(|host| manifest.allowed_hosts.iter().any(|allowed| allowed == host))
}

pub fn request_is_allowed(
    manifest: &PluginManifest,
    request: &HostHttpRequest,
    config: &BTreeMap<String, serde_json::Value>,
) -> bool {
    if request.url.scheme() != "https" {
        return false;
    }
    match &request.network_scope {
        NetworkScope::DeclaredHost => request
            .url
            .host_str()
            .is_some_and(|host| manifest.allowed_hosts.iter().any(|allowed| allowed == host)),
        NetworkScope::ConfiguredUrl { config_key } => config
            .get(config_key)
            .and_then(serde_json::Value::as_str)
            .and_then(|value| Url::parse(value).ok())
            .is_some_and(|configured| {
                configured.scheme() == "https"
                    && configured.host_str() == request.url.host_str()
                    && configured.port_or_known_default() == request.url.port_or_known_default()
            }),
        NetworkScope::SubdomainOf { parent } => {
            let parent_declared = is_valid_parent_domain(parent)
                && manifest.allowed_hosts.iter().any(|allowed| {
                    allowed == parent || allowed.strip_prefix("*.") == Some(parent.as_str())
                });
            parent_declared
                && request.url.host_str().is_some_and(|host| {
                    host == parent
                        || host
                            .strip_suffix(parent)
                            .is_some_and(|prefix| prefix.ends_with('.'))
                })
        }
    }
}

fn is_valid_parent_domain(parent: &str) -> bool {
    !parent.is_empty()
        && !parent.starts_with('.')
        && !parent.ends_with('.')
        && parent.contains('.')
        && !parent.bytes().any(|b| b.is_ascii_whitespace())
}

pub fn deterministic_shuffle<T>(items: &mut [T], seed: u64) {
    let mut state = seed;
    for upper in (1..items.len()).rev() {
        state = state.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut value = state;
        value = (value ^ (value >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        value = (value ^ (value >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        value ^= value >> 31;
        items.swap(upper, value as usize % (upper + 1));
    }
}

pub fn strip_html_to_plain_text(raw: &str) -> String {
    let mut output = String::with_capacity(raw.len());
    let mut in_tag = false;
    let mut last_was_space = true;
    for ch in raw.chars() {
        match ch {
            '<' => {
                in_tag = true;
                if !last_was_space {
                    output.push(' ');
                    last_was_space = true;
                }
            }
            '>' => {
                in_tag = false;
            }
            _ if in_tag => {}
            c if c.is_whitespace() => {
                if !last_was_space {
                    output.push(' ');
                    last_was_space = true;
                }
            }
            c => {
                output.push(c);
                last_was_space = false;
            }
        }
    }
    let decoded = decode_html_entities(&output);
    decoded.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn decode_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp..];
        if let Some(semi) = after.find(';')
            && semi <= 12
        {
            let entity = &after[1..semi];
            let decoded_char = match entity {
                "amp" => Some('&'),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "quot" => Some('"'),
                "apos" | "#39" => Some('\''),
                "nbsp" => Some(' '),
                _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                    u32::from_str_radix(&entity[2..], 16)
                        .ok()
                        .and_then(char::from_u32)
                }
                _ if entity.starts_with('#') => {
                    entity[1..].parse::<u32>().ok().and_then(char::from_u32)
                }
                _ => None,
            };
            if let Some(ch) = decoded_char {
                out.push(ch);
                rest = &after[semi + 1..];
                continue;
            }
        }
        out.push('&');
        rest = &rest[amp + 1..];
    }
    out.push_str(rest);
    out
}

pub fn ensure_success(response: &HostHttpResponse) -> Result<(), PluginError> {
    if (200..300).contains(&response.status) {
        Ok(())
    } else {
        Err(PluginError::HttpStatus(response.status))
    }
}

pub fn config_string<'a>(
    config: &'a BTreeMap<String, serde_json::Value>,
    key: &str,
) -> Result<&'a str, PluginError> {
    config
        .get(key)
        .and_then(serde_json::Value::as_str)
        .filter(|value| !value.trim().is_empty())
        .ok_or_else(|| PluginError::InvalidConfig(format!("{key} is required")))
}

pub fn optional_config_string<'a>(
    config: &'a BTreeMap<String, serde_json::Value>,
    key: &str,
) -> Option<&'a str> {
    config
        .get(key)
        .and_then(serde_json::Value::as_str)
        .filter(|value| !value.trim().is_empty())
}

/// Page a bounded provider catalog without silently discarding its tail.
pub fn paginate_items(
    items: Vec<WallpaperItem>,
    request: &SourceRequest,
) -> Result<WallpaperPage, PluginError> {
    let page = page_number(request.cursor.as_deref())?;
    let limit = usize::from(request.limit.max(1));
    let start = usize::try_from(page - 1)
        .ok()
        .and_then(|value| value.checked_mul(limit))
        .ok_or_else(|| PluginError::InvalidConfig("page offset is too large".into()))?;
    let next_cursor = (items.len() > start.saturating_add(limit)).then(|| (page + 1).to_string());
    Ok(WallpaperPage {
        items: items.into_iter().skip(start).take(limit).collect(),
        next_cursor,
    })
}

pub fn page_number(cursor: Option<&str>) -> Result<u32, PluginError> {
    cursor
        .unwrap_or("1")
        .parse::<u32>()
        .ok()
        .filter(|page| *page > 0)
        .ok_or_else(|| PluginError::InvalidConfig("cursor must be a positive page number".into()))
}

#[cfg(test)]
#[path = "lib_tests.rs"]
mod tests;
