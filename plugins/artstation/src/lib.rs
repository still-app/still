mod rss;
mod trending;

use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::value::RawValue;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema,
    ConfigUiSchema, ContentRating, HostHttpRequest, HostHttpResponse, HttpMethod, NetworkPolicy,
    NetworkScope, PluginError, PluginManifest, SourceCapabilities, SourcePlugin, SourceRequest,
    WallpaperItem, WallpaperPage, WallpaperVariant, ensure_success, page_number, paginate_items,
};

// Channel 101 is ArtStation's "Environment Concept Art" channel — scenic
// widescreen environments rather than 3D character busts or horror sculpts.
const TRENDING_API_URL: &str = "https://www.artstation.com/api/v2/community/channels/projects.json";
const ENVIRONMENT_CHANNEL_ID: &str = "101";

#[derive(Debug, Default)]
pub struct ArtStationPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(ArtStationPlugin);

impl SourcePlugin for ArtStationPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.artstation",
            "ArtStation",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "ArtStation community artwork RSS feed and public artist portfolio JSON feed",
            [
                "www.artstation.com",
                "cdna.artstation.com",
                "cdnb.artstation.com",
            ],
        );
        manifest.documentation_url = Url::parse("https://www.artstation.com/tos").ok();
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
                    key: "artist".into(),
                    label: "Artist username or portfolio URL (optional)".into(),
                    description: Some(
                        "Leave empty for the ArtStation community artwork RSS feed, or enter an artist username / portfolio URL for projects.json"
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text { default: None },
                },
                ConfigField {
                    key: "allow_nsfw".into(),
                    label: "Allow adult projects".into(),
                    description: Some("Disabled by default".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Toggle { default: false },
                },
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("artist", CardFieldWidth::Full),
                CardConfigItem::new("allow_nsfw", CardFieldWidth::Full),
            ],
        }
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities {
            list: true,
            ..Default::default()
        }
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        resolve_feed_target(config).map(|_| ())
    }

    fn migrate_config(
        &self,
        from_version: u32,
        mut config: BTreeMap<String, serde_json::Value>,
    ) -> Result<BTreeMap<String, serde_json::Value>, PluginError> {
        if from_version == 1 {
            config
                .entry("allow_nsfw".into())
                .or_insert(serde_json::Value::Bool(false));
            self.validate_config(&config)?;
            Ok(config)
        } else if from_version == 2 {
            self.validate_config(&config)?;
            Ok(config)
        } else {
            Err(PluginError::UnsupportedConfigVersion(from_version))
        }
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        match resolve_feed_target(&request.config)? {
            FeedTarget::CommunityTrending => {
                let page = page_number(request.cursor.as_deref())?;
                // Over-fetch so skipping square `/assets/covers/` logo cards
                // still yields a full page of widescreen environment artwork.
                let per_page = request.limit.saturating_mul(2).clamp(20, 50);
                let mut url = Url::parse(TRENDING_API_URL).unwrap();
                url.query_pairs_mut()
                    .append_pair("channel_id", ENVIRONMENT_CHANNEL_ID)
                    .append_pair("dimension", "all")
                    .append_pair("sort_by", "trending")
                    .append_pair("page", &page.to_string())
                    .append_pair("per_page", &per_page.to_string());
                Ok(HostHttpRequest {
                    method: HttpMethod::Get,
                    url,
                    headers: BTreeMap::from([
                        ("Accept".into(), "application/json".into()),
                        (
                            "User-Agent".into(),
                            format!("Wallpaper/{} source plugin", env!("CARGO_PKG_VERSION")),
                        ),
                    ]),
                    form_fields: BTreeMap::new(),
                    max_response_bytes: 8 * 1024 * 1024,
                    network_scope: NetworkScope::DeclaredHost,
                    credential_injections: Vec::new(),
                })
            }
            FeedTarget::ArtistPortfolio(url) => Ok(HostHttpRequest {
                method: HttpMethod::Get,
                url,
                headers: BTreeMap::from([
                    ("Accept".into(), "application/json".into()),
                    (
                        "User-Agent".into(),
                        format!("Wallpaper/{} source plugin", env!("CARGO_PKG_VERSION")),
                    ),
                ]),
                form_fields: BTreeMap::new(),
                max_response_bytes: 8 * 1024 * 1024,
                network_scope: NetworkScope::SubdomainOf {
                    parent: "artstation.com".into(),
                },
                credential_injections: Vec::new(),
            }),
        }
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        ensure_success(&response)?;
        if is_xml_body(&response.body) {
            let items = rss::parse_artwork_rss(&response.body)?;
            return paginate_items(items, request);
        }
        if matches!(
            resolve_feed_target(&request.config)?,
            FeedTarget::CommunityTrending
        ) {
            return trending::parse_trending_json(request, &response.body);
        }
        parse_portfolio_json(request, &response.body)
    }
}

