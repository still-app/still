mod parser;

use std::collections::BTreeMap;

use url::Url;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    CredentialInjection, CredentialTarget, HostHttpRequest, HostHttpResponse, HttpMethod,
    NetworkPolicy, NetworkScope, PluginError, PluginManifest, SelectOption, SourceCapabilities,
    SourcePlugin, SourceRequest, WallpaperItem, WallpaperPage, page_number,
};

use parser::parse_response;

const STILL_UNSPLASH_RELAY_BASE: &str = "https://still.numolen.com/v1/public/unsplash";
const OFFICIAL_UNSPLASH_API_BASE: &str = "https://api.unsplash.com";

#[derive(Debug, Default)]
pub struct UnsplashPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(UnsplashPlugin);

impl SourcePlugin for UnsplashPlugin {
    fn setup_guide(&self) -> Option<wallpaper_plugin_sdk::SourceSetupGuide> {
        use wallpaper_plugin_sdk::{SourceSetupGuide, SourceSetupLink};
        let text = |en: &str, zh: &str| {
            BTreeMap::from([("en".into(), en.into()), ("zh".into(), zh.into())])
        };
        Some(SourceSetupGuide {
            title: text("Unsplash photography", "Unsplash 精选摄影"),
            steps: vec![
                text(
                    "Works out of the box with curated photography (defaulting to landscape wallpapers) with no setup required.",
                    "无需配置密钥即可开箱获取 Unsplash 精选摄影（默认获取横屏壁纸主题）。",
                ),
                text(
                    "Optional: enter your own Unsplash Developer Access Key below to connect directly to api.unsplash.com with your personal rate limit. Local credentials stay on this device and are never sent to Still servers.",
                    "可选：如需使用独立配额直连 api.unsplash.com，可在下方填入你自己的 Unsplash Access Key；个人凭据仅保存在本地设备，绝不会上传到 Still 服务器。",
                ),
                text(
                    "Need a personal key? Open the Unsplash Developer Applications page below to create an app and copy its Access Key.",
                    "需要个人密钥？点击下方“申请 Unsplash Access Key”直达官方开发者控制台创建应用并复制 Access Key。",
                ),
            ],
            links: vec![
                SourceSetupLink {
                    label: text("Get Unsplash Access Key", "申请 Unsplash Access Key"),
                    url: Url::parse("https://unsplash.com/oauth/applications").unwrap(),
                },
                SourceSetupLink {
                    label: text("Unsplash API documentation", "Unsplash API 文档"),
                    url: Url::parse("https://unsplash.com/documentation").unwrap(),
                },
                SourceSetupLink {
                    label: text("Still credentials guide", "Still 凭据获取指南"),
                    url: Url::parse(
                        "https://still.numolen.com/docs/guides/source-credentials/#unsplash",
                    )
                    .unwrap(),
                },
            ],
            credential_groups: Vec::new(),
        })
    }

    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.unsplash",
            "Unsplash",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Curated high-resolution photography from Unsplash ready out of the box or with a personal Access Key",
            [
                "still.numolen.com",
                "api.unsplash.com",
                "images.unsplash.com",
                "unsplash.com",
            ],
        );
        manifest.documentation_url =
            Url::parse("https://still.numolen.com/docs/guides/source-credentials/#unsplash").ok();
        manifest.network = NetworkPolicy {
            requests_per_minute: 60,
            max_concurrent_requests: 4,
            timeout_seconds: 20,
            max_retries: 1,
        };
        manifest
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 2,
            fields: vec![
                ConfigField {
                    key: "mode".into(),
                    label: "Source mode".into(),
                    description: Some(
                        "Topic (default: wallpapers), Latest, Random, Search, Collection, or Photographer."
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: [
                            ("topic", "Topic (Wallpapers)"),
                            ("latest", "Latest"),
                            ("random", "Random"),
                            ("search", "Search"),
                            ("collection", "Collection"),
                            ("user", "Photographer"),
                        ]
                        .into_iter()
                        .map(|(value, label)| SelectOption {
                            value: value.into(),
                            label: label.into(),
                        })
                        .collect(),
                    },
                },
                ConfigField {
                    key: "identifier".into(),
                    label: "Topic, query, or URL".into(),
                    description: Some(
                        "Topic slug (e.g. wallpapers, nature), search keyword, username, collection ID, or Unsplash page URL."
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text {
                        default: Some("wallpapers".into()),
                    },
                },
                ConfigField {
                    key: "order_by".into(),
                    label: "Sort order".into(),
                    description: Some(
                        "Applies to Topic and Feed modes; Popular surfaces curated favorites first."
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: [
                            ("popular", "Popular (Curated)"),
                            ("latest", "Latest"),
                            ("oldest", "Oldest"),
                        ]
                        .into_iter()
                        .map(|(value, label)| SelectOption {
                            value: value.into(),
                            label: label.into(),
                        })
                        .collect(),
                    },
                },
                ConfigField {
                    key: "content_filter".into(),
                    label: "Content filter".into(),
                    description: Some("Applies to Search and Random modes.".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "high".into(),
                                label: "High".into(),
                            },
                            SelectOption {
                                value: "low".into(),
                                label: "Low".into(),
                            },
                        ],
                    },
                },
                ConfigField {
                    key: "access_key".into(),
                    label: "Personal Unsplash Access Key (optional)".into(),
                    description: Some(
                        "Optional personal Access Key from unsplash.com/oauth/applications. Saved locally on this device only and never sent to Still servers."
                            .into(),
                    ),
                    required: false,
                    sensitive: true,
                    kind: ConfigFieldKind::SecretReference,
                },
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("mode", CardFieldWidth::Half),
                CardConfigItem::new("identifier", CardFieldWidth::Half),
                CardConfigItem::new("order_by", CardFieldWidth::Half),
                CardConfigItem::new("content_filter", CardFieldWidth::Half),
                CardConfigItem::new("access_key", CardFieldWidth::Full),
            ],
        }
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities {
            list: true,
            search: true,
            random: true,
            ..Default::default()
        }
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        let mode = value(config, "mode", "topic");
        if !matches!(
            mode,
            "latest" | "random" | "search" | "user" | "collection" | "topic"
        ) {
            return Err(PluginError::InvalidConfig(
                "unsupported Unsplash mode".into(),
            ));
        }
        if !matches!(
            value(config, "order_by", "popular"),
            "popular" | "latest" | "oldest"
        ) {
            return Err(PluginError::InvalidConfig(
                "unsupported Unsplash sort order".into(),
            ));
        }
        if !matches!(value(config, "content_filter", "high"), "high" | "low") {
            return Err(PluginError::InvalidConfig(
                "unsupported content filter".into(),
            ));
        }
        selection(config, None)?;
        Ok(())
    }

    fn migrate_config(
        &self,
        from_version: u32,
        mut config: BTreeMap<String, serde_json::Value>,
    ) -> Result<BTreeMap<String, serde_json::Value>, PluginError> {
        if !matches!(from_version, 1 | 2) {
            return Err(PluginError::UnsupportedConfigVersion(from_version));
        }
        if from_version == 1 && !config.contains_key("order_by") {
            config.insert("order_by".into(), serde_json::json!("popular"));
        }
        self.validate_config(&config)?;
        Ok(config)
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        self.build_request(request, None, false)
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_with_mode(request, response, None, false)
    }

    fn build_search_request(
        &self,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.build_request(request, request.query.as_deref(), false)
    }

    fn parse_search_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_with_mode(request, response, request.query.as_deref(), false)
    }

    fn build_random_request(
        &self,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.build_request(request, request.query.as_deref(), true)
    }

    fn parse_random_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        self.parse_with_mode(request, response, request.query.as_deref(), true)
    }

    fn build_download_event_request(
        &self,
        item: &WallpaperItem,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        self.validate_config(config)?;
        let Some(raw_url) = item
            .metadata
            .get("unsplash.download_location")
            .and_then(serde_json::Value::as_str)
        else {
            return Ok(None);
        };
        let parsed =
            Url::parse(raw_url).map_err(|error| PluginError::InvalidResponse(error.to_string()))?;

        if has_access_key(config) {
            return Ok(Some(HostHttpRequest {
                method: HttpMethod::Get,
                url: parsed,
                headers: BTreeMap::from([
                    ("Accept".into(), "application/json".into()),
                    ("Accept-Version".into(), "v1".into()),
                ]),
                form_fields: BTreeMap::new(),
                max_response_bytes: 512 * 1024,
                network_scope: NetworkScope::DeclaredHost,
                credential_injections: vec![CredentialInjection {
                    config_key: "access_key".into(),
                    target: CredentialTarget::Header {
                        name: "Authorization".into(),
                        prefix: "Client-ID ".into(),
                    },
                    required: true,
                }],
            }));
        }

        // Route download tracking through Still's official relay so Unsplash
        // receives the required download event without exposing the server key.
        let mut relay_url = Url::parse(&format!("{STILL_UNSPLASH_RELAY_BASE}/download")).unwrap();
        {
            let mut pairs = relay_url.query_pairs_mut();
            pairs.append_pair("photo_id", &item.id);
            if let Some((_, ixid)) = parsed.query_pairs().find(|(k, _)| k == "ixid") {
                pairs.append_pair("ixid", &ixid);
            }
        }
        Ok(Some(HostHttpRequest {
            method: HttpMethod::Get,
            url: relay_url,
            headers: BTreeMap::from([("Accept".into(), "application/json".into())]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 64 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: Vec::new(),
        }))
    }
}

