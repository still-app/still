use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Deserializer};
use url::Url;
use wallpaper_plugin_sdk::{
    Author, CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema,
    ConfigUiSchema, ContentRating, CredentialInjection, CredentialTarget, HostHttpRequest,
    HostHttpResponse, HttpMethod, NetworkPolicy, NetworkScope, PluginError, PluginManifest,
    SelectOption, SourceCapabilities, SourcePlugin, SourceRequest, WallpaperItem, WallpaperPage,
    WallpaperVariant, deterministic_shuffle, ensure_success, page_number,
};

#[derive(Debug, Default)]
pub struct WallhavenPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(WallhavenPlugin);

impl SourcePlugin for WallhavenPlugin {
    fn setup_guide(&self) -> Option<wallpaper_plugin_sdk::SourceSetupGuide> {
        use wallpaper_plugin_sdk::{SourceSetupGuide, SourceSetupLink};
        let text = |en: &str, zh: &str| {
            BTreeMap::from([("en".into(), en.into()), ("zh".into(), zh.into())])
        };
        Some(SourceSetupGuide {
            title: text("Wallhaven API key (optional)", "Wallhaven API 密钥（可选）"),
            steps: vec![
                text(
                    "Safe and Sketchy Wallhaven results work immediately without an API key.",
                    "无需 API 密钥即可直接浏览和搜索 Wallhaven 的常规与轻度分级壁纸。",
                ),
                text(
                    "Optional: sign in to Wallhaven and copy your personal API key from Account settings to unlock NSFW filters or private collections. Local keys stay on this device and are never uploaded to Still servers.",
                    "可选：如需访问 NSFW 筛选或私人收藏，请登录 Wallhaven 账号设置页复制你的个人 API Key；密钥仅保存在本地设备，绝不会上传到 Still 服务器。",
                ),
            ],
            links: vec![
                SourceSetupLink {
                    label: text("Get Wallhaven API Key", "获取 Wallhaven API Key"),
                    url: Url::parse("https://wallhaven.cc/settings/account").unwrap(),
                },
                SourceSetupLink {
                    label: text("Wallhaven API documentation", "Wallhaven API 文档"),
                    url: Url::parse("https://wallhaven.cc/help/api").unwrap(),
                },
                SourceSetupLink {
                    label: text("Still credentials guide", "Still 凭据获取指南"),
                    url: Url::parse(
                        "https://still.numolen.com/docs/guides/source-credentials/#wallhaven",
                    )
                    .unwrap(),
                },
            ],
            credential_groups: Vec::new(),
        })
    }

    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.wallhaven",
            "Wallhaven",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Search Wallhaven with explicit category, purity and resolution filters",
            ["wallhaven.cc", "w.wallhaven.cc", "th.wallhaven.cc"],
        );
        manifest.documentation_url =
            Url::parse("https://still.numolen.com/docs/guides/source-credentials/#wallhaven").ok();
        manifest.network = NetworkPolicy {
            requests_per_minute: 45,
            max_concurrent_requests: 4,
            timeout_seconds: 20,
            max_retries: 2,
        };
        manifest
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                ConfigField {
                    key: "preset".into(),
                    label: "Curated preset".into(),
                    description: Some(
                        "Applied when Keywords is empty; excludes anime, digital art, neon/cyberpunk, toys, military, and sensitive political tags.".into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "humanistic".into(),
                                label: "Humanistic & Film".into(),
                            },
                            SelectOption {
                                value: "street_monochrome".into(),
                                label: "Monochrome & Street".into(),
                            },
                            SelectOption {
                                value: "nature_film".into(),
                                label: "Atmospheric Landscapes".into(),
                            },
                            SelectOption {
                                value: "custom".into(),
                                label: "Custom (Keywords / All)".into(),
                            },
                        ],
                    },
                },
                text("query", "Keywords, tag query or Wallhaven search URL", None),
                select(
                    "sorting",
                    "Sorting",
                    &[
                        ("favorites", "Favorites"),
                        ("toplist", "Top"),
                        ("date_added", "Latest"),
                        ("random", "Random"),
                        ("relevance", "Relevance"),
                        ("views", "Views"),
                        ("hot", "Hot"),
                    ],
                ),
                select(
                    "categories",
                    "Categories",
                    &[
                        ("100", "General"),
                        ("111", "All"),
                        ("010", "Anime"),
                        ("001", "People"),
                    ],
                ),
                select(
                    "purity",
                    "Purity",
                    &[("100", "Safe"), ("110", "Safe + Sketchy"), ("111", "All")],
                ),
                ConfigField {
                    key: "ratios".into(),
                    label: "Aspect ratio".into(),
                    description: Some("Filter desktop orientation (defaults to landscape)".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "landscape".into(),
                                label: "Landscape".into(),
                            },
                            SelectOption {
                                value: "16x9,16x10,21x9".into(),
                                label: "Widescreen".into(),
                            },
                            SelectOption {
                                value: "all".into(),
                                label: "All".into(),
                            },
                        ],
                    },
                },
                text("atleast", "Minimum resolution", Some("1920x1080")),
                ConfigField {
                    key: "api_key".into(),
                    label: "API key".into(),
                    description: Some(
                        "Required for NSFW results; stored as a secret reference".into(),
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
                CardConfigItem::new("preset", CardFieldWidth::Full),
                CardConfigItem::new("query", CardFieldWidth::Full),
                CardConfigItem::new("sorting", CardFieldWidth::Half),
                CardConfigItem::new("categories", CardFieldWidth::Half),
                CardConfigItem::new("purity", CardFieldWidth::Half),
                CardConfigItem::new("ratios", CardFieldWidth::Half),
                CardConfigItem::new("atleast", CardFieldWidth::Half),
                CardConfigItem::new("api_key", CardFieldWidth::Full),
            ],
        }
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities {
            list: true,
            search: true,
            random: true,
            resolve: true,
            ..Default::default()
        }
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        search_parameters(config, None).map(|_| ())
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        self.build_request(request, request.query.as_deref(), false)
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        parse_response(request, response, request.query.as_deref(), false)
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
        parse_response(request, response, request.query.as_deref(), false)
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
        parse_response(request, response, request.query.as_deref(), true)
    }

    fn build_resolve_request(
        &self,
        item_id: &str,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(config)?;
        let id = item_id.trim();
        if id.is_empty() || id.len() > 32 || !id.bytes().all(|byte| byte.is_ascii_alphanumeric()) {
            return Err(PluginError::InvalidConfig(
                "invalid Wallhaven wallpaper ID".into(),
            ));
        }
        let url = Url::parse(&format!("https://wallhaven.cc/api/v1/w/{id}")).unwrap();
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([
                ("Accept".into(), "application/json".into()),
                (
                    "User-Agent".into(),
                    format!("StillWallpaper/{}", env!("CARGO_PKG_VERSION")),
                ),
            ]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 1024 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: vec![CredentialInjection {
                config_key: "api_key".into(),
                target: CredentialTarget::Header {
                    name: "X-API-Key".into(),
                    prefix: String::new(),
                },
                required: false,
            }],
        })
    }

    fn parse_resolve_response(
        &self,
        _item_id: &str,
        response: HostHttpResponse,
    ) -> Result<WallpaperItem, PluginError> {
        ensure_success(&response)?;
        let payload: DetailResponse = serde_json::from_slice(&response.body)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        Ok(entry_into_item(payload.data))
    }
}