enum FeedTarget {
    CommunityTrending,
    ArtistPortfolio(Url),
}

fn is_xml_body(body: &[u8]) -> bool {
    body.iter()
        .find(|byte| !byte.is_ascii_whitespace())
        .is_some_and(|byte| *byte == b'<')
}

fn parse_portfolio_json(
    request: &SourceRequest,
    body: &[u8],
) -> Result<WallpaperPage, PluginError> {
    let payload: ProjectsPayload<'_> = serde_json::from_slice(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let allow_nsfw = request
        .config
        .get("allow_nsfw")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false);
    let (start_project, start_asset) = portfolio_cursor(request)?;
    let limit = usize::from(request.limit.max(1));
    let mut items = Vec::new();
    // The public feed contains the entire portfolio. Keep untouched
    // projects as borrowed JSON; decoding every URL on every page can
    // exhaust the sandbox budget before the first image is returned.
    for (project_index, raw) in payload.data.iter().enumerate().skip(start_project) {
        let project: Project = serde_json::from_str(raw.get())
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        if project.hide_as_adult && !allow_nsfw {
            continue;
        }
        let first_asset = if project_index == start_project {
            start_asset
        } else {
            0
        };
        for (asset_index, asset) in project.assets.iter().enumerate().skip(first_asset) {
            if let Some(item) = project.item_for_asset(asset) {
                items.push(item);
            }
            if items.len() == limit {
                let next_cursor = if asset_index + 1 < project.assets.len() {
                    Some(format!("asset:{project_index}:{}", asset_index + 1))
                } else if project_index + 1 < payload.data.len() {
                    Some(format!("asset:{}:0", project_index + 1))
                } else {
                    None
                };
                return Ok(WallpaperPage { items, next_cursor });
            }
        }
    }
    Ok(WallpaperPage {
        items,
        next_cursor: None,
    })
}

#[derive(Debug, Deserialize)]
struct ProjectsPayload<'a> {
    #[serde(borrow)]
    data: Vec<&'a RawValue>,
}

fn portfolio_cursor(request: &SourceRequest) -> Result<(usize, usize), PluginError> {
    if let Some(cursor) = request
        .cursor
        .as_deref()
        .and_then(|value| value.strip_prefix("asset:"))
    {
        let invalid = || PluginError::InvalidConfig("invalid portfolio cursor".into());
        let (project, asset) = cursor.split_once(':').ok_or_else(invalid)?;
        return Ok((
            project.parse().map_err(|_| invalid())?,
            asset.parse().map_err(|_| invalid())?,
        ));
    }
    // Accept page-number cursors retained from the previous plugin version.
    let page = wallpaper_plugin_sdk::page_number(request.cursor.as_deref())?;
    let project = usize::try_from(page - 1)
        .ok()
        .and_then(|page| page.checked_mul(usize::from(request.limit.max(1))))
        .ok_or_else(|| PluginError::InvalidConfig("page offset is too large".into()))?;
    Ok((project, 0))
}

