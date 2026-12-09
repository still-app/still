mod feed_json;
mod parser;
mod wikimedia;

use std::collections::BTreeMap;

use url::Url;
use wallpaper_plugin_sdk::paginate_items;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    HostHttpRequest, HostHttpResponse, HttpMethod, NetworkPolicy, NetworkScope, PluginError,
    PluginManifest, SelectOption, SourceCapabilities, SourcePlugin, SourceRequest, WallpaperPage,
    ensure_success,
};

pub use parser::parse_feed;

const PRESET_NASA_IOTD_URL: &str = "https://www.nasa.gov/feeds/iotd-feed/";
const PRESET_WIKIMEDIA_POTD_URL: &str = "https://commons.wikimedia.org/w/api.php?action=featuredfeed&feed=potd&feedformat=atom&language=en";
const PRESET_ARTSTATION_URL: &str = "https://www.artstation.com/artwork.rss";
const WIKIMEDIA_LANDSCAPES_CATEGORY: &str = "Category:Featured_pictures_of_landscapes";
const WIKIMEDIA_ARCHITECTURE_CATEGORY: &str = "Category:Featured_pictures_of_architecture";

#[derive(Debug, Default)]
pub struct MediaRssPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(MediaRssPlugin);

impl SourcePlugin for MediaRssPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.mediarss",
            "MediaRSS",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Read wallpapers from built-in MediaRSS/Atom presets, Wikimedia Featured Pictures, or any custom HTTPS feed",
            [
                "www.nasa.gov",
                "commons.wikimedia.org",
                "upload.wikimedia.org",
                "thumb.wikimedia.org",
                "www.artstation.com",
            ],
        );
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
            version: 1,
            fields: vec![
                ConfigField {
                    key: "preset".into(),
                    label: "Feed preset".into(),
                    description: Some(
                        "Built-in public wallpaper feeds used when Custom feed URL is blank".into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "wikimedia_featured".into(),
                                label: "Wikimedia Featured Landscapes (4K+)".into(),
                            },
                            SelectOption {
                                value: "wikimedia_architecture".into(),
                                label: "Wikimedia Featured Architecture (4K+)".into(),
                            },
                            SelectOption {
                                value: "nasa_iotd".into(),
                                label: "NASA Image of the Day".into(),
                            },
                            SelectOption {
                                value: "wikimedia_potd".into(),
                                label: "Wikimedia Commons Picture of the Day".into(),
                            },
                            SelectOption {
                                value: "artstation".into(),
                                label: "ArtStation Artwork".into(),
                            },
                            SelectOption {
                                value: "custom".into(),
                                label: "Custom feed URL".into(),
                            },
                        ],
                    },
                },
                ConfigField {
                    key: "feed_url".into(),
                    label: "Custom feed URL".into(),
                    description: Some(
                        "Optional HTTPS Media RSS or Atom feed address (overrides preset when set)"
                            .into(),
                    ),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Url { default: None },
                },
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("preset", CardFieldWidth::Full),
                CardConfigItem::new("feed_url", CardFieldWidth::Full),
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
        resolve_feed(config).map(|_| ())
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        let target = resolve_feed(&request.config)?;
        let (url, accept, network_scope) = match target {
            FeedTarget::Rss { url, network_scope } => {
                let effective = resolve_feed_cursor(&url, request.cursor.as_deref())?;
                (
                    effective,
                    "application/feed+json, application/json, application/rss+xml, application/atom+xml, application/xml, text/xml",
                    network_scope,
                )
            }
            FeedTarget::WikimediaCategory { category, .. } => (
                wikimedia::build_wikimedia_category_url(
                    category,
                    request.cursor.as_deref(),
                    request.limit,
                ),
                "application/json",
                NetworkScope::DeclaredHost,
            ),
        };
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([
                ("Accept".into(), accept.into()),
                (
                    "User-Agent".into(),
                    format!(
                        "StillWallpaper/{} (https://github.com/still-app/still; desktop wallpaper client)",
                        env!("CARGO_PKG_VERSION")
                    ),
                ),
            ]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 4 * 1024 * 1024,
            network_scope,
            credential_injections: Vec::new(),
        })
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        ensure_success(&response)?;
        match resolve_feed(&request.config)? {
            FeedTarget::WikimediaCategory { preset, .. } => {
                wikimedia::parse_wikimedia_category_json(
                    &response.body,
                    usize::from(request.limit.max(1)),
                    request.context.random_seed,
                    preset,
                )
            }
            FeedTarget::Rss { url: feed, .. } => {
                let page =
                    if feed_json::looks_like_json(&response.body, response.content_type.as_deref())
                    {
                        feed_json::parse_json_feed(&response.body, &feed)?
                    } else {
                        parse_feed(&response.body, &feed, usize::MAX)?
                    };
                if page.next_cursor.is_some()
                    || request
                        .cursor
                        .as_deref()
                        .is_some_and(|c| c.starts_with("https://"))
                {
                    Ok(page)
                } else {
                    paginate_items(page.items, request)
                }
            }
        }
    }
}

