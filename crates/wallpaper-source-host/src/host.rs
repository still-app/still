use std::collections::BTreeMap;
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use chrono::Utc;
use serde::{Deserialize, Serialize};
use url::Url;
use wallpaper_core::Asset;
use wallpaper_plugin_sdk::{
    HostHttpRequest, HostHttpResponse, HttpMethod, PluginError, PluginManifest, SourcePlugin,
    SourceRequest, WallpaperItem, WallpaperPage, WallpaperVariant, request_is_allowed,
};

use crate::authorization::{AuthorizedCredential, NoSecrets, SecretProvider, apply_credentials};
use crate::download::{
    DownloadQuality, ImportOptions, choose_variant, materialize_asset, redacted_url,
};
use crate::error::HostError;
use crate::request_limits::RequestLimits;
use crate::transport::{
    HttpTransport, TransportResponse, UreqTransport, is_transient_status, request_deferred,
    validate_public_https_url,
};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SourceOperation {
    #[default]
    List,
    Search,
    Random,
}

pub struct SourceHost<T = UreqTransport, S = NoSecrets> {
    pub(crate) transport: T,
    pub(crate) secrets: S,
    request_limits: Arc<RequestLimits>,
    enforce_rate_limits: bool,
}

impl Default for SourceHost<UreqTransport, NoSecrets> {
    fn default() -> Self {
        Self::new(UreqTransport, NoSecrets)
    }
}

impl<T: HttpTransport, S: SecretProvider> SourceHost<T, S> {
    pub fn new(transport: T, secrets: S) -> Self {
        Self {
            transport,
            secrets,
            request_limits: RequestLimits::shared(),
            enforce_rate_limits: true,
        }
    }

    #[cfg(test)]
    pub(crate) fn new_unthrottled(transport: T, secrets: S) -> Self {
        Self {
            transport,
            secrets,
            request_limits: Arc::default(),
            enforce_rate_limits: false,
        }
    }

    pub fn discover(
        &self,
        plugin: &dyn SourcePlugin,
        operation: SourceOperation,
        request: &SourceRequest,
    ) -> Result<WallpaperPage, HostError> {
        self.discover_with_proxy(plugin, operation, request, None)
    }

    pub fn discover_with_proxy(
        &self,
        plugin: &dyn SourcePlugin,
        operation: SourceOperation,
        request: &SourceRequest,
        proxy: Option<&Url>,
    ) -> Result<WallpaperPage, HostError> {
        self.ensure_authorization(plugin, &request.config, proxy)?;
        plugin.validate_config(&request.config)?;
        let http_request = match operation {
            SourceOperation::List => plugin.build_list_request(request)?,
            SourceOperation::Search => plugin.build_search_request(request)?,
            SourceOperation::Random => plugin.build_random_request(request)?,
        };
        let response = self.execute_plugin_request(plugin, &request.config, http_request, proxy)?;
        let response = HostHttpResponse {
            status: response.status,
            content_type: response.content_type,
            body: response.body,
        };
        match operation {
            SourceOperation::List => plugin.parse_list_response(request, response),
            SourceOperation::Search => plugin.parse_search_response(request, response),
            SourceOperation::Random => plugin.parse_random_response(request, response),
        }
        .map_err(HostError::from)
    }

    pub fn resolve_item_with_proxy(
        &self,
        plugin: &dyn SourcePlugin,
        item_id: &str,
        config: &BTreeMap<String, serde_json::Value>,
        proxy: Option<&Url>,
    ) -> Result<WallpaperItem, HostError> {
        self.ensure_authorization(plugin, config, proxy)?;
        plugin.validate_config(config)?;
        let http_request = plugin.build_resolve_request(item_id, config)?;
        let response = self.execute_plugin_request(plugin, config, http_request, proxy)?;
        plugin
            .parse_resolve_response(
                item_id,
                HostHttpResponse {
                    status: response.status,
                    content_type: response.content_type,
                    body: response.body,
                },
            )
            .map_err(HostError::from)
    }

    pub fn import_page(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        page: &WallpaperPage,
        options: &ImportOptions,
    ) -> Vec<Result<Asset, HostError>> {
        page.items
            .iter()
            .map(|item| self.import_item(plugin, config, item, options))
            .collect()
    }

    pub fn import_item(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        item: &WallpaperItem,
        options: &ImportOptions,
    ) -> Result<Asset, HostError> {
        self.import_item_with_proxy(plugin, config, item, options, None)
    }

    pub fn import_item_with_proxy(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        item: &WallpaperItem,
        options: &ImportOptions,
        proxy: Option<&Url>,
    ) -> Result<Asset, HostError> {
        self.fetch_image(plugin, config, item, options, proxy, true)
    }

    /// A diagnostic image uses the same bounded transport as an import, but
    /// never sends a provider's download event or adds an item to the library.
    pub fn preview_item_with_proxy(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        item: &WallpaperItem,
        options: &ImportOptions,
        proxy: Option<&Url>,
    ) -> Result<Asset, HostError> {
        self.fetch_image(plugin, config, item, options, proxy, false)
    }