#[derive(Debug, Deserialize)]
struct Project {
    id: u64,
    hash_id: String,
    title: String,
    #[serde(default)]
    description: Option<String>,
    permalink: Url,
    #[serde(default)]
    published_at: Option<DateTime<Utc>>,
    #[serde(default)]
    hide_as_adult: bool,
    user: ProjectUser,
    #[serde(default)]
    assets: Vec<ProjectAsset>,
    #[serde(default)]
    views_count: u64,
    #[serde(default)]
    likes_count: u64,
}

#[derive(Debug, Deserialize)]
struct ProjectUser {
    username: String,
    full_name: String,
}

#[derive(Debug, Deserialize)]
struct ProjectAsset {
    id: u64,
    #[serde(default)]
    is_image: bool,
    #[serde(default)]
    image_url: Option<Url>,
    #[serde(default)]
    original_url: Option<Url>,
    #[serde(default)]
    width: Option<u32>,
    #[serde(default)]
    height: Option<u32>,
}

impl Project {
    fn item_for_asset(&self, asset: &ProjectAsset) -> Option<WallpaperItem> {
        if !asset.is_image || !is_https(&self.permalink) {
            return None;
        }
        let mut variants = Vec::new();
        if let Some(original) = asset.original_url.as_ref().filter(|url| is_https(url)) {
            variants.push(WallpaperVariant {
                url: original.clone(),
                mime_type: None,
                width: asset.width,
                height: asset.height,
                file_size: None,
                checksum: None,
            });
        }
        if let Some(image) = asset.image_url.as_ref().filter(|url| is_https(url))
            && !variants.iter().any(|variant| &variant.url == image)
        {
            variants.push(WallpaperVariant {
                url: image.clone(),
                mime_type: None,
                width: asset.width,
                height: asset.height,
                file_size: None,
                checksum: None,
            });
        }
        if variants.is_empty() {
            return None;
        }
        let author_url = Url::parse(&format!(
            "https://www.artstation.com/{}",
            self.user.username
        ))
        .ok();
        let mut metadata = BTreeMap::new();
        metadata.insert("artstation.project_id".into(), serde_json::json!(self.id));
        metadata.insert("artstation.asset_id".into(), serde_json::json!(asset.id));
        metadata.insert(
            "artstation.views".into(),
            serde_json::json!(self.views_count),
        );
        metadata.insert(
            "artstation.likes".into(),
            serde_json::json!(self.likes_count),
        );
        Some(WallpaperItem {
            id: format!("{}:{}", self.hash_id, asset.id),
            title: Some(self.title.clone()),
            description: self.description.clone(),
            author: Some(Author {
                name: self.user.full_name.clone(),
                url: author_url,
            }),
            source_page_url: self.permalink.clone(),
            license: None,
            attribution: Some(format!("Artwork by {} on ArtStation", self.user.full_name)),
            published_at: self.published_at,
            tags: Vec::new(),
            content_rating: if self.hide_as_adult {
                ContentRating::Adult
            } else {
                ContentRating::Safe
            },
            location: None,
            variants,
            metadata,
        })
    }
}

