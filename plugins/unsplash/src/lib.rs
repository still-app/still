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
            title: text(
                "Picsum catalogue / authorized Unsplash API",
                "Picsum 图库 / 获准的 Unsplash API",
            ),
            steps: vec![
                text(
                    "Without a key, this plugin reads the independent Lorem Picsum catalogue of Unsplash photos. It supports catalogue browsing and random selection, not current Unsplash latest listings or keyword search.",
                    "免密钥时连接独立的 Lorem Picsum 图库，提供来自 Unsplash 的照片目录与随机浏览，不提供 Unsplash 实时最新图片或关键词搜索。",
                ),
                text(
                    "Optional: if you have separate Unsplash authorization covering this application's wallpaper use and its Access Key, enter it in source settings to enable official api.unsplash.com search, topics, collections, and photographer feeds.",
                    "可选：如果你已获得覆盖本应用壁纸用途的 Unsplash 单独授权及 Access Key，可在来源设置中填入以启用官方 api.unsplash.com 搜索、主题、合集与摄影师列表。",
                ),
                text(
                    "Official Unsplash API responses automatically preserve photographer attribution links with UTM parameters and API download tracking.",
                    "使用官方 Unsplash API 时，会自动保留带 UTM 参数的摄影师署名链接与下载追踪请求。",
                ),
            ],
            links: vec![
                SourceSetupLink {
                    label: text("Lorem Picsum documentation", "Lorem Picsum 文档"),
                    url: Url::parse("https://picsum.photos/").unwrap(),
                },
                SourceSetupLink {
                    label: text("Current API guidelines", "当前 API 指南"),
                    url: Url::parse(
                        "https://help.unsplash.com/en/articles/2511245-unsplash-api-guidelines",
                    )
                    .unwrap(),
                },
                SourceSetupLink {
                    label: text("Unsplash website", "Unsplash 官网"),
                    url: Url::parse("https://unsplash.com/").unwrap(),
                },
                SourceSetupLink {
                    label: text("Already authorized applications", "已获授权的应用"),
                    url: Url::parse("https://unsplash.com/oauth/applications").unwrap(),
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
            "Curated Unsplash photos via open Picsum feed or official Unsplash API v1 with optional Access Key",
            [
                "picsum.photos",
                "fastly.picsum.photos",
                "api.unsplash.com",
                "images.unsplash.com",
                "unsplash.com",
            ],
        );
        manifest.documentation_url = Url::parse("https://unsplash.com/documentation").ok();
        manifest.network = NetworkPolicy {
            requests_per_minute: 90,
            max_concurrent_requests: 4,
            timeout_seconds: 20,
            max_retries: 1,
        };
        manifest
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                ConfigField {
                    key: "mode".into(),
                    label: "Source mode".into(),
                    description: Some(
                        "Without a key: Picsum catalogue or random photos. Search, User, Collection and Topic require an official key authorized for this use"
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: [
                            ("latest", "Picsum catalogue / official latest"),
                            ("random", "Random"),
                            ("search", "Search"),
                            ("user", "User"),
                            ("collection", "Collection"),
                            ("topic", "Topic"),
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
                    label: "Query or identifier".into(),
                    description: Some(
                        "Official API only: keyword, username, collection ID, topic slug or Unsplash page URL; unused by the Picsum catalogue"
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text {
                        default: Some("nature".into()),
                    },
                },
                ConfigField {
                    key: "content_filter".into(),
                    label: "Content filter".into(),
                    description: Some("Official search/random only; Picsum does not supply content ratings or this filter".into()),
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
                    label: "Unsplash access key (optional)".into(),
                    description: Some(
                        "Optional. Leave blank to browse curated Unsplash photos via Picsum; supply a key for official api.unsplash.com access"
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
        let mode = value(config, "mode", "latest");
        if !matches!(
            mode,
            "latest" | "random" | "search" | "user" | "collection" | "topic"
        ) {
            return Err(PluginError::InvalidConfig(
                "unsupported Unsplash mode".into(),
            ));
        }
        if !matches!(value(config, "content_filter", "high"), "high" | "low") {
            return Err(PluginError::InvalidConfig(
                "unsupported content filter".into(),
            ));
        }
        if has_access_key(config) {
            if matches!(mode, "search" | "user" | "collection" | "topic")
                && value(config, "identifier", "").trim().is_empty()
            {
                return Err(PluginError::InvalidConfig(
                    "identifier is required for this mode".into(),
                ));
            }
            selection(config, None)?;
        } else if matches!(mode, "search" | "user" | "collection" | "topic") {
            return Err(PluginError::InvalidConfig(
                "Official Unsplash search/user/collection/topic requires an Access Key authorized for this use; keyless Picsum only supports catalogue and random browsing"
                    .into(),
            ));
        }
        Ok(())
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
        if !has_access_key(config)
            || item
                .metadata
                .get("unsplash.provider")
                .and_then(serde_json::Value::as_str)
                == Some("picsum")
        {
            return Ok(None);
        }
        let url = item
            .metadata
            .get("unsplash.download_location")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| {
                PluginError::InvalidResponse("missing Unsplash download location".into())
            })?;
        let url =
            Url::parse(url).map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        Ok(Some(HostHttpRequest {
            method: HttpMethod::Get,
            url,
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
        let has_key = has_access_key(&request.config);
        let (mode, query) = if has_key {
            selection(&request.config, query_override)?
        } else {
            let mode = if query_override.is_some() {
                "search"
            } else {
                value(&request.config, "mode", "latest")
            }
            .to_owned();
            let query = query_override
                .unwrap_or_else(|| value(&request.config, "identifier", ""))
                .trim()
                .to_owned();
            (mode, query)
        };
        parse_response(request, response, &mode, &query, has_key, force_random)
    }

    fn build_request(
        &self,
        request: &SourceRequest,
        query_override: Option<&str>,
        force_random: bool,
    ) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(&request.config)?;
        if !has_access_key(&request.config) {
            return build_picsum_request(request, query_override, force_random);
        }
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
        let mut url = Url::parse("https://api.unsplash.com")
            .unwrap()
            .join(&path)
            .unwrap();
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
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([
                ("Accept".into(), "application/json".into()),
                ("Accept-Version".into(), "v1".into()),
            ]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 4 * 1024 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: vec![CredentialInjection {
                config_key: "access_key".into(),
                target: CredentialTarget::Header {
                    name: "Authorization".into(),
                    prefix: "Client-ID ".into(),
                },
                required: true,
            }],
        })
    }
}

pub(crate) fn parse_picsum_cursor(cursor: Option<&str>) -> Result<(u32, usize), PluginError> {
    let Some(raw) = cursor.map(str::trim).filter(|value| !value.is_empty()) else {
        // Skip Picsum page 1 (IDs 0..99), which is dominated by repetitive
        // 2013 commercial laptop/desk stock photos, and start on curated
        // landscape photography from page 2 onward.
        return Ok((2, 0));
    };
    if let Some((page_str, offset_str)) = raw.split_once(':') {
        let page = page_str
            .parse::<u32>()
            .ok()
            .filter(|value| *value >= 1)
            .ok_or_else(|| PluginError::InvalidConfig("invalid cursor page".into()))?;
        let offset = offset_str
            .parse::<usize>()
            .map_err(|_| PluginError::InvalidConfig("invalid cursor offset".into()))?;
        return Ok((page, offset));
    }
    let logical_page = page_number(Some(raw))?;
    Ok((logical_page.saturating_add(1), 0))
}

fn build_picsum_request(
    request: &SourceRequest,
    query_override: Option<&str>,
    force_random: bool,
) -> Result<HostHttpRequest, PluginError> {
    let mode = if query_override.is_some() {
        "search"
    } else {
        value(&request.config, "mode", "latest")
    };
    if query_override.is_some() || !matches!(mode, "latest" | "random") {
        return Err(PluginError::InvalidConfig("Picsum does not provide keyword search; configure an authorized official Unsplash API connection for search".into()));
    }
    let random = force_random || mode == "random";
    let page = if random {
        // Curated pages 2..=10 contain ~900 diverse high-res Unsplash photos.
        ((request.context.random_seed % 9) + 2) as u32
    } else {
        parse_picsum_cursor(request.cursor.as_deref())?.0
    };
    let mut url = Url::parse("https://picsum.photos/v2/list").unwrap();
    url.query_pairs_mut()
        .append_pair("page", &page.to_string())
        .append_pair("limit", "100");
    Ok(HostHttpRequest {
        method: HttpMethod::Get,
        url,
        headers: BTreeMap::from([("Accept".into(), "application/json".into())]),
        form_fields: BTreeMap::new(),
        max_response_bytes: 2 * 1024 * 1024,
        network_scope: NetworkScope::DeclaredHost,
        credential_injections: Vec::new(),
    })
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
        value(config, "mode", "latest")
    }
    .to_owned();
    let raw = query_override
        .unwrap_or_else(|| value(config, "identifier", ""))
        .trim();
    let mut identifier = raw.to_owned();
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