impl WallhavenPlugin {
    fn build_request(
        &self,
        request: &SourceRequest,
        query_override: Option<&str>,
        force_random: bool,
    ) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(&request.config)?;
        let mut url = Url::parse("https://wallhaven.cc/api/v1/search").unwrap();
        let mut parameters = search_parameters(&request.config, query_override)?;
        if force_random {
            parameters.insert("sorting".into(), "random".into());
            parameters.remove("seed");
        }
        let page = resolve_wallhaven_page(request, &parameters)?;
        url.query_pairs_mut()
            .extend_pairs(parameters)
            .append_pair("page", &page.to_string());
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([
                ("Accept".into(), "application/json".into()),
                (
                    "User-Agent".into(),
                    format!("StillWallpaper/{}", env!("CARGO_PKG_VERSION")),
                ),
            ]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 4 * 1024 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: vec![CredentialInjection {
                config_key: "api_key".into(),
                target: CredentialTarget::Header {
                    name: "X-API-Key".into(),
                    prefix: String::new(),
                },
                required: false,
            }],
        })
    }
}

const SAFETY_AND_QUALITY_EXCLUSIONS: &str = r#"-anime -artwork -"digital art" -illustration -cosplay -3D -CGI -render -movies -cartoon -"video games" -cyberpunk -neon -car -cars -motorcycle -lego -miniatures -toys -tank -military -war -army -soldier -politics -protest -propaganda -meme -memes -weapon -guns -computer -code -hardware -technology -model -lingerie -bikini -"Tiananmen Square""#;

fn preset_query(preset: &str) -> Result<Option<String>, PluginError> {
    match preset {
        "humanistic" => Ok(Some(format!(
            r#"("street photography"|(+photography +(monochrome|"black and white"|vintage|village|rural|alley|train|cafe|people|portrait|silhouette|rain|fog))) {SAFETY_AND_QUALITY_EXCLUSIONS}"#
        ))),
        "street_monochrome" => Ok(Some(format!(
            r#"("street photography"|(+photography +(monochrome|"black and white"|vintage|retro|alley|train|cafe|people|portrait|silhouette))) {SAFETY_AND_QUALITY_EXCLUSIONS}"#
        ))),
        "nature_film" => Ok(Some(format!(
            r#"+photography +(landscape|nature|fog|mist|snow|autumn|mountains|forest|sea|lake|village) {SAFETY_AND_QUALITY_EXCLUSIONS}"#
        ))),
        "" | "custom" => Ok(None),
        _ => Err(PluginError::InvalidConfig("invalid preset".into())),
    }
}

