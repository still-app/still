mod parser;
mod wikimedia;

use std::collections::BTreeMap;

use url::Url;
use wallpaper_plugin_sdk::paginate_items;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    HostHttpRequest, HostHttpResponse, HttpMethod, NetworkPolicy, NetworkScope, PluginError,
    PluginManifest, SelectOption, SourceCapabilities, SourcePlugin, SourceRequest, WallpaperPage,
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
            FeedTarget::Rss { url, network_scope } => (
                url,
                "application/rss+xml, application/atom+xml, application/xml, text/xml",
                network_scope,
            ),
            FeedTarget::WikimediaCategory(category) => (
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
        if !(200..300).contains(&response.status) {
            return Err(PluginError::HttpStatus(response.status));
        }
        match resolve_feed(&request.config)? {
            FeedTarget::WikimediaCategory(_) => wikimedia::parse_wikimedia_category_json(
                &response.body,
                usize::from(request.limit.max(1)),
                request.context.random_seed,
            ),
            FeedTarget::Rss { url: feed, .. } => {
                let page = parse_feed(&response.body, &feed, usize::MAX)?;
                paginate_items(page.items, request)
            }
        }
    }
}

enum FeedTarget {
    Rss {
        url: Url,
        network_scope: NetworkScope,
    },
    WikimediaCategory(&'static str),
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
        "wikimedia_featured" => Ok(FeedTarget::WikimediaCategory(WIKIMEDIA_LANDSCAPES_CATEGORY)),
        "wikimedia_architecture" => Ok(FeedTarget::WikimediaCategory(
            WIKIMEDIA_ARCHITECTURE_CATEGORY,
        )),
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
}