    /// Obtain or renew an application token through the plugin's declared
    /// authorization request. The caller chooses where to persist a first token.
    pub fn authorize_with_proxy(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        proxy: Option<&Url>,
    ) -> Result<AuthorizedCredential, HostError> {
        let request = plugin
            .build_authorization_refresh_request(config)?
            .ok_or_else(|| {
                HostError::MissingSecret("Configure application authorization first".into())
            })?;
        let response = self.execute_plugin_request(plugin, config, request, proxy)?;
        let refreshed = plugin.parse_authorization_refresh_response(HostHttpResponse {
            status: response.status,
            content_type: response.content_type,
            body: response.body,
        })?;
        if refreshed.access_token.trim().is_empty() || refreshed.expires_in_seconds == 0 {
            return Err(PluginError::InvalidResponse(
                "Authorization returned an empty or expired token".into(),
            )
            .into());
        }
        let expires_at = i64::try_from(refreshed.expires_in_seconds)
            .ok()
            .and_then(chrono::Duration::try_seconds)
            .and_then(|duration| Utc::now().checked_add_signed(duration))
            .ok_or_else(|| {
                PluginError::InvalidResponse("Authorization expiry is out of range".into())
            })?;
        Ok(AuthorizedCredential {
            access_token: refreshed.access_token,
            expires_at,
        })
    }

    fn fetch_image(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        item: &WallpaperItem,
        options: &ImportOptions,
        proxy: Option<&Url>,
        record_download: bool,
    ) -> Result<Asset, HostError> {
        self.ensure_authorization(plugin, config, proxy)?;
        plugin.validate_config(config)?;
        let manifest = plugin.manifest();
        let variant = choose_variant(&item.variants, options.max_download_bytes, options.quality)
            .ok_or(HostError::NoUsableVariant)?;
        let mut download_url = variant.url.clone();

        if record_download
            && options.quality != DownloadQuality::Preview
            && let Some(event) = plugin.build_download_event_request(item, config)?
        {
            let response = self.execute_plugin_request(plugin, config, event, proxy)?;
            if !(200..300).contains(&response.status) {
                return Err(HostError::HttpStatus(response.status));
            }
            if options.quality == DownloadQuality::Original
                && let Ok(value) = serde_json::from_slice::<serde_json::Value>(&response.body)
                && let Some(url) = value.get("url").and_then(serde_json::Value::as_str)
            {
                download_url = Url::parse(url)
                    .map_err(|error| HostError::InvalidDownloadUrl(error.to_string()))?;
            }
        }

        self.download_variant_with_proxy(&manifest, item, variant, download_url, options, proxy)
    }

    pub fn download_public_image_with_proxy(
        &self,
        plugin_id: &str,
        item: &WallpaperItem,
        variant: &WallpaperVariant,
        options: &ImportOptions,
        proxy: Option<&Url>,
    ) -> Result<Asset, HostError> {
        let manifest = PluginManifest::new(
            plugin_id,
            plugin_id,
            "1.0.0",
            "Still",
            "On-demand original image download",
            std::iter::empty::<&str>(),
        );
        self.download_variant_with_proxy(
            &manifest,
            item,
            variant,
            variant.url.clone(),
            options,
            proxy,
        )
    }

    fn download_variant_with_proxy(
        &self,
        manifest: &PluginManifest,
        item: &WallpaperItem,
        variant: &WallpaperVariant,
        mut download_url: Url,
        options: &ImportOptions,
        proxy: Option<&Url>,
    ) -> Result<Asset, HostError> {
        const MAX_IMAGE_REDIRECTS: usize = 3;
        let mut hops = 0;
        let response = loop {
            validate_public_https_url(&download_url)?;
            let download_request = HostHttpRequest {
                method: HttpMethod::Get,
                url: download_url.clone(),
                headers: BTreeMap::from([(
                    "Accept".into(),
                    "image/avif,image/webp,image/png,image/jpeg;q=0.9,*/*;q=0.1".into(),
                )]),
                form_fields: BTreeMap::new(),
                max_response_bytes: options.max_download_bytes,
                network_scope: wallpaper_plugin_sdk::NetworkScope::DeclaredHost,
                credential_injections: Vec::new(),
            };
            let (timeout, max_retries) = if options.quality == DownloadQuality::Preview {
                (
                    Duration::from_secs(u64::from(manifest.network.timeout_seconds).clamp(5, 10)),
                    0,
                )
            } else {
                (
                    Duration::from_secs(u64::from(manifest.network.timeout_seconds)),
                    manifest.network.max_retries,
                )
            };
            let resp = self.execute_with_retry(
                manifest,
                &download_request,
                timeout,
                max_retries,
                proxy,
            )?;
            if matches!(resp.status, 301 | 302 | 303 | 307 | 308)
                && hops < MAX_IMAGE_REDIRECTS
                && let Some(raw_location) = resp.location.as_deref()
            {
                download_url = download_url
                    .join(raw_location.trim())
                    .map_err(|error| HostError::InvalidDownloadUrl(error.to_string()))?;
                hops += 1;
                continue;
            }
            break resp;
        };
        if !(200..300).contains(&response.status) {
            return Err(HostError::DownloadHttpStatus {
                status: response.status,
                url: redacted_url(&download_url),
            });
        }
        if response.body.len() as u64 > options.max_download_bytes {
            return Err(HostError::ResponseTooLarge(options.max_download_bytes));
        }

        materialize_asset(
            manifest.id.clone(),
            item,
            variant,
            &download_url,
            options,
            &response.body,
        )
    }