fn resolve_feed_target(
    config: &BTreeMap<String, serde_json::Value>,
) -> Result<FeedTarget, PluginError> {
    let Some(raw) = config
        .get("artist")
        .and_then(serde_json::Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
    else {
        return Ok(FeedTarget::CommunityTrending);
    };
    let username = artist_username(raw).ok_or_else(|| {
        PluginError::InvalidConfig(
            "artist must be a username, ArtStation portfolio or artist RSS URL".into(),
        )
    })?;
    if !username
        .bytes()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
    {
        return Err(PluginError::InvalidConfig(
            "artist username contains unsupported characters".into(),
        ));
    }
    let url = Url::parse(&format!("https://{username}.artstation.com/projects.json"))
        .map_err(|error| PluginError::InvalidConfig(error.to_string()))?;
    Ok(FeedTarget::ArtistPortfolio(url))
}

fn artist_username(raw: &str) -> Option<String> {
    if !raw.contains("://") {
        return Some(raw.strip_suffix(".rss").unwrap_or(raw).into());
    }
    let url = Url::parse(raw).ok()?;
    if !matches!(url.scheme(), "http" | "https")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return None;
    }
    let host = url.host_str()?;
    let segments: Vec<_> = url
        .path_segments()?
        .filter(|part| !part.is_empty())
        .collect();
    if host == "www.artstation.com" || host == "artstation.com" {
        return match segments.as_slice() {
            [username] | [username, "projects"] | [username, "rss"]
                if !matches!(*username, "artwork" | "search" | "marketplace" | "prints") =>
            {
                Some(
                    username
                        .strip_suffix(".rss")
                        .unwrap_or(username)
                        .to_string(),
                )
            }
            _ => None,
        };
    }
    if !matches!(
        segments.as_slice(),
        [] | ["projects"] | ["projects.json"] | ["rss"]
    ) {
        return None;
    }
    host.strip_suffix(".artstation.com")
        .filter(|name| *name != "www")
        .map(Into::into)
}

fn is_https(url: &Url) -> bool {
    url.scheme() == "https" && url.host_str().is_some()
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_plugin_sdk::request_is_allowed;

    fn request() -> SourceRequest {
        SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([("artist".into(), serde_json::json!("sample_artist"))]),
            query: None,
            cursor: None,
            limit: 20,
        }
    }

    #[test]
    fn zero_config_uses_environment_channel_and_skips_square_covers() {
        let mut req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 2,
        };
        assert!(ArtStationPlugin.validate_config(&req.config).is_ok());
        let built = ArtStationPlugin.build_list_request(&req).unwrap();
        assert_eq!(built.url.host_str(), Some("www.artstation.com"));
        assert_eq!(built.url.path(), "/api/v2/community/channels/projects.json");
        let query: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(query["channel_id"], "101");
        assert_eq!(query["sort_by"], "trending");
        assert!(request_is_allowed(
            &ArtStationPlugin.manifest(),
            &built,
            &req.config
        ));

        let body = serde_json::to_vec(&serde_json::json!({
            "total_count": 500,
            "data": [
                {
                    "id": 1001,
                    "hash_id": "KR1Xdy",
                    "title": "Forgotten Keep",
                    "url": "https://www.artstation.com/artwork/KR1Xdy",
                    "smaller_square_cover_url": "https://cdnb.artstation.com/p/assets/images/images/104/327/829/20261124220406/smaller_square/ruan-jia-a.jpg?1795579446",
                    "hide_as_adult": false,
                    "user": {"username": "ruanjia", "full_name": "Ruan Jia"}
                },
                {
                    "id": 1002,
                    "hash_id": "41aW32",
                    "title": "Phantom Blade Zero",
                    "url": "https://www.artstation.com/artwork/41aW32",
                    "smaller_square_cover_url": "https://cdna.artstation.com/p/assets/covers/images/104/328/372/smaller_square/logo.jpg?1795581679",
                    "hide_as_adult": false,
                    "user": {"username": "ada", "full_name": "Ada"}
                },
                {
                    "id": 1003,
                    "hash_id": "99bZ10",
                    "title": "Silent Night",
                    "url": "https://www.artstation.com/artwork/99bZ10",
                    "smaller_square_cover_url": "https://cdna.artstation.com/p/assets/images/images/104/275/991/20261123044957/smaller_square/silent-night.jpg?1795430997",
                    "hide_as_adult": false,
                    "user": {"username": "maciej", "full_name": "Maciej"}
                }
            ]
        }))
        .unwrap();

        let page1 = ArtStationPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body,
                },
            )
            .unwrap();
        assert_eq!(page1.items.len(), 2);
        assert_eq!(page1.items[0].id, "KR1Xdy");
        assert_eq!(
            page1.items[0].variants[0].url.as_str(),
            "https://cdnb.artstation.com/p/assets/images/images/104/327/829/large/ruan-jia-a.jpg?1795579446"
        );
        assert_eq!(page1.items[1].id, "99bZ10");
        assert_eq!(
            page1.items[1].variants[0].url.as_str(),
            "https://cdna.artstation.com/p/assets/images/images/104/275/991/large/silent-night.jpg?1795430997"
        );
        assert_eq!(page1.next_cursor.as_deref(), Some("2"));

        req.cursor = page1.next_cursor;
        let page2_req = ArtStationPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = page2_req.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["page"], "2");
    }

    #[test]
    fn xml_rss_fallback_still_parses_and_paginates() {
        let mut req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 1,
        };

        let rss_xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <item>
      <title>Ring of the Covenant by Ruan Jia</title>
      <description><![CDATA[Epic concept art]]></description>
      <content:encoded><![CDATA[<p><a href="http://www.artstation.com/ruanjia">Ruan Jia on ArtStation</a></p><p><img src="https://cdnb.artstation.com/p/assets/images/1/large/a.jpg?123" /></p>]]></content:encoded>
      <pubDate>Tue, 24 Nov 2026 23:45:48 -0600</pubDate>
      <link>https://www.artstation.com/artwork/KR1Xdy</link>
    </item>
    <item>
      <title>Sky Citadel by Ada</title>
      <content:encoded><![CDATA[<img src="https://cdna.artstation.com/p/assets/images/2/large/b.png" />]]></content:encoded>
      <link>https://www.artstation.com/artwork/XYZ789</link>
    </item>
  </channel>
