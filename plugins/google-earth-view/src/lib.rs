use std::collections::BTreeMap;

use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::paginate_items;
use wallpaper_plugin_sdk::{
    CardConfigItem, CardFieldWidth, ConfigField, ConfigFieldKind, ConfigSchema, ConfigUiSchema,
    ContentRating, HostHttpRequest, HostHttpResponse, HttpMethod, License, Location, NetworkPolicy,
    NetworkScope, PluginError, PluginManifest, SourceCapabilities, SourcePlugin, SourceRequest,
    WallpaperItem, WallpaperPage, WallpaperVariant, ensure_success,
};

const DEFAULT_CATALOG_URL: &str =
    "https://raw.githubusercontent.com/limhenry/earthview/master/earthview.json";

#[derive(Debug, Default)]
pub struct GoogleEarthViewPlugin;

#[cfg(target_arch = "wasm32")]
wallpaper_plugin_sdk::export_source_plugin!(GoogleEarthViewPlugin);

impl SourcePlugin for GoogleEarthViewPlugin {
    fn manifest(&self) -> PluginManifest {
        let mut manifest = PluginManifest::new(
            "org.wallpaper.source.google-earth-view",
            "Google Earth View",
            env!("CARGO_PKG_VERSION"),
            "Wallpaper contributors",
            "Earth View archive and authorized JSON catalogs",
            ["raw.githubusercontent.com"],
        );
        manifest.documentation_url = Url::parse(
            "https://blog.google/products/earth/most-stunning-images-from-google-earth/",
        )
        .ok();
        manifest.network = NetworkPolicy {
            // The host counts both catalog reads and image CDN downloads.
            // Keep throughput generous so infinite scrolling through the
            // 1,500+ Earth View archive never stalls on local throttling.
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
                    key: "catalog_url".into(),
                    label: "Authorized catalog URL".into(),
                    description: Some("Defaults to the community-maintained archived Earth View catalog; replace it with an authorized schema-v1 catalog if needed".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Url {
                        default: Url::parse(DEFAULT_CATALOG_URL).ok(),
                    },
                },
                ConfigField {
                    key: "region".into(),
                    label: "Region filter".into(),
                    description: Some("Optional case-insensitive region or country".into()),
                    required: false,
                    sensitive: false,
                    kind: ConfigFieldKind::Text { default: None },
                },
            ],
        }
    }

    fn config_ui_schema(&self) -> ConfigUiSchema {
        ConfigUiSchema {
            card: vec![
                CardConfigItem::new("region", CardFieldWidth::Half),
                CardConfigItem::new("catalog_url", CardFieldWidth::Full),
            ],
        }
    }

    fn capabilities(&self) -> SourceCapabilities {
        SourceCapabilities {
            list: true,
            random: true,
            ..Default::default()
        }
    }

    fn validate_config(
        &self,
        config: &BTreeMap<String, serde_json::Value>,
    ) -> Result<(), PluginError> {
        catalog_url(config).map(|_| ())
    }

    fn build_list_request(&self, request: &SourceRequest) -> Result<HostHttpRequest, PluginError> {
        let (url, network_scope) = resolve_catalog_url(&request.config)?;
        Ok(HostHttpRequest {
            method: HttpMethod::Get,
            url,
            headers: BTreeMap::from([("Accept".into(), "application/json".into())]),
            form_fields: BTreeMap::new(),
            max_response_bytes: 8 * 1024 * 1024,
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
        let archived = response
            .body
            .iter()
            .find(|byte| !byte.is_ascii_whitespace())
            == Some(&b'[');
        let entries = if archived {
            serde_json::from_slice::<Vec<ArchivedEntry>>(&response.body)
                .map_err(|error| PluginError::InvalidResponse(error.to_string()))?
                .into_iter()
                .filter_map(ArchivedEntry::into_entry)
                .collect()
        } else {
            let payload: Catalog = serde_json::from_slice(&response.body)
                .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
            if payload.schema_version != 1 {
                return Err(PluginError::InvalidResponse(format!(
                    "unsupported Earth View catalog schema {}",
                    payload.schema_version
                )));
            }
            payload.items
        };
        let filter = request
            .config
            .get("region")
            .and_then(serde_json::Value::as_str)
            .unwrap_or("")
            .to_lowercase();
        let items: Vec<WallpaperItem> = entries
            .into_iter()
            .filter(|entry| {
                filter.is_empty()
                    || entry.country.to_lowercase().contains(&filter)
                    || entry.region.to_lowercase().contains(&filter)
            })
            .filter_map(|entry| {
                let mut item = entry.into_item()?;
                // The archive supplies a location, not a background story.
                if archived {
                    item.description = None;
                }
                Some(item)
            })
            .collect();
        paginate_earth_view(items, request)
    }

    fn build_random_request(
        &self,
        request: &SourceRequest,
    ) -> Result<HostHttpRequest, PluginError> {
        self.build_list_request(request)
    }

    fn parse_random_response(
        &self,
        request: &SourceRequest,
        response: HostHttpResponse,
    ) -> Result<WallpaperPage, PluginError> {
        let mut all_request = request.clone();
        all_request.limit = u16::MAX;
        all_request.cursor = None;
        let mut page = self.parse_list_response(&all_request, response)?;
        deterministic_shuffle(&mut page.items, request.context.random_seed);
        if page.items.len() > usize::from(request.limit.max(1)) {
            page.items.truncate(usize::from(request.limit.max(1)));
        }
        Ok(page)
    }
}

fn paginate_earth_view(
    mut items: Vec<WallpaperItem>,
    request: &SourceRequest,
) -> Result<WallpaperPage, PluginError> {
    if let Some(raw) = request.cursor.as_deref().and_then(|c| c.strip_prefix("s:")) {
        let (seed_str, page_str) = raw
            .split_once(':')
            .ok_or_else(|| PluginError::InvalidConfig("invalid Earth View cursor".into()))?;
        let seed = seed_str
            .parse::<u64>()
            .map_err(|_| PluginError::InvalidConfig("invalid Earth View cursor seed".into()))?;
        let page = page_str
            .parse::<usize>()
            .ok()
            .filter(|v| *v >= 1)
            .ok_or_else(|| PluginError::InvalidConfig("invalid Earth View cursor page".into()))?;
        deterministic_shuffle(&mut items, seed);
        let limit = usize::from(request.limit.max(1));
        let start = (page - 1).saturating_mul(limit);
        let total = items.len();
        let slice: Vec<WallpaperItem> = items.into_iter().skip(start).take(limit).collect();
        let next_cursor =
            (start.saturating_add(slice.len()) < total).then(|| format!("s:{seed}:{}", page + 1));
        return Ok(WallpaperPage {
            items: slice,
            next_cursor,
        });
    }
    if request.cursor.is_none() && request.context.random_seed != 0 && items.len() > 1 {
        let seed = request.context.random_seed;
        deterministic_shuffle(&mut items, seed);
        let limit = usize::from(request.limit.max(1));
        let total = items.len();
        let slice: Vec<WallpaperItem> = items.into_iter().take(limit).collect();
        let next_cursor = (slice.len() < total).then(|| format!("s:{seed}:2"));
        return Ok(WallpaperPage {
            items: slice,
            next_cursor,
        });
    }
    paginate_items(items, request)
}

/// Fisher–Yates driven only by the host-provided seed. Keeping this tiny PRNG
/// local avoids pulling an operating-system random backend into a no-WASI
/// plugin while preserving reproducible random results.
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

#[derive(Debug, Deserialize)]
struct Catalog {
    schema_version: u32,
    items: Vec<EarthViewEntry>,
}

#[derive(Debug, Deserialize)]
struct ArchivedEntry {
    country: String,
    #[serde(default)]
    region: String,
    image: Url,
    map: Url,
}

impl ArchivedEntry {
    fn into_entry(self) -> Option<EarthViewEntry> {
        let id = self
            .image
            .path_segments()?
            .next_back()?
            .strip_suffix(".jpg")?;
        if id.is_empty() || !id.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        let coordinates = self.map.path().split_once('@').and_then(|(_, location)| {
            let mut parts = location.split(',');
            let latitude = parts.next()?.parse::<f64>().ok()?;
            let longitude = parts.next()?.parse::<f64>().ok()?;
            ((-90.0..=90.0).contains(&latitude) && (-180.0..=180.0).contains(&longitude))
                .then_some((latitude, longitude))
        });
        let title = [&self.region, &self.country]
            .into_iter()
            .filter(|part| !part.trim().is_empty())
            .map(|part| part.as_str())
            .collect::<Vec<_>>()
            .join(", ");
        Some(EarthViewEntry {
            id: id.into(),
            title: if title.is_empty() {
                format!("Earth View {id}")
            } else {
                title
            },
            image_url: self.image,
            source_page_url: self.map,
            country: self.country,
            region: self.region,
            latitude: coordinates.map(|point| point.0),
            longitude: coordinates.map(|point| point.1),
            attribution: String::new(),
            width: None,
            height: None,
        })
    }
}

#[derive(Debug, Deserialize)]
struct EarthViewEntry {
    id: String,
    title: String,
    image_url: Url,
    source_page_url: Url,
    country: String,
    region: String,
    #[serde(default)]
    latitude: Option<f64>,
    #[serde(default)]
    longitude: Option<f64>,
    attribution: String,
    #[serde(default)]
    width: Option<u32>,
    #[serde(default)]
    height: Option<u32>,
}

impl EarthViewEntry {
    fn into_item(self) -> Option<WallpaperItem> {
        if !is_https(&self.image_url) || !is_https(&self.source_page_url) {
            return None;
        }
        Some(WallpaperItem {
            id: self.id,
            title: Some(self.title),
            description: Some(format!("{}, {}", self.region, self.country)),
            author: None,
            source_page_url: self.source_page_url,
            license: Some(License {
                name: "Google Earth attribution and usage terms".into(),
                url: Url::parse("https://www.google.com/help/terms_maps/").ok(),
            }),
            attribution: (!self.attribution.trim().is_empty()).then_some(self.attribution),
            published_at: None,
            tags: [self.region.clone(), self.country.clone()]
                .into_iter()
                .filter(|part| !part.trim().is_empty())
                .collect(),
            content_rating: ContentRating::Safe,
            location: Some(Location {
                country: (!self.country.trim().is_empty()).then_some(self.country),
                region: (!self.region.trim().is_empty()).then_some(self.region),
                latitude: self.latitude,
                longitude: self.longitude,
            }),
            variants: vec![WallpaperVariant {
                url: self.image_url,
                mime_type: None,
                width: self.width,
                height: self.height,
                file_size: None,
                checksum: None,
            }],
            metadata: BTreeMap::new(),
        })
    }
}

fn is_https(url: &Url) -> bool {
    url.scheme() == "https" && url.host_str().is_some()
}

fn resolve_catalog_url(
    config: &BTreeMap<String, serde_json::Value>,
) -> Result<(Url, NetworkScope), PluginError> {
    if let Some(raw) = config
        .get("catalog_url")
        .and_then(serde_json::Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        let url = Url::parse(raw).map_err(|error| PluginError::InvalidConfig(error.to_string()))?;
        if url.scheme() != "https" || url.host_str().is_none() {
            return Err(PluginError::InvalidConfig(
                "catalog_url must be an absolute HTTPS URL".into(),
            ));
        }
        return Ok((
            url,
            NetworkScope::ConfiguredUrl {
                config_key: "catalog_url".into(),
            },
        ));
    }
    Ok((
        Url::parse(DEFAULT_CATALOG_URL).unwrap(),
        NetworkScope::DeclaredHost,
    ))
}

fn catalog_url(config: &BTreeMap<String, serde_json::Value>) -> Result<Url, PluginError> {
    resolve_catalog_url(config).map(|(url, _)| url)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_default_archive_with_pagination_and_real_location_only() {
        let mut request = SourceRequest {
            context: Default::default(),
            config: BTreeMap::new(),
            query: None,
            cursor: None,
            limit: 1,
        };
        let response = || HostHttpResponse {
            status: 200,
            content_type: Some("application/json".into()),
            body: include_bytes!("../tests/fixtures/archive.json").to_vec(),
        };
        let first = GoogleEarthViewPlugin
            .parse_list_response(&request, response())
            .unwrap();
        assert_eq!(first.next_cursor.as_deref(), Some("2"));
        let item = &first.items[0];
        assert_eq!(item.id, "1003");
        assert_eq!(item.title.as_deref(), Some("Australia"));
        assert!(item.attribution.is_none() && item.author.is_none() && item.description.is_none());
        let location = item.location.as_ref().unwrap();
        assert_eq!(location.latitude, Some(-10.040181));
        assert_eq!(location.longitude, Some(143.560709));
        assert!(location.region.is_none());
        request.cursor = first.next_cursor;
        let next = GoogleEarthViewPlugin
            .parse_list_response(&request, response())
            .unwrap();
        assert_eq!(next.items[0].id, "1004");
        assert!(next.next_cursor.is_none());
        request.cursor = None;
        request
            .config
            .insert("region".into(), serde_json::json!("tamarugal"));
        let filtered = GoogleEarthViewPlugin
            .parse_list_response(&request, response())
            .unwrap();
        assert_eq!(filtered.items[0].id, "1004");
        assert!(filtered.next_cursor.is_none());
    }

    #[test]
    fn parses_versioned_catalog_and_region_filter() {
        let request = SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([
                (
                    "catalog_url".into(),
                    serde_json::json!("https://catalog.example/earth-view.json"),
                ),
                ("region".into(), serde_json::json!("greenland")),
            ]),
            query: None,
            cursor: None,
            limit: 20,
        };
        let body = include_bytes!("../tests/fixtures/catalog.json");
        let page = GoogleEarthViewPlugin
            .parse_list_response(
                &request,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: body.to_vec(),
                },
            )
            .unwrap();
        assert_eq!(page.items.len(), 1);
        assert_eq!(page.items[0].id, "greenland-1");
    }

    #[test]
    fn omitted_or_empty_catalog_url_falls_back_to_default_archive() {
        for config in [
            BTreeMap::new(),
            BTreeMap::from([("catalog_url".into(), serde_json::json!("   "))]),
        ] {
            let req = SourceRequest {
                context: Default::default(),
                config: config.clone(),
                query: None,
                cursor: None,
                limit: 10,
            };
            assert!(GoogleEarthViewPlugin.validate_config(&config).is_ok());
            let built = GoogleEarthViewPlugin.build_list_request(&req).unwrap();
            assert_eq!(built.url.as_str(), DEFAULT_CATALOG_URL);
            assert_eq!(built.network_scope, NetworkScope::DeclaredHost);
            assert!(wallpaper_plugin_sdk::request_is_allowed(
                &GoogleEarthViewPlugin.manifest(),
                &built,
                &config
            ));
        }
    }

    #[test]
    fn handles_empty_catalog_and_http_error() {
        let request = SourceRequest {
            context: Default::default(),
            config: BTreeMap::from([(
                "catalog_url".into(),
                serde_json::json!("https://catalog.example/earth-view.json"),
            )]),
            query: None,
            cursor: None,
            limit: 20,
        };
        let empty = GoogleEarthViewPlugin
            .parse_list_response(
                &request,
                HostHttpResponse {
                    status: 200,
                    content_type: Some("application/json".into()),
                    body: br#"{"schema_version":1,"items":[]}"#.to_vec(),
                },
            )
            .unwrap();
        assert!(empty.items.is_empty());
        assert!(matches!(
            GoogleEarthViewPlugin.parse_list_response(
                &request,
                HostHttpResponse {
                    status: 404,
                    content_type: None,
                    body: Vec::new(),
                }
            ),
            Err(PluginError::HttpStatus(404))
        ));
    }
}