impl UnsplashPlugin {
    fn parse_with_mode(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
        query_override: Option<&str>,
        force_random: bool,
    ) -> Result<WallpaperPage, PluginError> {
        let (mode, _) = selection(&request.config, query_override)?;
        parse_response(request, response, &mode, force_random)
    }

    fn build_request(
        &self,
        request: &SourceRequest,
        query_override: Option<&str>,
        force_random: bool,
    ) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(&request.config)?;
        let (mode, identifier) = selection(&request.config, query_override)?;
        let random = force_random || mode == "random";
        let path = match if random { "random" } else { mode.as_str() } {
            "random" => "/photos/random".to_owned(),
            "search" => "/search/photos".to_owned(),
            "user" => format!("/users/{identifier}/photos"),
            "collection" => format!("/collections/{identifier}/photos"),
            "topic" => format!("/topics/{identifier}/photos"),
            _ => "/photos".to_owned(),
        };
        let has_key = has_access_key(&request.config);
        let base = if has_key {
            OFFICIAL_UNSPLASH_API_BASE
        } else {
            STILL_UNSPLASH_RELAY_BASE
        };
        let mut url = Url::parse(&format!("{base}{path}")).unwrap();
        let page = if random {
            1
        } else {
            page_number(request.cursor.as_deref())?
        };
        {
            let mut pairs = url.query_pairs_mut();
            if random {
                pairs
                    .append_pair("count", &request.limit.clamp(1, 30).to_string())
                    .append_pair("orientation", "landscape")
                    .append_pair(
                        "content_filter",
                        value(&request.config, "content_filter", "high"),
                    );
                if !identifier.is_empty() {
                    let filter = match mode.as_str() {
                        "user" => "username",
                        "collection" => "collections",
                        "topic" => "topics",
                        _ => "query",
                    };
                    pairs.append_pair(filter, &identifier);
                }
            } else {
                pairs
                    .append_pair("page", &page.to_string())
                    .append_pair("per_page", &request.limit.clamp(1, 30).to_string());
                if matches!(mode.as_str(), "topic" | "latest") {
                    pairs.append_pair("order_by", value(&request.config, "order_by", "popular"));
                }
                if matches!(mode.as_str(), "topic" | "user" | "collection") {
                    pairs.append_pair("orientation", "landscape");
                }
                if mode == "search" {
                    pairs
                        .append_pair("query", &identifier)
                        .append_pair("orientation", "landscape")
                        .append_pair(
                            "content_filter",
                            value(&request.config, "content_filter", "high"),
                        );
                }
            }
        }
        let mut headers = BTreeMap::from([("Accept".into(), "application/json".into())]);
        let credential_injections = if has_key {
            headers.insert("Accept-Version".into(), "v1".into());
            vec![CredentialInjection {
                config_key: "access_key".into(),
                target: CredentialTarget::Header {
                    name: "Authorization".into(),
                    prefix: "Client-ID ".into(),
                },
                required: true,
            }]
        } else {
            Vec::new()
        };
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers,
            form_fields: BTreeMap::new(),
            max_response_bytes: 4 * 1024 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections,
        })
    }
}

