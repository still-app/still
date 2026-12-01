use std::collections::BTreeMap;

use chrono::{DateTime, NaiveDate, Utc};
use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    ContentRating, HostHttpRequest, HostHttpResponse, HttpMethod, NetworkPolicy, NetworkScope,
    PluginError, PluginManifest, SelectOption, SourceCapabilities, SourcePlugin, SourceRequest,
    WallpaperItem, WallpaperPage, WallpaperVariant, ensure_success,
};

#[derive(Debug, Default)]
pub struct BingPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(BingPlugin);

impl SourcePlugin for BingPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.bing",
            "Bing",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Bing daily wallpaper with regional metadata and UHD variants",
            ["www.bing.com", "global.bing.com"],
        );
        manifest.documentation_url =
            Url::parse("https://www.microsoft.com/bing/bing-wallpaper").ok();
        manifest.network = NetworkPolicy {
            requests_per_minute: 60,
            max_concurrent_requests: 4,
            timeout_seconds: 15,
            max_retries: 2,
        };
        manifest
    }

    fn config_schema(&self) -> ConfigSchema {
        ConfigSchema {
            version: 1,
            fields: vec![
                ConfigField {
                    key: "market".into(),
                    label: "Market".into(),
                    description: Some("Bing locale such as zh-CN or en-US".into()),
                    required: true,
                    sensitive: false,
                    kind: ConfigFieldKind::Text {
                        default: Some("en-US".into()),
                    },
                },
                ConfigField {
                    key: "quality".into(),
                    label: "Quality".into(),
                    description: None,
                    required: true,
                    sensitive: false,
                    kind: ConfigFieldKind::Select {
                        options: vec![
                            SelectOption {
                                value: "uhd".into(),
                                label: "UHD".into(),
                            },
                            SelectOption {
                                value: "1920x1080".into(),
                                label: "1920 × 1080".into(),
                            },
                        ],
                    },
                },
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("market", CardFieldWidth::Half),
                CardConfigItem::new("quality", CardFieldWidth::Half),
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
        let market = config
            .get("market")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .unwrap_or("en-US");
        let bytes = market.as_bytes();
        if bytes.len() != 5
            || bytes[2] != b'-'
            || !bytes[..2].iter().all(u8::is_ascii_alphabetic)
            || !bytes[3..].iter().all(u8::is_ascii_alphabetic)
        {
            return Err(PluginError::InvalidConfig(
                "market must look like en-US or zh-CN".into(),
            ));
        }
        let quality = config
            .get("quality")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .unwrap_or("uhd");
        if !matches!(quality, "uhd" | "1920x1080") {
            return Err(PluginError::InvalidConfig(
                "quality must be uhd or 1920x1080".into(),
            ));
        }
        Ok(())
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        self.validate_config(&request.config)?;
        let offset = archive_offset(request)?;
        let market = request
            .config
            .get("market")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .unwrap_or("en-US");
        // The global first-party endpoint honors mkt even on networks where
        // www.bing.com silently substitutes the network's regional catalog.
        let mut url = Url::parse("https://global.bing.com/HPImageArchive.aspx").unwrap();
        url.query_pairs_mut()
            .append_pair("format", "js")
            // Bing clamps idx to seven but returns up to eight entries from
            // there. The final window therefore contains days 7 through 14.
            .append_pair("idx", &offset.min(7).to_string())
            .append_pair("n", "8")
            .append_pair("mkt", market);
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([("Accept".into(), "application/json".into())]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 512 * 1024,
            network_scope: NetworkScope::DeclaredHost,
            credential_injections: Vec::new(),
        })
    }

    fn parse_list_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        ensure_success(&response)?;
        let payload: BingResponse = serde_json::from_slice(&response.body)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        let quality = request
            .config
            .get("quality")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .unwrap_or("uhd");
        let offset = archive_offset(request)?;
        let skip = offset.saturating_sub(7) as usize;
        let available = payload.images.len().saturating_sub(skip);
        let count = available.min(usize::from(request.limit.clamp(1, 8)));
        let next = offset + count as u8;
        let has_more = count > 0 && next < 15 && (count < available || payload.images.len() == 8);
        let mut items: Vec<WallpaperItem> = payload
            .images
            .into_iter()
            .skip(skip)
            .take(count)
            .filter_map(|image| image.into_item(quality).ok())
            .collect();
        if request.context.random_seed != 0 && items.len() > 1 {
            deterministic_shuffle(&mut items, request.context.random_seed);
        }
        Ok(WallpaperPage {
            items,
            next_cursor: has_more.then(|| next.to_string()),
        })
    }
}