fn search_parameters(
    config: &BTreeMap<String, serde_json::Value>,
    query_override: Option<&str>,
) -> Result<BTreeMap<String, String>, PluginError> {
    let mut parameters: BTreeMap<String, String> = [
        ("sorting", "favorites"),
        ("order", "desc"),
        ("categories", "100"),
        ("purity", "100"),
        ("atleast", "1920x1080"),
    ]
    .into_iter()
    .map(|(key, fallback)| (key.into(), value(config, key, fallback).into()))
    .collect();
    let ratios = value(config, "ratios", "landscape").trim();
    if !ratios.is_empty() && ratios != "all" {
        parameters.insert("ratios".into(), ratios.into());
    }
    let preset = value(config, "preset", "custom").trim();
    let default_preset_query = preset_query(preset)?;
    let query = query_override
        .unwrap_or_else(|| value(config, "query", ""))
        .trim();
    if query.contains("://") {
        let invalid = || PluginError::InvalidConfig("Use a Wallhaven search or tag URL".into());
        let input = Url::parse(query).map_err(|_| invalid())?;
        if input.scheme() != "https"
            || input.host_str() != Some("wallhaven.cc")
            || !input.username().is_empty()
            || input.password().is_some()
            || input.port().is_some()
        {
            return Err(invalid());
        }
        if input.path().trim_end_matches('/') == "/search" {
            parameters.insert("q".into(), String::new());
            for (key, val) in input.query_pairs() {
                if matches!(
                    key.as_ref(),
                    "q" | "sorting"
                        | "categories"
                        | "purity"
                        | "atleast"
                        | "resolutions"
                        | "ratios"
                        | "order"
                        | "topRange"
                        | "colors"
                        | "seed"
                ) {
                    parameters.insert(key.into_owned(), val.into_owned());
                }
            }
            if parameters.contains_key("resolutions") {
                parameters.remove("atleast");
            }
        } else if let Some(tag) = input.path().trim_end_matches('/').strip_prefix("/tag/") {
            if tag.is_empty() || !tag.bytes().all(|byte| byte.is_ascii_digit()) {
                return Err(invalid());
            }
            parameters.insert("q".into(), format!("id:{tag}"));
        } else {
            return Err(invalid());
        }
    } else if !query.is_empty() {
        parameters.insert("q".into(), query.into());
    } else if let Some(preset_q) = default_preset_query {
        parameters.insert("q".into(), preset_q);
    } else {
        parameters.insert("q".into(), String::new());
    }
    for key in ["purity", "categories"] {
        let mask = &parameters[key];
        if mask.len() != 3 || mask == "000" || !mask.bytes().all(|byte| matches!(byte, b'0' | b'1'))
        {
            return Err(PluginError::InvalidConfig(format!("invalid {key} mask")));
        }
    }
    if !matches!(
        parameters["sorting"].as_str(),
        "date_added" | "relevance" | "random" | "views" | "favorites" | "toplist" | "hot"
    ) {
        return Err(PluginError::InvalidConfig("invalid sorting mode".into()));
    }
    if parameters["sorting"] == "toplist" && !parameters.contains_key("topRange") {
        parameters.insert("topRange".into(), "1y".into());
    }
    Ok(parameters)
}

#[derive(Debug, Deserialize)]
struct SearchResponse {
    data: Vec<WallhavenEntry>,
    meta: SearchMeta,
}

#[derive(Debug, Deserialize)]
struct SearchMeta {
    current_page: u32,
    last_page: u32,
}

#[derive(Debug, Deserialize)]
struct DetailResponse {
    data: WallhavenEntry,
}

#[derive(Debug, Deserialize)]
struct WallhavenEntry {
    id: String,
    url: Url,
    path: Url,
    dimension_x: u32,
    dimension_y: u32,
    file_size: u64,
    file_type: String,
    purity: String,
    category: String,
    #[serde(default)]
    source: Option<String>,
    #[serde(default)]
    views: Option<u64>,
    #[serde(default)]
    favorites: Option<u64>,
    #[serde(default, deserialize_with = "deserialize_wallhaven_time")]
    created_at: Option<DateTime<Utc>>,
    #[serde(default)]
    uploader: Option<Uploader>,
    #[serde(default)]
    tags: Vec<Tag>,
}

fn deserialize_wallhaven_time<'de, D>(deserializer: D) -> Result<Option<DateTime<Utc>>, D::Error>
where
    D: Deserializer<'de>,
{
    let value = Option::<String>::deserialize(deserializer)?;
    value
        .map(|value| {
            DateTime::parse_from_rfc3339(&value)
                .map(|date| date.with_timezone(&Utc))
                .or_else(|_| {
                    chrono::NaiveDateTime::parse_from_str(&value, "%Y-%m-%d %H:%M:%S")
                        .map(|date| date.and_utc())
                })
                .map_err(serde::de::Error::custom)
        })
        .transpose()
}

