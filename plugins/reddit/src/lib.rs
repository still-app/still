mod archive;
mod parser;

use std::collections::BTreeMap;

use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    AuthorizationDescriptor, CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind,
    ConfigSchema, ConfigUiSchema, CredentialInjection, CredentialRefresh, CredentialTarget,
    HostHttpRequest, HostHttpResponse, HttpMethod, NetworkPolicy, NetworkScope, PluginError,
    PluginManifest, SelectOption, SourceCapabilities, SourcePlugin, SourceRequest, WallpaperPage,
    ensure_success,
};

use parser::parse_listing_body;

const DEFAULT_SUBREDDIT: &str = "EarthPorn";

#[derive(Debug, Default)]
pub struct RedditPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(RedditPlugin);

impl SourcePlugin for RedditPlugin {
    fn setup_guide(&self) -> Option<wallpaper_plugin_sdk::SourceSetupGuide> {
        use wallpaper_plugin_sdk::{SourceSetupGuide, SourceSetupLink};
        let text = |en: &str, zh: &str| {
            BTreeMap::from([("en".into(), en.into()), ("zh".into(), zh.into())])
        };
        Some(SourceSetupGuide {
            title: text("Connect Reddit (optional OAuth)", "连接 Reddit（可选 OAuth）"),
            steps: vec![
                text(
                    "The default connection uses the independent Arctic Shift archive without credentials. It provides chronological archived posts, not Reddit hot/top rankings, and may be unavailable or delayed.",
                    "默认免凭据连接独立的 Arctic Shift 归档，仅提供按时间排列的归档帖子，不等于 Reddit 热门榜；可能延迟或暂时不可用。",
                ),
                text(
                    "Optional: if you have an approved Reddit API application, enter its client ID and client secret (or an existing OAuth access token) to query oauth.reddit.com directly with hot/top sorting.",
                    "可选：如果你有获批的 Reddit API 应用，可填写 client ID 和 client secret（或已有 OAuth access token）以直接访问 oauth.reddit.com 并使用 hot/top 排序。",
                ),
                text(
                    "Save and Test connection. Still renews application-only OAuth tokens automatically when configured. Credentials stay locally on your device and are never uploaded to Still servers.",
                    "保存并“测试连接”。配置后，Still 会在本地自动续期应用 OAuth 令牌；个人凭据仅保存在本地设备，绝不会上传到 Still 服务器。",
                ),
            ],
            links: vec![
                SourceSetupLink { label: text("Arctic Shift API / limitations", "Arctic Shift API 与限制"),
                    url: Url::parse("https://github.com/ArthurHeitmann/arctic_shift/blob/master/api/README.md").unwrap() },
                SourceSetupLink { label: text("Arctic Shift service status", "Arctic Shift 服务状态"),
                    url: Url::parse("https://status.arctic-shift.photon-reddit.com/").unwrap() },
                SourceSetupLink {
                    label: text("API access requirements", "API 访问申请"),
                    url: Url::parse("https://support.reddithelp.com/hc/en-us/articles/14945211791892-Reddit-API-Access").unwrap(),
                },
                SourceSetupLink {
                    label: text("Get Reddit OAuth App", "申请 Reddit 应用凭据"),
                    url: Url::parse("https://www.reddit.com/prefs/apps").unwrap(),
                },
                SourceSetupLink {
                    label: text("OAuth documentation", "OAuth 文档"),
                    url: Url::parse("https://github.com/reddit-archive/reddit/wiki/OAuth2#application-only-oauth").unwrap(),
                },
                SourceSetupLink {
                    label: text("Still credentials guide", "Still 凭据获取指南"),
                    url: Url::parse("https://still.numolen.com/docs/guides/source-credentials/#reddit").unwrap(),
                },
            ],
            credential_groups: Vec::new(),
        })
    }