fn resolve_feed_cursor(base: &Url, cursor: Option<&str>) -> Result<Url, PluginError> {
    let Some(raw) = cursor.map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(base.clone());
    };
    if raw.parse::<u32>().is_ok() {
        return Ok(base.clone());
    }
    let parsed = Url::parse(raw).map_err(|e| PluginError::InvalidConfig(e.to_string()))?;
    if parsed.scheme() != "https"
        || parsed.host_str() != base.host_str()
        || parsed.port_or_known_default() != base.port_or_known_default()
        || !parsed.username().is_empty()
        || parsed.password().is_some()
    {
        return Err(PluginError::InvalidConfig(
            "feed cursor URL must stay on the configured HTTPS feed origin".into(),
        ));
    }
    Ok(parsed)
}

enum FeedTarget {
    Rss {
        url: Url,
        network_scope: NetworkScope,
    },
    WikimediaCategory {
        preset: &'static str,
        category: &'static str,
    },
}

fn resolve_feed(config: &BTreeMap<String, serde_json::Value>) -> Result<FeedTarget, PluginError> {
    if let Some(raw) = config
        .get("feed_url")
        .and_then(serde_json::Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        let url = Url::parse(raw).map_err(|error| PluginError::InvalidConfig(error.to_string()))?;
        if url.scheme() != "https" || url.host_str().is_none() {
            return Err(PluginError::InvalidConfig("feed_url must use HTTPS".into()));
        }
        return Ok(FeedTarget::Rss {
            url,
            network_scope: NetworkScope::ConfiguredUrl {
                config_key: "feed_url".into(),
            },
        });
    }

    let preset = config
        .get("preset")
        .and_then(serde_json::Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .unwrap_or("wikimedia_featured");

    match preset {
        "wikimedia_featured" => Ok(FeedTarget::WikimediaCategory {
            preset: "wikimedia_featured",
            category: WIKIMEDIA_LANDSCAPES_CATEGORY,
        }),
        "wikimedia_architecture" => Ok(FeedTarget::WikimediaCategory {
            preset: "wikimedia_architecture",
            category: WIKIMEDIA_ARCHITECTURE_CATEGORY,
        }),
        "nasa_iotd" => Ok(FeedTarget::Rss {
            url: Url::parse(PRESET_NASA_IOTD_URL).unwrap(),
            network_scope: NetworkScope::DeclaredHost,
        }),
        "wikimedia_potd" => Ok(FeedTarget::Rss {
            url: Url::parse(PRESET_WIKIMEDIA_POTD_URL).unwrap(),
            network_scope: NetworkScope::DeclaredHost,
        }),
        "artstation" => Ok(FeedTarget::Rss {
            url: Url::parse(PRESET_ARTSTATION_URL).unwrap(),
            network_scope: NetworkScope::DeclaredHost,
        }),
        "custom" => Err(PluginError::InvalidConfig(
            "feed_url is required when preset is custom".into(),
        )),
        _ => Err(PluginError::InvalidConfig(
            "unsupported MediaRSS preset".into(),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_plugin_sdk::request_is_allowed;

    const FEED: &[u8] = include_bytes!("../tests/fixtures/list.xml");

    fn request() -> SourceRequest {
        SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([(
                "feed_url".into(),
                serde_json::json!("https://example.com/feed.xml"),
            )]),
            query: None,
            cursor: None,
            limit: 20,
        }
    }

    #[test]
    fn zero_config_defaults_to_wikimedia_featured_and_presets_pass_host_policy() {
        for (preset, expected_host) in [
            (None, "commons.wikimedia.org"),
            (Some("wikimedia_featured"), "commons.wikimedia.org"),
            (Some("wikimedia_architecture"), "commons.wikimedia.org"),
            (Some("nasa_iotd"), "www.nasa.gov"),
            (Some("wikimedia_potd"), "commons.wikimedia.org"),
            (Some("artstation"), "www.artstation.com"),
        ] {
            let mut config = BTreeMap::new();
            if let Some(value) = preset {
                config.insert("preset".into(), serde_json::json!(value));
            }
            let req = SourceRequest {
                context: Default::default(),
                config: config.clone(),
                query: None,
                cursor: None,
                limit: 10,
            };
            let built = MediaRssPlugin.build_list_request(&req).unwrap();
            assert_eq!(built.url.host_str(), Some(expected_host));
            assert_eq!(built.network_scope, NetworkScope::DeclaredHost);
            assert!(request_is_allowed(
                &MediaRssPlugin.manifest(),
                &built,
                &config
            ));
        }
        let custom_blank = BTreeMap::from([("preset".into(), serde_json::json!("custom"))]);
        assert!(MediaRssPlugin.validate_config(&custom_blank).is_err());
    }

    #[test]
    fn parses_wikimedia_featured_category_json_with_landscape_filter_and_cursor() {
        let body = serde_json::to_vec(&serde_json::json!({
            "continue": {"gcmcontinue": "file|NEXT_TOKEN"},
            "query": {
                "pages": {
                    "101": {
                        "pageid": 101,
                        "title": "File:Alpine_Sunrise.jpg",
                        "imageinfo": [{
                            "url": "https://upload.wikimedia.org/wikipedia/commons/a/ab/Alpine_Sunrise.jpg",
                            "descriptionurl": "https://commons.wikimedia.org/wiki/File:Alpine_Sunrise.jpg",
                            "width": 5120,
                            "height": 2880,
                            "size": 4500000,
                            "mime": "image/jpeg",
                            "extmetadata": {
                                "Artist": {"value": "<a href='https://commons.wikimedia.org/'>Ada Photographer</a>"},
                                "LicenseShortName": {"value": "CC BY-SA 4.0"}
                            }
                        }]
                    },
                    "102": {
                        "pageid": 102,
                        "title": "File:Portrait_Snap.jpg",
                        "imageinfo": [{
                            "url": "https://upload.wikimedia.org/wikipedia/commons/b/bc/Portrait_Snap.jpg",
                            "width": 1600,
                            "height": 2400,
                            "mime": "image/jpeg"
                        }]
                    }
                }
            }
        }))
        .unwrap();
        let req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 10,
        };
        let page = MediaRssPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body,
                },
            )
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "commons:101");
        assert_eq!(page.items[0].title.as_deref(), Some("Alpine Sunrise"));
        assert_eq!(
            page.items[0].author.as_ref().unwrap().name,
            "Ada Photographer"
        );
        assert_eq!(page.next_cursor.as_deref(), Some("file|NEXT_TOKEN"));
    }

    #[test]
    fn parses_media_rss_item() {
        let plugin = MediaRssPlugin;
        let page = plugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/rss+xml".into()),
                    body: FEED.to_vec(),
                },
            )
            .unwrap();

        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "mountain-1");
        assert_eq!(page.items[0].author.as_ref().unwrap().name, "Ada");
        assert_eq!(page.items[0].variants[0].width, Some(1920));
    }

    #[test]
    fn rejects_insecure_feed_url() {
        let mut request = request();
        request.config.insert(
            "feed_url".into(),
            serde_json::json!("http://example.com/feed.xml"),
        );

        assert!(MediaRssPlugin.build_list_request(&request).is_err());
    }

    #[test]
    fn handles_empty_feed_and_http_error() {
        let plugin = MediaRssPlugin;
        let empty = plugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/rss+xml".into()),
                    body: b"<rss><channel></channel></rss>".to_vec(),
                },
            )
            .unwrap();
        assert!(empty.items.is_empty());
        assert!(matches!(
            plugin.parse_list_response(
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
    fn extracts_images_from_escaped_html_feeds() {
        let feed = br#"<?xml version="1.0"?><rss><channel><item>
            <title>Picture</title><link>https://example.com/picture</link>
            <description>&lt;img src=&quot;https://images.example.com/photo.jpg?x=1&amp;amp;y=2&quot; /&gt;</description>
            </item></channel></rss>"#;
        let page = parse_feed(
            feed,
            &Url::parse("https://example.com/feed.xml").unwrap(),
            1,
        )
        .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].variants[0].url.as_str(),
            "https://images.example.com/photo.jpg?x=1&y=2"
        );
    }

    #[test]
    fn strips_html_tags_from_descriptions_without_dropping_story_text() {
        let feed = br#"<?xml version="1.0"?><rss><channel><item>
            <title>Sunrise</title><link>https://example.com/sunrise</link>
            <description>&lt;p&gt;&lt;img src=&quot;https://images.example.com/sunrise.jpg&quot; /&gt;Golden &lt;b&gt;alpine&lt;/b&gt; morning &amp;amp; mist.&lt;/p&gt;</description>
            </item></channel></rss>"#;
        let page = parse_feed(
            feed,
            &Url::parse("https://example.com/feed.xml").unwrap(),
            5,
        )
        .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].description.as_deref(),
            Some("Golden alpine morning & mist.")
        );
    }

    #[test]
    fn parses_wikimedia_atom_potd_and_upgrades_to_full_resolution() {
        let atom = br#"<?xml version="1.0"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <id>https://commons.wikimedia.org/wiki/Special:FeedItem/potd/20261116000000/en</id>
    <title>Wikimedia Commons picture of the day for November 16</title>
    <link rel="alternate" type="text/html" href="https://commons.wikimedia.org/wiki/Special:FeedItem/potd/20261116000000/en"/>
    <updated>2026-11-16T00:00:00Z</updated>
    <summary type="html">&lt;a href=&quot;https://commons.wikimedia.org/wiki/File:Balloon.jpg&quot;&gt;&lt;img src=&quot;https://thumb.wikimedia.org/wikipedia/commons/thumb/a/af/Balloon.jpg/330px-Balloon.jpg?utm_source=commons&quot; srcset=&quot;https://thumb.wikimedia.org/wikipedia/commons/thumb/a/af/Balloon.jpg/960px-Balloon.jpg?utm_source=commons 2x&quot; /&gt;&lt;/a&gt;</summary>
  </entry>
</feed>"#;
        let page = parse_feed(atom, &Url::parse(PRESET_WIKIMEDIA_POTD_URL).unwrap(), 10).unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(
            page.items[0].source_page_url.as_str(),
            "https://commons.wikimedia.org/wiki/Special:FeedItem/potd/20261116000000/en"
        );
        assert_eq!(
            page.items[0].variants[0].url.as_str(),
            "https://upload.wikimedia.org/wikipedia/commons/a/af/Balloon.jpg"
        );
        assert!(page.items[0].variants.len() >= 2);
    }

    #[test]
    fn parses_still_feed_v1_with_variants_sha256_tags_and_origin_scoped_cursor() {
        let json = serde_json::to_vec(&serde_json::json!({
            "schema_version": 1,
            "title": "Community Alpine Relay",
            "next_cursor": "https://example.com/feed.json?page=2",
            "items": [
                {
                    "id": "alpine-001",
                    "title": "Dawn Ridge",
                    "description": "High-altitude crest",
                    "page_url": "https://example.com/wallpapers/alpine-001",
                    "author": {"name": "Alice", "url": "https://example.com/alice"},
                    "license": {"name": "CC BY 4.0", "url": "https://creativecommons.org/licenses/by/4.0/"},
                    "attribution": "Photo by Alice",
                    "tags": ["mountain", "sunrise"],
                    "content_rating": "safe",
                    "variants": [
                        {
                            "url": "https://cdn.example.net/alpine-4k.jpg",
                            "width": 3840,
                            "height": 2160,
                            "mime_type": "image/jpeg",
                            "file_size": 3100000,
                            "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                        },
                        {
                            "url": "https://cdn.example.net/alpine-1080.jpg",
                            "width": 1920,
                            "height": 1080,
                            "mime_type": "image/jpeg"
                        }
                    ]
                },
                {
                    "id": "insecure-skipped",
                    "variants": [{"url": "http://insecure.example.net/bad.jpg"}]
                }
            ]
        }))
        .unwrap();
        let req = request();
        let page = MediaRssPlugin
            .parse_list_response(
                &req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: json,
                },
            )
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "alpine-001");
        assert_eq!(page.items[0].tags, vec!["mountain", "sunrise"]);
        assert_eq!(
            page.items[0].variants[0].checksum.as_deref(),
            Some("sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        );
        assert_eq!(
            page.next_cursor.as_deref(),
            Some("https://example.com/feed.json?page=2")
        );

        let mut next_req = request();
        next_req.cursor = page.next_cursor.clone();
        let built_next = MediaRssPlugin.build_list_request(&next_req).unwrap();
        assert_eq!(
            built_next.url.as_str(),
            "https://example.com/feed.json?page=2"
        );

        let mut cross_origin_req = request();
        cross_origin_req.cursor = Some("https://evil.invalid/feed.json?page=2".into());
        assert!(
            MediaRssPlugin
                .build_list_request(&cross_origin_req)
                .is_err()
        );
    }

    #[test]
    fn parses_json_feed_1_1_and_xml_categories_and_rel_next() {
        let json_feed = serde_json::to_vec(&serde_json::json!({
            "version": "https://jsonfeed.org/version/1.1",
            "title": "Curated Sky",
            "next_url": "https://example.com/jf?p=2",
            "items": [{
                "id": "jf-1",
                "url": "https://example.com/p/jf-1",
                "title": "Cloudscape",
                "summary": "Blue hour clouds",
                "tags": ["sky"],
                "authors": [{"name": "Bob"}],
                "attachments": [{
                    "url": "https://cdn.example.net/sky.webp",
                    "mime_type": "image/webp",
                    "size_in_bytes": 420000
                }]
            }]
        }))
        .unwrap();
        let jf_page = MediaRssPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/feed+json".into()),
                    body: json_feed,
                },
            )
            .unwrap();
        assert_eq!(jf_page.items.len(), 1);
        assert_eq!(jf_page.items[0].tags, vec!["sky"]);
        assert_eq!(
            jf_page.next_cursor.as_deref(),
            Some("https://example.com/jf?p=2")
        );

        let xml = br#"<?xml version="1.0"?>