fn deterministic_shuffle<T>(items: &mut [T], seed: u64) {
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

fn archive_offset(request: &SourceRequest) -> Result<u8, PluginError> {
    request
        .cursor
        .as_deref()
        .unwrap_or("0")
        .parse::<u8>()
        .ok()
        .filter(|offset| *offset < 15)
        .ok_or_else(|| {
            PluginError::InvalidConfig("Bing archive cursor must be between 0 and 14".into())
        })
}

#[derive(Debug, Deserialize)]
struct BingResponse {
    images: Vec<BingImage>,
}

#[derive(Debug, Deserialize)]
struct BingImage {
    startdate: String,
    #[serde(default)]
    title: Option<String>,
    urlbase: String,
    copyright: String,
    copyrightlink: String,
}

impl BingImage {
    fn into_item(self, quality: &str) -> Result<WallpaperItem, url::ParseError> {
        let base = Url::parse("https://www.bing.com")?;
        let uhd = base.join(&format!("{}_UHD.jpg", self.urlbase))?;
        let hd = base.join(&format!("{}_1920x1080.jpg", self.urlbase))?;
        let source_page_url = base.join(&self.copyrightlink)?;
        let published_at = NaiveDate::parse_from_str(&self.startdate, "%Y%m%d")
            .ok()
            .and_then(|date| date.and_hms_opt(0, 0, 0))
            .map(|date| DateTime::<Utc>::from_naive_utc_and_offset(date, Utc));
        let variants = if quality == "1920x1080" {
            vec![variant(hd, Some(1920), Some(1080))]
        } else {
            vec![
                variant(uhd, None, None),
                variant(hd, Some(1920), Some(1080)),
            ]
        };
        Ok(WallpaperItem {
            // Two regional contents can show different pictures on one day.
            // Use Bing's image identity so neither replaces the other.
            id: base
                .join(&self.urlbase)?
                .query_pairs()
                .find(|(key, _)| key == "id")
                .map(|(_, value)| value.into_owned())
                .unwrap_or_else(|| self.urlbase.clone()),
            title: self
                .title
                .or_else(|| self.copyright.split(" (").next().map(ToOwned::to_owned)),
            description: Some(self.copyright.clone()),
            author: None,
            source_page_url,
            license: None,
            attribution: Some(self.copyright),
            published_at,
            tags: Vec::new(),
            content_rating: ContentRating::Safe,
            location: None,
            variants,
            metadata: BTreeMap::from([("bing.date".into(), self.startdate.into())]),
        })
    }
}

fn variant(url: Url, width: Option<u32>, height: Option<u32>) -> WallpaperVariant {
    WallpaperVariant {
        url,
        mime_type: Some("image/jpeg".into()),
        width,
        height,
        file_size: None,
        checksum: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request() -> SourceRequest {
        SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([
                ("market".into(), serde_json::json!("en-US")),
                ("quality".into(), serde_json::json!("uhd")),
            ]),
            query: None,
            cursor: None,
            limit: 8,
        }
    }

    #[test]
    fn parses_daily_image_and_uhd_variant() {
        let body = include_bytes!("../tests/fixtures/list.json");
        let page = BingPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: body.to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page.items[0].metadata["bing.date"], "20260805");
        assert!(page.items[0].variants[0].url.as_str().contains("_UHD.jpg"));
    }

    #[test]
    fn handles_empty_archive_and_http_error() {
        let empty = BingPlugin
            .parse_list_response(
                &request(),
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: br#"{"images":[]}"#.to_vec(),
                },
            )
            .unwrap();
        assert!(empty.items.is_empty());
        assert!(matches!(
            BingPlugin.parse_list_response(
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
    fn trims_market_and_validates_quality() {
        let mut req = request();
        req.config
            .insert("market".into(), serde_json::json!("  zh-CN  "));
        req.config
            .insert("quality".into(), serde_json::json!(" 1920x1080 "));
        let built = BingPlugin.build_list_request(&req).unwrap();
        let pairs: BTreeMap<_, _> = built.url.query_pairs().into_owned().collect();
        assert_eq!(pairs["mkt"], "zh-CN");

        req.config
            .insert("quality".into(), serde_json::json!("invalid"));
        assert!(BingPlugin.validate_config(&req.config).is_err());
    }

    #[test]
    fn small_pages_cover_the_final_archive_window_without_overlap() {
        let mut request = request();
        request.limit = 4;
        let mut ids = std::collections::BTreeSet::new();
        let mut counts = Vec::new();
        loop {
            let http = BingPlugin.build_list_request(&request).unwrap();
            let query: BTreeMap<_, _> = http.url.query_pairs().into_owned().collect();
            let start: usize = query["idx"].parse().unwrap();
            assert!(start <= 7);
            assert_eq!(query["n"], "8");
            let images: Vec<_> = (start..start + 8)
                .map(|index| {
                    serde_json::json!({
                        "startdate":"20260805", "urlbase":format!("/th?id=OHR.Picture{index}"),
                        "copyright":"Example", "copyrightlink":"/search?q=example"
                    })
                })
                .collect();
            let page = BingPlugin
                .parse_list_response(
                    &request,
                    HostHttpResponse {
                        status: 200,
                        content_type: None,
                        body: serde_json::to_vec(&serde_json::json!({"images":images})).unwrap(),
                    },
                )
                .unwrap();
            counts.push(page.items.len());
            for item in page.items {
                assert!(ids.insert(item.id));
            }
            request.cursor = page.next_cursor;
            if request.cursor.is_none() {
                break;
            }
        }
        assert_eq!(counts, [4, 4, 4, 3]);
        assert_eq!(ids.len(), 15);
    }
}