    fn content_schema(&self) -> ConfigSchema {
        let mut schema = self.config_schema();
        schema.fields.retain(|field| {
            matches!(
                field.key.as_str(),
                "source_type" | "name" | "sort" | "period" | "allow_nsfw"
            )
        });
        schema
    }

    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.reddit",
            "Reddit",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Reddit image listings via public Arctic Shift archive or optional OAuth2 API",
            [
                "arctic-shift.photon-reddit.com",
                "oauth.reddit.com",
                "www.reddit.com",
                "i.redd.it",
                "preview.redd.it",
                "i.imgur.com",
            ],
        );
        manifest.documentation_url = Url::parse("https://www.reddit.com/dev/api/").ok();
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
                    key: "source_type".into(),
                    label: "Source type".into(),
                    description: None,
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "subreddit".into(),
                                label: "Subreddit".into(),
                            },
                            SelectOption {
                                value: "user".into(),
                                label: "User submissions".into(),
                            },
                        ],
                    },
                },
                ConfigField {
                    key: "name".into(),
                    label: "Subreddit or username".into(),
                    description: Some("Defaults to EarthPorn; archive mode accepts one subreddit or user per content definition".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text {
                        default: Some(DEFAULT_SUBREDDIT.into()),
                    },
                },
                ConfigField {
                    key: "sort".into(),
                    label: "Sort".into(),
                    description: Some("Archive: new only. Hot/top require an authorized official OAuth connection".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: ["new", "hot", "top"]
                            .into_iter()
                            .map(|value| SelectOption {
                                value: value.into(),
                                label: value.into(),
                            })
                            .collect(),
                    },
                },
                ConfigField {
                    key: "period".into(),
                    label: "Top period".into(),
                    description: Some("Applies only to official OAuth top listings".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: ["day", "week", "month", "year", "all"]
                            .into_iter()
                            .map(|value| SelectOption {
                                value: value.into(),
                                label: value.into(),
                            })
                            .collect(),
                    },
                },
                ConfigField {
                    key: "allow_nsfw".into(),
                    label: "Allow NSFW".into(),
                    description: None,
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Toggle { default: false },
                },
                ConfigField {
                    key: "oauth_token".into(),
                    label: "OAuth access token (optional)".into(),
                    description: Some(
                        "Leave empty for zero-config public browsing, or supply an OAuth token for oauth.reddit.com"
                            .into(),
                    ),
                    required: false,
                    sensitive: true,
                    kind: ConfigFieldKind::SecretReference,
                },
                ConfigField {
                    key: "client_id".into(),
                    label: "OAuth client ID".into(),
                    description: Some(
                        "Optional application client ID; use with client secret to obtain and renew an OAuth token"
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text { default: None },
                },
                ConfigField {
                    key: "client_secret".into(),
                    label: "OAuth client secret".into(),
                    description: Some("Stored in this source instance only".into()),
                    required: false,
                    sensitive: true,
                    kind: ConfigFieldKind::SecretReference,
                },
                ConfigField {
                    key: "oauth_refresh_token".into(),
                    label: "OAuth refresh token".into(),
                    description: Some(
                        "Optional for user-authorized tokens; application-only authorization does not need it"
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
                CardConfigItem::new("source_type", CardFieldWidth::Half),
                CardConfigItem::new("name", CardFieldWidth::Half),
                CardConfigItem::new("sort", CardFieldWidth::Half),
                CardConfigItem::new("period", CardFieldWidth::Half),
                CardConfigItem::new("allow_nsfw", CardFieldWidth::Full),
                CardConfigItem::new("oauth_token", CardFieldWidth::Full),
                CardConfigItem::new("client_id", CardFieldWidth::Full),
                CardConfigItem::new("client_secret", CardFieldWidth::Half),
                CardConfigItem::new("oauth_refresh_token", CardFieldWidth::Half),
            ],
        }
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities {
            list: true,
            ..Default::default()
        }
    }

    fn authorization(&self) -> Option<AuthorizationDescriptor> {
        Some(AuthorizationDescriptor {
            access_credential_key: "oauth_token".into(),
            refresh_before_seconds: 300,
        })
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        if !matches!(
            value(config, "source_type", "subreddit"),
            "subreddit" | "user"
        ) || !matches!(value(config, "sort", "new"), "hot" | "new" | "top")
            || !matches!(
                value(config, "period", "week"),
                "day" | "week" | "month" | "year" | "all"
            )
        {
            return Err(PluginError::InvalidConfig(
                "unsupported Reddit source, sorting or time range".into(),
            ));
        }
        let names = resolve_names(config)?;
        if value(config, "source_type", "subreddit") == "user" && names.len() != 1 {
            return Err(PluginError::InvalidConfig(
                "Use one user per content definition".into(),
            ));
        }
        if !has_official_configuration(config) {
            if names.len() != 1 {
                return Err(PluginError::InvalidConfig("Arctic Shift accepts one subreddit or author per content; add independent content definitions for more".into()));
            }
            if value(config, "sort", "new") != "new" {
                return Err(PluginError::InvalidConfig("Arctic Shift supports chronological new listings only; hot/top require an authorized official Reddit OAuth connection".into()));
            }
        }
        Ok(())
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(&request.config)?;
        let names = resolve_names(&request.config)?;
        let source_type = value(&request.config, "source_type", "subreddit");
        if has_oauth_token(&request.config) {
            return build_oauth_request(request, source_type, &names.join("+"));
        }
        if has_official_configuration(&request.config) {
            return Err(PluginError::InvalidConfig("Complete the configured official application authorization before fetching; the archive was not substituted".into()));
        }
        archive::build(request, source_type, &names[0])
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        let is_oauth = has_oauth_token(&request.config);
        if !is_oauth && matches!(response.status, 502 | 503 | 530) {
            return Err(PluginError::InvalidResponse(format!(
                "Arctic Shift third-party archive is temporarily unavailable (HTTP {}); retry later. This is not a missing-credentials error and no alternate provider was selected.",
                response.status
            )));
        }
        ensure_success(&response)?;
        let allow_nsfw = request
            .config
            .get("allow_nsfw")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false);
        parse_listing_body(&response.body, allow_nsfw, is_oauth, request)
    }

    fn build_authorization_refresh_request(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Option<HostHttpRequest>, PluginError> {
        if ["client_id", "client_secret"]
            .into_iter()
            .any(|key| value(config, key, "").trim().is_empty())
        {
            return Ok(None);
        }
        let refresh = !value(config, "oauth_refresh_token", "").trim().is_empty();
        let mut request = HostHttpRequest {
            method: HttpMethod::Post,
            url: Url::parse("https://www.reddit.com/api/v1/access_token").unwrap(),
            headers: BTreeMap::from([
                ("Accept".into(), "application/json".into()),
                ("User-Agent".into(), user_agent()),
            ]),
            form_fields: BTreeMap::from([(
                "grant_type".into(),
                if refresh {
                    "refresh_token"
                } else {
                    "client_credentials"
                }
                .into(),
            )]),
            max_response_bytes: 512 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: vec![CredentialInjection {
                config_key: "client_secret".into(),
                target: CredentialTarget::BasicPassword {
                    username_config_key: "client_id".into(),
                },
                required: true,
            }],
        };
        if refresh {
            request.credential_injections.push(CredentialInjection {
                config_key: "oauth_refresh_token".into(),
                target: CredentialTarget::Form {
                    name: "refresh_token".into(),
                },
                required: true,
            });
        }
        Ok(Some(request))
    }

    fn parse_authorization_refresh_response(
        &self,
        response: HostHttpResponse,
    ) -> Result<CredentialRefresh, PluginError> {
        ensure_success(&response)?;
        let response: OAuthRefreshResponse = serde_json::from_slice(&response.body)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        Ok(CredentialRefresh {
            access_token: response.access_token,
            expires_in_seconds: response.expires_in,
        })
    }
}