<rss xmlns:atom="http://www.w3.org/2005/Atom"><channel>
  <atom:link rel="next" href="https://example.com/rss?page=2" />
  <item>
    <guid>r1</guid><title>Ridge</title>
    <category>landscape</category><category term="minimal" />
    <enclosure url="https://cdn.example.net/ridge.jpg" type="image/jpeg" />
  </item>
</channel></rss>"#;
        let xml_page =
            parse_feed(xml, &Url::parse("https://example.com/rss").unwrap(), 10).unwrap();
        assert_eq!(xml_page.items[0].tags, vec!["landscape", "minimal"]);
        assert_eq!(
            xml_page.next_cursor.as_deref(),
            Some("https://example.com/rss?page=2")
        );
    }

    #[test]
    fn json_feed_discards_cross_origin_next_cursor_and_architecture_preset_sets_provider() {
        let json = serde_json::to_vec(&serde_json::json!({
            "version": "https://jsonfeed.org/version/1.1",
            "title": "Curated Sky",
            "next_url": "https://evil.example/jf?p=2",
            "items": [{
                "id": "jf-1",
                "url": "https://example.com/p/jf-1",
                "attachments": [{
                    "url": "https://cdn.example.net/sky.jpg",
                    "mime_type": "image/jpeg"
                }]
            }]
        }))
        .unwrap();
        let page = MediaRssPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/feed+json".into()),
                    body: json,
                },
            )
            .unwrap();
        assert!(page.next_cursor.is_none());

        let arch_body = serde_json::to_vec(&serde_json::json!({
            "query": {
                "pages": {
                    "201": {
                        "pageid": 201,
                        "title": "File:Cathedral.png",
                        "imageinfo": [{
                            "url": "https://upload.wikimedia.org/wikipedia/commons/a/ab/Cathedral.png",
                            "thumburl": "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/Cathedral.png/3840px-Cathedral.png",
                            "thumbwidth": 3840,
                            "thumbheight": 2160,
                            "width": 5000,
                            "height": 2800,
                            "size": 5000000,
                            "mime": "image/png"
                        }]
                    }
                }
            }
        }))
        .unwrap();
        let arch_req = SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([(
                "preset".into(),
                serde_json::json!("wikimedia_architecture"),
            )]),
            query: None,
            cursor: None,
            limit: 10,
        };
        let arch_page = MediaRssPlugin
            .parse_list_response(
                &arch_req,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: arch_body,
                },
            )
            .unwrap();
        assert_eq!(
            arch_page.items[0].metadata.get("mediarss.provider"),
            Some(&serde_json::json!("wikimedia_architecture"))
        );
        assert_eq!(
            arch_page.items[0].variants[0].mime_type.as_deref(),
            Some("image/png")
        );
    }
}