</rss>"#;

        let page1 = ArtStationPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/rss+xml".into()),
                    body: rss_xml.to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page1.items.len(), 1);
        assert_eq!(page1.items[0].id, "KR1Xdy");
        assert_eq!(
            page1.items[0].title.as_deref(),
            Some("Ring of the Covenant")
        );
        assert_eq!(page1.items[0].author.as_ref().unwrap().name, "Ruan Jia");
        assert_eq!(
            page1.items[0]
                .author
                .as_ref()
                .unwrap()
                .url
                .as_ref()
                .map(Url::as_str),
            Some("https://www.artstation.com/ruanjia")
        );
        assert_eq!(
            page1.items[0].variants[0].url.as_str(),
            "https://cdnb.artstation.com/p/assets/images/1/large/a.jpg?123"
        );
        assert_eq!(page1.next_cursor.as_deref(), Some("2"));

        req.cursor = page1.next_cursor;
        let page2 = ArtStationPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/rss+xml".into()),
                    body: rss_xml.to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page2.items.len(), 1);
        assert_eq!(page2.items[0].id, "XYZ789");
        assert!(page2.next_cursor.is_none());
    }

    #[test]
    fn username_becomes_scoped_json_request() {
        let built = ArtStationPlugin.build_list_request(&request()).unwrap();
        assert_eq!(
            built.url.as_str(),
            "https://sample_artist.artstation.com/projects.json"
        );
    }

    #[test]
    fn artist_page_and_rss_inputs_share_the_same_public_portfolio_endpoint() {
        for input in [
            "sample_artist",
            "sample_artist.rss",
            "https://www.artstation.com/sample_artist.rss",
            "https://artstation.com/sample_artist/",
            "http://sample_artist.artstation.com/",
            "https://sample_artist.artstation.com/projects",
        ] {
            let mut req = request();
            req.config.insert("artist".into(), serde_json::json!(input));
            let built = ArtStationPlugin.build_list_request(&req).unwrap();
            assert_eq!(
                built.url.as_str(),
                "https://sample_artist.artstation.com/projects.json"
            );
        }
        for input in [
            "https://www.artstation.com/artwork/ABC123",
            "https://artstation.com/search",
            "https://artstation.com.evil.test/sample_artist",
            "https://sample_artist.artstation.com/projects/ABC123",
        ] {
            let mut req = request();
            req.config.insert("artist".into(), serde_json::json!(input));
            assert!(
                ArtStationPlugin.build_list_request(&req).is_err(),
                "{input}"
            );
        }
    }

    #[test]
    fn parses_public_portfolio_json_and_handles_error() {
        let page = ArtStationPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: include_bytes!("../tests/fixtures/projects.json").to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "ABC123:7");
        assert_eq!(
            page.items[0].attribution.as_deref(),
            Some("Artwork by Ada Artist on ArtStation")
        );
        assert!(matches!(
            ArtStationPlugin.parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 503,
                    content_type: None,
                    body: Vec::new(),
                }
            ),
            Err(PluginError::HttpStatus(503))
        ));
    }

    #[test]
    fn pages_individual_images_without_mixing_projects_or_adult_content() {
        let mut fixture: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/projects.json")).unwrap();
        let mut second_asset = fixture["data"][0]["assets"][0].clone();
        second_asset["id"] = serde_json::json!(8);
        second_asset["image_url"] = serde_json::json!("https://cdna.artstation.com/second.jpg");
        fixture["data"][0]["assets"]
            .as_array_mut()
            .unwrap()
            .push(second_asset);
        fixture["data"][0]["assets"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::json!({"id": 9, "is_image": false, "image_url": null}));
        let mut adult = fixture["data"][0].clone();
        adult["hide_as_adult"] = serde_json::json!(true);
        adult["hash_id"] = serde_json::json!("ADULT");
        let mut next = fixture["data"][0].clone();
        next["hash_id"] = serde_json::json!("NEXT");
        next["assets"].as_array_mut().unwrap().truncate(1);
        fixture["data"]
            .as_array_mut()
            .unwrap()
            .extend([adult, next]);
        let body = serde_json::to_vec(&fixture).unwrap();
        let mut request = request();
        request.limit = 1;
        let mut items = Vec::new();
        for _ in 0..4 {
            let page = ArtStationPlugin
                .parse_list_response(
                    &request,
                    HostHttpResponse {
                        status: 200,
                        content_type: Some("application/json".into()),
                        body: body.clone(),
                    },
                )
                .unwrap();
            items.extend(page.items);
            request.cursor = page.next_cursor;
            if request.cursor.is_none() {
                break;
            }
        }
        assert!(request.cursor.is_none());
        assert_eq!(
            items
                .iter()
                .map(|item| item.id.as_str())
                .collect::<Vec<_>>(),
            ["ABC123:7", "ABC123:8", "NEXT:7"]
        );
        assert!(items.iter().all(|item| item.variants.len() == 1));
        assert_ne!(items[0].variants[0].url, items[1].variants[0].url);
        assert_eq!(items[0].source_page_url, items[1].source_page_url);
    }

    #[test]
    fn trending_feed_excludes_sponsored_projects() {
        let body = serde_json::json!({
            "total_count": 2,
            "data": [
                {
                    "id": 1,
                    "hash_id": "SPON1",
                    "title": "Promoted Showcase",
                    "smaller_square_cover_url": "https://cdna.artstation.com/p/assets/images/images/000/001/smaller_square/promo.jpg",
                    "is_sponsored": true
                },
                {
                    "id": 2,
                    "hash_id": "SPON2",
                    "title": "Partner Ad",
                    "smaller_square_cover_url": "https://cdna.artstation.com/p/assets/images/images/000/002/smaller_square/ad.jpg",
                    "sponsored": true
                },
                {
                    "id": 3,
                    "hash_id": "ART1",
                    "title": "Citadel Valley",
                    "smaller_square_cover_url": "https://cdna.artstation.com/p/assets/images/images/000/003/smaller_square/citadel.jpg"
                }
            ]
        });
        let req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 10,
        };
        let page = ArtStationPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: serde_json::to_vec(&body).unwrap(),
                },
            )
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "ART1");
    }
}