#[derive(Debug, Deserialize)]
struct Uploader {
    username: String,
}

#[derive(Debug, Deserialize)]
struct Tag {
    name: String,
}

const TOP_FAVORITES_WINDOW: u32 = 40;

fn is_curated_ranking(parameters: &BTreeMap<String, String>) -> bool {
    matches!(
        parameters.get("sorting").map(String::as_str),
        Some("favorites" | "toplist")
    ) && parameters.get("q").is_none_or(|q| q.is_empty())
}

fn parse_shuffled_cursor(cursor: &str) -> Result<Option<(u64, u32, u32, u32)>, PluginError> {
    let Some(rest) = cursor.strip_prefix("s:") else {
        return Ok(None);
    };
    let mut parts = rest.split(':');
    let invalid = || PluginError::InvalidConfig("invalid Wallhaven cursor".into());
    let seed = parts
        .next()
        .ok_or_else(invalid)?
        .parse::<u64>()
        .map_err(|_| invalid())?;
    let start = parts
        .next()
        .ok_or_else(invalid)?
        .parse::<u32>()
        .ok()
        .filter(|v| *v >= 1)
        .ok_or_else(invalid)?;
    let step = parts
        .next()
        .ok_or_else(invalid)?
        .parse::<u32>()
        .map_err(|_| invalid())?;
    let window = match parts.next() {
        Some(raw) => raw
            .parse::<u32>()
            .ok()
            .filter(|v| *v >= 1)
            .ok_or_else(invalid)?,
        None => TOP_FAVORITES_WINDOW,
    };
    if parts.next().is_some() {
        return Err(invalid());
    }
    Ok(Some((seed, start, step, window)))
}

fn page_for_step(start: u32, step: u32, window: u32) -> u32 {
    let window = window.max(1);
    if step < window {
        ((start - 1 + step) % window) + 1
    } else {
        step + 1
    }
}

fn resolve_wallhaven_page(
    request: &SourceRequest,
    parameters: &BTreeMap<String, String>,
) -> Result<u32, PluginError> {
    if let Some(cursor) = request.cursor.as_deref() {
        if let Some((_, start, step, window)) = parse_shuffled_cursor(cursor)? {
            return Ok(page_for_step(start, step, window));
        }
        return page_number(Some(cursor));
    }
    if is_curated_ranking(parameters) && request.context.random_seed != 0 {
        let start = ((request.context.random_seed % u64::from(TOP_FAVORITES_WINDOW)) as u32) + 1;
        return Ok(start);
    }
    Ok(1)
}