fn has_access_key(config: &BTreeMap<String, serde_json::Value>) -> bool {
    !value(config, "access_key", "").trim().is_empty()
}

fn selection(
    config: &BTreeMap<String, serde_json::Value>,
    query_override: Option<&str>,
) -> Result<(String, String), PluginError> {
    let mut mode = if query_override.is_some() {
        "search"
    } else {
        value(config, "mode", "topic")
    }
    .to_owned();
    let default_identifier = if mode == "topic" { "wallpapers" } else { "" };
    let raw = query_override
        .unwrap_or_else(|| value(config, "identifier", default_identifier))
        .trim();
    let mut identifier = if raw.is_empty() && mode == "topic" {
        "wallpapers".to_owned()
    } else {
        raw.to_owned()
    };
    if raw.contains("://") {
        let invalid = || {
            PluginError::InvalidConfig(
                "Use an Unsplash user, collection, topic or photo-search page URL".into(),
            )
        };
        let url = Url::parse(raw).map_err(|_| invalid())?;
        if url.scheme() != "https"
            || !matches!(url.host_str(), Some("unsplash.com" | "www.unsplash.com"))
            || !url.username().is_empty()
            || url.password().is_some()
            || url.port().is_some()
        {
            return Err(invalid());
        }
        let segments: Vec<_> = url
            .path_segments()
            .ok_or_else(invalid)?
            .filter(|part| !part.is_empty())
            .collect();
        let (kind, encoded) = match segments.as_slice() {
            [user] | [user, "photos"] if user.starts_with('@') => ("user", &user[1..]),
            ["collections", id] | ["collections", id, _] => ("collection", *id),
            ["t", slug] => ("topic", *slug),
            ["s", "photos", query] => ("search", *query),
            _ => return Err(invalid()),
        };
        mode = kind.into();
        identifier = percent_encoding::percent_decode_str(encoded)
            .decode_utf8()
            .map_err(|_| invalid())?
            .into_owned();
    } else if mode == "user" {
        identifier = identifier.trim_start_matches('@').into();
    }
    if matches!(mode.as_str(), "search" | "user" | "collection" | "topic") && identifier.is_empty()
    {
        return Err(PluginError::InvalidConfig(
            "identifier is required for this mode".into(),
        ));
    }
    if matches!(mode.as_str(), "user" | "collection" | "topic")
        && !identifier
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
    {
        return Err(PluginError::InvalidConfig(
            "identifier contains unsupported characters".into(),
        ));
    }
    Ok((mode, identifier))
}

fn value<'a>(
    config: &'a BTreeMap<String, serde_json::Value>,
    key: &str,
    default: &'a str,
) -> &'a str {
    config
        .get(key)
        .and_then(serde_json::Value::as_str)
        .unwrap_or(default)
}

#[cfg(test)]
mod tests;