    fn execute_plugin_request(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        mut request: HostHttpRequest,
        proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError> {
        let manifest = plugin.manifest();
        if !request_is_allowed(&manifest, &request, config) {
            return Err(HostError::NetworkPolicy(redacted_url(&request.url)));
        }
        apply_credentials(&self.secrets, config, &mut request)?;
        self.execute_with_retry(
            &manifest,
            &request,
            Duration::from_secs(u64::from(manifest.network.timeout_seconds)),
            manifest.network.max_retries,
            proxy,
        )
    }

    fn ensure_authorization(
        &self,
        plugin: &dyn SourcePlugin,
        config: &BTreeMap<String, serde_json::Value>,
        proxy: Option<&Url>,
    ) -> Result<(), HostError> {
        let Some(authorization) = plugin.authorization() else {
            return Ok(());
        };
        let Some(reference) = config
            .get(&authorization.access_credential_key)
            .and_then(serde_json::Value::as_str)
            .filter(|value| !value.is_empty())
        else {
            if plugin
                .build_authorization_refresh_request(config)?
                .is_none()
            {
                return Ok(());
            }
            return Err(HostError::InvalidSecretReference(format!(
                "{} is required for remembered authorization",
                authorization.access_credential_key
            )));
        };
        let refresh_at =
            Utc::now() + chrono::Duration::seconds(i64::from(authorization.refresh_before_seconds));
        if self
            .secrets
            .expires_at(reference)?
            .is_some_and(|expires_at| expires_at > refresh_at)
        {
            return Ok(());
        }
        if plugin
            .build_authorization_refresh_request(config)?
            .is_none()
        {
            return Ok(());
        }
        let refreshed = self.authorize_with_proxy(plugin, config, proxy)?;
        self.secrets
            .update(reference, &refreshed.access_token, refreshed.expires_at)
    }

    pub(crate) fn execute_with_retry(
        &self,
        manifest: &PluginManifest,
        request: &HostHttpRequest,
        timeout: Duration,
        max_retries: u8,
        proxy: Option<&Url>,
    ) -> Result<TransportResponse, HostError> {
        let mut attempt = 0_u8;
        loop {
            let permit = if self.enforce_rate_limits {
                Some(
                    self.request_limits
                        .acquire(&manifest.id, &manifest.network)
                        .map_err(request_deferred)?,
                )
            } else {
                None
            };
            let response = self.transport.execute(request, timeout, proxy);
            drop(permit);
            if let Ok(response) = &response
                && (response.status == 429
                    || response.status == 503 && response.retry_after.is_some())
            {
                let delay = response
                    .retry_after
                    .unwrap_or(Duration::from_secs(60))
                    .max(Duration::from_secs(1));
                self.request_limits.defer(&manifest.id, delay);
                return Err(request_deferred(delay));
            }
            match response {
                Ok(response) if is_transient_status(response.status) && attempt < max_retries => {}
                Ok(response) => return Ok(response),
                Err(error) if attempt < max_retries => {
                    if !matches!(error, HostError::Transport(_)) {
                        return Err(error);
                    }
                }
                Err(error) => return Err(error),
            }
            attempt += 1;
            thread::sleep(Duration::from_secs(1_u64 << u32::from(attempt - 1).min(4)));
        }
    }
}

#[cfg(test)]
mod diagnostic_tests {
    use super::*;
    use wallpaper_plugin_bing::BingPlugin;

    #[test]
    fn blocked_url_credentials_and_query_are_redacted_before_transport() {
        let host = SourceHost::new(UreqTransport, NoSecrets);
        let config = BTreeMap::new();
        let mut request = BingPlugin
            .build_list_request(&SourceRequest {
                context: Default::default(),
                config: config.clone(),
                query: None,
                cursor: None,
                limit: 1,
            })
            .unwrap();
        request.url = Url::parse(
            "https://private-user:private-password@blocked.example.invalid/path?token=private-token#private-fragment",
        )
        .unwrap();
        let error = host
            .execute_plugin_request(&BingPlugin, &config, request, None)
            .unwrap_err();
        assert_eq!(
            error.to_string(),
            "request blocked by plugin network policy: https://blocked.example.invalid/path"
        );
    }
}