fn build_oauth_request(
    request: &SourceRequest,
    source_type: &str,
    name: &str,
) -> Result<HostHttpRequest, PluginError> {
    let sort = value(&request.config, "sort", "new");
    let path = if source_type == "user" {
        format!("/user/{name}/submitted")
    } else {
        format!("/r/{name}/{sort}")
    };
    let mut url = Url::parse("https://oauth.reddit.com")
        .unwrap()
        .join(&path)
        .unwrap();
    url.query_pairs_mut()
        .append_pair("raw_json", "1")
        .append_pair("limit", &request.limit.clamp(1, 100).to_string());
    if source_type == "user" {
        url.query_pairs_mut().append_pair("sort", sort);
    }
    if sort == "top" {
        url.query_pairs_mut()
            .append_pair("t", value(&request.config, "period", "week"));
    }
    if let Some(cursor) = &request.cursor {
        url.query_pairs_mut().append_pair("after", cursor);
    }
    Ok(HostHttpRequest {
        method: HttpMethod::Get,
        url,
        headers: BTreeMap::from([
            ("Accept".into(), "application/json".into()),
            ("User-Agent".into(), user_agent()),
        ]),
        form_fields: BTreeMap::new(),
        max_response_bytes: 4 * 1024 * 1024,
        network_scope: NetworkScope::DeclaredHost,
        credential_injections: vec![CredentialInjection {
            config_key: "oauth_token".into(),
            target: CredentialTarget::Header {
                name: "Authorization".into(),
                prefix: "Bearer ".into(),
            },
            required: true,
        }],
    })
}

fn resolve_names(config: &BTreeMap<String, serde_json::Value>) -> Result<Vec<String>, PluginError> {
    let raw = config
        .get("name")
        .or_else(|| config.get("subreddit"))
        .and_then(serde_json::Value::as_str)
        .map(str::trim)
        .unwrap_or("");
    if raw.is_empty() {
        return Ok(vec![DEFAULT_SUBREDDIT.to_owned()]);
    }
    let mut names = Vec::new();
    for part in raw.split([',', '+']) {
        let part = part.trim();
        if part.is_empty() {
            continue;
        }
        let cleaned = part
            .trim_start_matches('/')
            .strip_prefix("r/")
            .or_else(|| part.trim_start_matches('/').strip_prefix("u/"))
            .unwrap_or(part)
            .trim_matches('/');
        if cleaned.is_empty()
            || !cleaned
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
        {
            return Err(PluginError::InvalidConfig(
                "name may contain only letters, digits, underscore and hyphen".into(),
            ));
        }
        names.push(cleaned.to_owned());
    }
    if names.is_empty() {
        return Ok(vec![DEFAULT_SUBREDDIT.to_owned()]);
    }
    Ok(names)
}

fn has_official_configuration(config: &BTreeMap<String, serde_json::Value>) -> bool {
    has_oauth_token(config)
        || ["client_id", "client_secret"]
            .iter()
            .all(|key| !value(config, key, "").trim().is_empty())
}

fn has_oauth_token(config: &BTreeMap<String, serde_json::Value>) -> bool {
    !value(config, "oauth_token", "").trim().is_empty()
}

fn user_agent() -> String {
    format!(
        "desktop:org.wallpaper.source.reddit:{}",
        env!("CARGO_PKG_VERSION")
    )
}

#[derive(Debug, Deserialize)]
struct OAuthRefreshResponse {
    access_token: String,
    expires_in: u64,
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