fn parse_response(
    request: &SourceRequest,
    response: HostHttpResponse,
    query_override: Option<&str>,
    force_random: bool,
) -> Result<WallpaperPage, PluginError> {
    ensure_success(&response)?;
    let payload: SearchResponse = serde_json::from_slice(&response.body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let parameters = search_parameters(&request.config, query_override)?;
    let curated = !force_random && is_curated_ranking(&parameters);
    let next_cursor = if let Some(cursor) = request.cursor.as_deref()
        && let Some((seed, start, step, window)) = parse_shuffled_cursor(cursor)?
    {
        let effective_window = window.min(payload.meta.last_page).max(1);
        let next_step = step + 1;
        let next_page = page_for_step(start.min(effective_window), next_step, effective_window);
        (next_step < payload.meta.last_page && next_page <= payload.meta.last_page)
            .then(|| format!("s:{seed}:{start}:{next_step}:{effective_window}"))
    } else if request.cursor.is_none()
        && curated
        && request.context.random_seed != 0
        && payload.meta.last_page > 1
    {
        let window = payload.meta.last_page.min(TOP_FAVORITES_WINDOW);
        let start = payload.meta.current_page.clamp(1, window);
        let next_page = page_for_step(start, 1, window);
        (next_page <= payload.meta.last_page)
            .then(|| format!("s:{}:{start}:1:{window}", request.context.random_seed))
    } else {
        (payload.meta.current_page < payload.meta.last_page)
            .then(|| (payload.meta.current_page + 1).to_string())
    };
    let mut entries = payload.data;
    if curated && request.context.random_seed != 0 {
        deterministic_shuffle(
            &mut entries,
            request
                .context
                .random_seed
                .wrapping_add(u64::from(payload.meta.current_page)),
        );
    }
    let items = entries
        .into_iter()
        .take(usize::from(request.limit.max(1)))
        .map(entry_into_item)
        .collect();
    Ok(WallpaperPage { items, next_cursor })
}

fn entry_into_item(entry: WallhavenEntry) -> WallpaperItem {
    let tags: Vec<String> = entry
        .tags
        .into_iter()
        .map(|tag| tag.name.trim().to_owned())
        .filter(|name| !name.is_empty())
        .collect();
    let title = build_wallhaven_title(&entry.id, &tags);
    let author = entry
        .uploader
        .map(|uploader| uploader.username.trim().to_owned())
        .filter(|username| !username.is_empty())
        .map(|username| Author {
            url: Url::parse(&format!("https://wallhaven.cc/user/{username}")).ok(),
            name: username,
        });
    let mut metadata = BTreeMap::new();
    let category = entry.category.trim();
    if !category.is_empty() {
        metadata.insert("wallhaven.category".into(), serde_json::json!(category));
    }
    if let Some(source) = entry
        .source
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        && let Ok(parsed) = Url::parse(source)
        && parsed.scheme() == "https"
    {
        metadata.insert(
            "wallhaven.source".into(),
            serde_json::json!(parsed.as_str()),
        );
    }
    if let Some(views) = entry.views {
        metadata.insert("wallhaven.views".into(), serde_json::json!(views));
    }
    if let Some(favorites) = entry.favorites {
        metadata.insert("wallhaven.favorites".into(), serde_json::json!(favorites));
    }
    WallpaperItem {
        id: entry.id,
        title: Some(title),
        description: None,
        author,
        source_page_url: entry.url,
        license: None,
        attribution: None,
        published_at: entry.created_at,
        tags,
        content_rating: match entry.purity.as_str() {
            "sfw" => ContentRating::Safe,
            "sketchy" => ContentRating::Sketchy,
            "nsfw" => ContentRating::Adult,
            _ => ContentRating::Unknown,
        },
        location: None,
        variants: vec![WallpaperVariant {
            url: entry.path,
            mime_type: Some(entry.file_type),
            width: Some(entry.dimension_x),
            height: Some(entry.dimension_y),
            file_size: Some(entry.file_size),
            checksum: None,
        }],
        metadata,
    }
}

fn is_generic_wallhaven_tag(tag: &str) -> bool {
    matches!(
        tag.to_ascii_lowercase().as_str(),
        "photography"
            | "general"
            | "wallpaper"
            | "wallpapers"
            | "simple background"
            | "hd"
            | "4k"
            | "uhd"
            | "artwork"
    )
}

fn format_wallhaven_tag(tag: &str) -> String {
    if !tag.is_ascii() || tag.bytes().any(|b| b.is_ascii_uppercase()) {
        return tag.to_owned();
    }
    tag.split_whitespace()
        .map(|word| {
            let mut chars = word.chars();
            match chars.next() {
                Some(first) => {
                    let mut titled = String::new();
                    titled.extend(first.to_uppercase());
                    titled.push_str(chars.as_str());
                    titled
                }
                None => String::new(),
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn build_wallhaven_title(id: &str, tags: &[String]) -> String {
    if tags.is_empty() {
        return format!("Wallhaven #{id}");
    }
    let filtered: Vec<&str> = tags
        .iter()
        .map(String::as_str)
        .filter(|tag| !is_generic_wallhaven_tag(tag))
        .collect();
    let chosen: Vec<&str> = if filtered.is_empty() {
        tags.iter().map(String::as_str).take(3).collect()
    } else {
        filtered.into_iter().take(3).collect()
    };
    chosen
        .into_iter()
        .map(format_wallhaven_tag)
        .collect::<Vec<_>>()
        .join(" · ")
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

fn text(key: &str, label: &str, default: Option<&str>) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: None,
        required: false,
        sensitive: false,
        kind: ConfigFieldKind::Text {
            default: default.map(Into::into),
        },
    }
}

fn select(key: &str, label: &str, values: &[(&str, &str)]) -> ConfigField {
    ConfigField {
        key: key.into(),
        label: label.into(),
        description: None,
        required: true,
        sensitive: false,
        kind: ConfigFieldKind::Select {
            options: values
                .iter()
                .map(|(value, label)| SelectOption {
                    value: (*value).into(),
                    label: (*label).into(),
                })
                .collect(),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> SourceRequest {
        SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: Some("mountains".into()),
            cursor: None,
            limit: 24,
        }
    }

    #[test]
    fn search_url_preserves_filters_but_uses_host_cursor_and_credentials() {
        let mut req = request();
        req.query = Some("https://wallhaven.cc/search?q=id%3A42&categories=010&purity=100&sorting=favorites&order=desc&resolutions=3840x2160&ratios=16x9&colors=abcdef&topRange=1M&page=99&apikey=never-copy".into());
        req.cursor = Some("2".into());
        let built = WallhavenPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["q"], "id:42");
        assert_eq!(pairs["categories"], "010");
        assert_eq!(pairs["sorting"], "favorites");
        assert_eq!(pairs["resolutions"], "3840x2160");
        assert_eq!(pairs["page"], "2");
        assert!(!pairs.contains_key("apikey"));
        assert!(!pairs.contains_key("atleast"));
        let random = WallhavenPlugin.build_random_request(&req).unwrap();
        assert_eq!(
            random
                .url
                .query_pairs()
                .find(|(key, _)| key == "sorting")
                .unwrap()
                .1,
            "random"
        );
    }

    #[test]
    fn tag_urls_and_invalid_search_urls_are_distinguished() {
        let mut req = request();
        req.query = Some("https://wallhaven.cc/tag/42".into());
        let built = WallhavenPlugin.build_search_request(&req).unwrap();
        assert_eq!(
            built
                .url
                .query_pairs()
                .find(|(key, _)| key == "q")
                .unwrap()
                .1,
            "id:42"
        );
        for input in [
            "https://wallhaven.cc/w/abc123",
            "https://wallhaven.cc.evil.test/search?q=test",
            "https://wallhaven.cc/search?categories=000",
            "https://wallhaven.cc/search?sorting=unknown",
        ] {
            req.query = Some(input.into());
            assert!(WallhavenPlugin.build_list_request(&req).is_err(), "{input}");
        }
    }

    #[test]
    fn parses_pagination_rating_and_dimensions() {
        let body = include_bytes!("../tests/fixtures/list.json");
        let page = WallhavenPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: body.to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page.next_cursor.as_deref(), Some("2"));
        assert_eq!(page.items[0].content_rating, ContentRating::Safe);
        assert_eq!(page.items[0].variants[0].width, Some(3840));
        assert_eq!(page.items[0].title.as_deref(), Some("Mountain"));
        assert_eq!(page.items[0].description, None);
        assert_eq!(page.items[0].attribution, None);
        let author = page.items[0].author.as_ref().unwrap();
        assert_eq!(author.name, "ada");
        assert_eq!(
            author.url.as_ref().map(Url::as_str),
            Some("https://wallhaven.cc/user/ada")
        );
    }

    #[test]
    fn search_response_uses_clean_id_title_without_raw_category_or_boilerplate_attribution() {
        let body = serde_json::json!({
            "data": [{
                "id": "1jjo99",
                "url": "https://wallhaven.cc/w/1jjo99",
                "path": "https://w.wallhaven.cc/full/1j/wallhaven-1jjo99.jpg",
                "dimension_x": 3000,
                "dimension_y": 2077,
                "file_size": 986903,
                "file_type": "image/jpeg",
                "purity": "sfw",
                "category": "general",
                "created_at": "2026-08-01 12:00:00"
            }],
            "meta": { "current_page": 1, "last_page": 1 }
        });
        let page = WallhavenPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: serde_json::to_vec(&body).unwrap(),
                },
            )
            .unwrap();
        assert_eq!(page.items[0].title.as_deref(), Some("Wallhaven #1jjo99"));
        assert_eq!(page.items[0].description, None);
        assert_eq!(page.items[0].attribution, None);
        assert!(page.items[0].tags.is_empty());
        assert_eq!(
            page.items[0].metadata.get("wallhaven.category"),
            Some(&serde_json::json!("general"))
        );
    }

    #[test]
    fn resolve_fetches_detail_tags_author_and_formats_descriptive_title() {
        assert!(WallhavenPlugin.capabilities().resolve);
        for bad in ["", "../etc", "abc?foo=1"] {
            assert!(
                WallhavenPlugin
                    .build_resolve_request(bad, &BTreeMap::new())
                    .is_err(),
                "{bad}"
            );
        }
        let req = WallhavenPlugin
            .build_resolve_request("4dd8o4", &BTreeMap::new())
            .unwrap();
        assert_eq!(req.url.as_str(), "https://wallhaven.cc/api/v1/w/4dd8o4");
        assert!(
            req.headers
                .get("User-Agent")
                .is_some_and(|ua| ua.starts_with("StillWallpaper/"))
        );

        let detail_body = serde_json::json!({
            "data": {
                "id": "4dd8o4",
                "url": "https://wallhaven.cc/w/4dd8o4",
                "path": "https://w.wallhaven.cc/full/4d/wallhaven-4dd8o4.jpg",
                "dimension_x": 3840,
                "dimension_y": 2160,
                "file_size": 1500000,
                "file_type": "image/jpeg",
                "purity": "sfw",
                "category": "general",
                "views": 12000,
                "favorites": 900,
                "source": "https://example.com/photo",
                "created_at": "2024-05-01 08:00:00",
                "uploader": { "username": "LucasZimmermann" },
                "tags": [
                    { "name": "photography" },
                    { "name": "street" },
                    { "name": "rain" },
                    { "name": "New Zealand" },
                    { "name": "night" }
                ]
            }
        });
        let item = WallhavenPlugin
            .parse_resolve_response(
                "4dd8o4",
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: serde_json::to_vec(&detail_body).unwrap(),
                },
            )
            .unwrap();
        assert_eq!(item.title.as_deref(), Some("Street · Rain · New Zealand"));
        assert_eq!(item.description, None);
        assert_eq!(item.attribution, None);
        assert_eq!(
            item.tags,
            vec!["photography", "street", "rain", "New Zealand", "night"]
        );
        let author = item.author.as_ref().unwrap();
        assert_eq!(author.name, "LucasZimmermann");
        assert_eq!(
            author.url.as_ref().map(Url::as_str),
            Some("https://wallhaven.cc/user/LucasZimmermann")
        );
        assert_eq!(
            item.metadata.get("wallhaven.source"),
            Some(&serde_json::json!("https://example.com/photo"))
        );
    }

    #[test]
    fn default_config_uses_user_agent_rate_limit_45_and_empty_query_for_top_shuffle() {
        let manifest = WallhavenPlugin.manifest();
        assert_eq!(manifest.network.requests_per_minute, 45);
        let query_field = WallhavenPlugin
            .config_schema()
            .fields
            .into_iter()
            .find(|f| f.key == "query")
            .unwrap();
        assert_eq!(query_field.kind, ConfigFieldKind::Text { default: None });

        let mut req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 24,
        };
        req.context.random_seed = 7;
        let built = WallhavenPlugin.build_list_request(&req).unwrap();
        assert!(
            built
                .headers
                .get("User-Agent")
                .is_some_and(|ua| ua.starts_with("StillWallpaper/"))
        );
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["q"], "");
        assert_eq!(pairs["page"], "8");
    }

    #[test]
    fn handles_empty_page_and_http_error() {
        let empty = WallhavenPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: br#"{"data":[],"meta":{"current_page":1,"last_page":1}}"#.to_vec(),
                },
            )
            .unwrap();
        assert!(empty.items.is_empty());
        assert!(matches!(
            WallhavenPlugin.parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 429,
                    content_type: None,
                    body: Vec::new(),
                }
            ),
            Err(PluginError::HttpStatus(429))
        ));
    }

    #[test]
    fn setup_guide_links_to_wallhaven_api_key_and_docs() {
        let guide = WallhavenPlugin
            .setup_guide()
            .expect("Wallhaven setup guide expected");
        assert!(
            guide
                .links
                .iter()
                .any(|link| link.url.as_str() == "https://wallhaven.cc/settings/account")
        );
        assert!(guide.links.iter().any(|link| {
            link.url.as_str()
                == "https://still.numolen.com/docs/guides/source-credentials/#wallhaven"
        }));
    }

    #[test]
    fn humanistic_preset_populates_curated_query_with_safety_exclusions() {
        let req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([("preset".into(), serde_json::json!("humanistic"))]),
            query: None,
            cursor: None,
            limit: 24,
        };
        let built = WallhavenPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        let q = &pairs["q"];
        assert!(q.contains(r#""street photography""#));
        assert!(q.contains("monochrome"));
        for excluded in [
            "-anime",
            "-lego",
            "-tank",
            "-politics",
            r#"-"Tiananmen Square""#,
            "-cyberpunk",
            "-neon",
        ] {
            assert!(q.contains(excluded), "missing exclusion {excluded}: {q}");
        }
        assert_eq!(pairs["page"], "1");
    }

    #[test]
    fn explicit_query_or_search_override_takes_precedence_over_preset() {
        let mut req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([
                ("preset".into(), serde_json::json!("humanistic")),
                ("query".into(), serde_json::json!("forest mist")),
            ]),
            query: None,
            cursor: None,
            limit: 24,
        };
        let built_from_config = WallhavenPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built_from_config.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["q"], "forest mist");

        req.query = Some("sunset mountains".into());
        let built_from_override = WallhavenPlugin.build_search_request(&req).unwrap();
        let pairs_override: BTreeMap<_, _> =
            built_from_override.url.query_pairs().into_owned().collect();
        assert_eq!(pairs_override["q"], "sunset mountains");
    }

    #[test]
    fn missing_preset_defaults_to_custom_and_invalid_preset_errors() {
        let mut req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 24,
        };
        let built = WallhavenPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["q"], "");

        req.config = BTreeMap::from([("preset".into(), serde_json::json!("unknown_preset"))]);
        assert!(WallhavenPlugin.validate_config(&req.config).is_err());
        assert!(WallhavenPlugin.build_list_request(&req).is_err());
    }

    #[test]
    fn all_curated_presets_validate_cleanly() {
        for preset in ["humanistic", "street_monochrome", "nature_film", "custom"] {
            let config = BTreeMap::from([("preset".into(), serde_json::json!(preset))]);
            assert!(WallhavenPlugin.validate_config(&config).is_ok(), "{preset}");
            let req = SourceRequest {
                context: Default::default(),
                config,
                query: None,
                cursor: None,
                limit: 24,
            };
            let built = WallhavenPlugin.build_list_request(&req).unwrap();
            let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
            if preset == "custom" {
                assert_eq!(pairs["q"], "");
            } else {
                assert!(pairs["q"].contains("-anime"), "{preset}: {}", pairs["q"]);
                assert!(
                    pairs["q"].contains(r#"-"Tiananmen Square""#),
                    "{preset}: {}",
                    pairs["q"]
                );
            }
        }
    }

    #[test]
    fn curated_shuffle_wraps_small_window_and_stops_after_last_page() {
        let make_body = |current_page: u32, last_page: u32| {
            HostHttpResponse {
                status: 200,
                content_type: Some("application/json".into()),
                body: serde_json::to_vec(&serde_json::json!({
                    "data": [{
                        "id": format!("id{current_page}"),
                        "url": format!("https://wallhaven.cc/w/id{current_page}"),
                        "path": format!("https://w.wallhaven.cc/full/aa/wallhaven-id{current_page}.jpg"),
                        "dimension_x": 1920,
                        "dimension_y": 1080,
                        "file_size": 1000,
                        "file_type": "image/jpeg",
                        "purity": "sfw",
                        "category": "general"
                    }],
                    "meta": { "current_page": current_page, "last_page": last_page }
                }))
                .unwrap(),
            }
        };
        let mut req = SourceRequest {
            context: wallpaper_plugin_sdk::SourceExecutionContext {
                random_seed: 7,
                ..Default::default()
            },
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 24,
        };
        let built1 = WallhavenPlugin.build_list_request(&req).unwrap();
        let pairs1: BTreeMap<_, _> = built1.url.query_pairs().into_owned().collect();
        assert_eq!(pairs1["page"], "8");

        // Upstream only has 5 pages total; page 3 is returned as starting point.
        let page1 = WallhavenPlugin
            .parse_list_response(&req, make_body(3, 5))
            .unwrap();
        assert_eq!(page1.next_cursor.as_deref(), Some("s:7:3:1:5"));

        let mut visited = vec![3];
        req.cursor = page1.next_cursor;
        for _ in 1..5 {
            let built = WallhavenPlugin.build_list_request(&req).unwrap();
            let page_num: u32 = built
                .url
                .query_pairs()
                .find(|(k, _)| k == "page")
                .unwrap()
                .1
                .parse()
                .unwrap();
            visited.push(page_num);
            let page = WallhavenPlugin
                .parse_list_response(&req, make_body(page_num, 5))
                .unwrap();
            req.cursor = page.next_cursor;
        }
        assert_eq!(visited, vec![3, 4, 5, 1, 2]);
        assert!(req.cursor.is_none());
    }

    #[test]
    fn non_curated_sorting_and_search_queries_keep_upstream_order_and_numeric_cursor() {
        let body = HostHttpResponse {
            status: 200,
            content_type: Some("application/json".into()),
            body: serde_json::to_vec(&serde_json::json!({
                "data": [
                    {
                        "id": "first",
                        "url": "https://wallhaven.cc/w/first",
                        "path": "https://w.wallhaven.cc/full/aa/wallhaven-first.jpg",
                        "dimension_x": 1920,
                        "dimension_y": 1080,
                        "file_size": 1000,
                        "file_type": "image/jpeg",
                        "purity": "sfw",
                        "category": "general"
                    },
                    {
                        "id": "second",
                        "url": "https://wallhaven.cc/w/second",
                        "path": "https://w.wallhaven.cc/full/aa/wallhaven-second.jpg",
                        "dimension_x": 1920,
                        "dimension_y": 1080,
                        "file_size": 1000,
                        "file_type": "image/jpeg",
                        "purity": "sfw",
                        "category": "general"
                    },
                    {
                        "id": "third",
                        "url": "https://wallhaven.cc/w/third",
                        "path": "https://w.wallhaven.cc/full/aa/wallhaven-third.jpg",
                        "dimension_x": 1920,
                        "dimension_y": 1080,
                        "file_size": 1000,
                        "file_type": "image/jpeg",
                        "purity": "sfw",
                        "category": "general"
                    }
                ],
                "meta": { "current_page": 1, "last_page": 4 }
            }))
            .unwrap(),
        };
        let req_date = SourceRequest {
            context: wallpaper_plugin_sdk::SourceExecutionContext {
                random_seed: 42,
                ..Default::default()
            },
            config: BTreeMap::from([("sorting".into(), serde_json::json!("date_added"))]),
            query: None,
            cursor: None,
            limit: 24,
        };
        let built = WallhavenPlugin.build_list_request(&req_date).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["page"], "1");
        let parsed = WallhavenPlugin
            .parse_list_response(&req_date, body.clone())
            .unwrap();
        assert_eq!(parsed.next_cursor.as_deref(), Some("2"));
        assert_eq!(
            parsed
                .items
                .iter()
                .map(|i| i.id.as_str())
                .collect::<Vec<_>>(),
            vec!["first", "second", "third"]
        );

        let req_query = SourceRequest {
            context: wallpaper_plugin_sdk::SourceExecutionContext {
                random_seed: 42,
                ..Default::default()
            },
            config: BTreeMap::from([("preset".into(), serde_json::json!("humanistic"))]),
            query: None,
            cursor: None,
            limit: 24,
        };
        let parsed_query = WallhavenPlugin
            .parse_list_response(&req_query, body)
            .unwrap();
        assert_eq!(parsed_query.next_cursor.as_deref(), Some("2"));
        assert_eq!(
            parsed_query
                .items
                .iter()
                .map(|i| i.id.as_str())
                .collect::<Vec<_>>(),
            vec!["first", "second", "third"]
        );
    }
}
