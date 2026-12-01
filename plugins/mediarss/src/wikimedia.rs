use std::collections::BTreeMap;

use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, License, PluginError, WallpaperItem, WallpaperPage, WallpaperVariant,
};

#[derive(Debug, Deserialize)]
struct CommonsResponse {
    #[serde(default)]
    query: Option<CommonsQuery>,
    #[serde(default, rename = "continue")]
    cont: Option<CommonsContinue>,
}

#[derive(Debug, Deserialize)]
struct CommonsContinue {
    #[serde(default)]
    gcmcontinue: Option<String>,
}

#[derive(Debug, Deserialize)]
struct CommonsQuery {
    #[serde(default)]
    pages: BTreeMap<String, CommonsPage>,
}

#[derive(Debug, Deserialize)]
struct CommonsPage {
    pageid: u64,
    title: String,
    #[serde(default)]
    imageinfo: Vec<CommonsImageInfo>,
}

#[derive(Debug, Deserialize)]
struct CommonsImageInfo {
    url: String,
    #[serde(default)]
    thumburl: Option<String>,
    #[serde(default)]
    thumbwidth: Option<u32>,
    #[serde(default)]
    thumbheight: Option<u32>,
    #[serde(default)]
    descriptionurl: Option<String>,
    #[serde(default)]
    width: Option<u32>,
    #[serde(default)]
    height: Option<u32>,
    #[serde(default)]
    size: Option<u64>,
    #[serde(default)]
    mime: Option<String>,
    #[serde(default)]
    extmetadata: BTreeMap<String, ExtMetaValue>,
}

#[derive(Debug, Deserialize)]
struct ExtMetaValue {
    #[serde(default)]
    value: Option<serde_json::Value>,
}

pub(crate) fn build_wikimedia_category_url(
    category: &str,
    cursor: Option<&str>,
    limit: u16,
) -> Url {
    let fetch_limit = limit.saturating_mul(2).clamp(20, 50);
    let mut url = Url::parse("https://commons.wikimedia.org/w/api.php").unwrap();
    {
        let mut pairs = url.query_pairs_mut();
        pairs
            .append_pair("action", "query")
            .append_pair("format", "json")
            .append_pair("generator", "categorymembers")
            .append_pair("gcmtitle", category)
            .append_pair("gcmtype", "file")
            .append_pair("gcmsort", "timestamp")
            .append_pair("gcmdir", "desc")
            .append_pair("gcmlimit", &fetch_limit.to_string())
            .append_pair("prop", "imageinfo")
            .append_pair("iiprop", "url|size|mime|extmetadata")
            .append_pair("iiurlwidth", "3840");
        if let Some(token) = cursor.map(str::trim).filter(|value| !value.is_empty()) {
            pairs.append_pair("gcmcontinue", token);
        }
    }
    url
}

pub(crate) fn parse_wikimedia_category_json(
    body: &[u8],
    limit: usize,
    random_seed: u64,
) -> Result<WallpaperPage, PluginError> {
    let payload: CommonsResponse = serde_json::from_slice(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let mut items = Vec::new();
    if let Some(query) = payload.query {
        for page in query.pages.into_values() {
            let Some(info) = page.imageinfo.into_iter().next() else {
                continue;
            };
            let mime = info.mime.as_deref().unwrap_or("");
            if !matches!(mime, "image/jpeg" | "image/png" | "image/webp") {
                continue;
            }
            let (Some(width), Some(height)) = (info.width, info.height) else {
                continue;
            };
            // Keep high-resolution desktop landscape photography (1.2:1 to 2.8:1)
            // and skip ultra-thin strip panoramas that look tiny in a wallpaper grid.
            if width < 1920
                || height == 0
                || u64::from(width) * 10 < u64::from(height) * 12
                || u64::from(width) * 10 > u64::from(height) * 28
            {
                continue;
            }
            let Ok(orig_url) = Url::parse(&info.url) else {
                continue;
            };
            if orig_url.scheme() != "https" {
                continue;
            }
            // Many Wikimedia Featured Pictures are 30-80 MB 10K+ camera originals.
            // Prefer the crisp 4K (3840px) rendition when the raw file is oversized
            // so infinite scrolling stays fast without sacrificing desktop sharpness.
            let oversized = width > 4096 || info.size.is_some_and(|bytes| bytes > 4_000_000);
            let thumb_variant = info
                .thumburl
                .as_deref()
                .and_then(|raw| Url::parse(raw).ok())
                .filter(|url| url.scheme() == "https")
                .map(|url| WallpaperVariant {
                    url,
                    mime_type: Some("image/jpeg".into()),
                    width: info.thumbwidth,
                    height: info.thumbheight,
                    file_size: None,
                    checksum: None,
                });
            let orig_variant = WallpaperVariant {
                url: orig_url,
                mime_type: info.mime,
                width: Some(width),
                height: Some(height),
                file_size: info.size,
                checksum: None,
            };
            let variants = match (oversized, thumb_variant) {
                (true, Some(thumb)) => vec![thumb],
                (false, Some(thumb)) => vec![orig_variant, thumb],
                _ => vec![orig_variant],
            };
            let source_page_url = info
                .descriptionurl
                .as_deref()
                .and_then(|raw| Url::parse(raw).ok())
                .filter(|url| url.scheme() == "https")
                .unwrap_or_else(|| {
                    Url::parse("https://commons.wikimedia.org/wiki/Commons:Featured_pictures")
                        .unwrap()
                });
            let clean_title = meta_text(&info.extmetadata, "ObjectName").or_else(|| {
                let stripped = page.title.strip_prefix("File:").unwrap_or(&page.title);
                let without_ext = stripped.rsplit_once('.').map_or(stripped, |(head, _)| head);
                let spaced = without_ext.replace('_', " ");
                (!spaced.trim().is_empty()).then_some(spaced)
            });
            let artist = meta_text(&info.extmetadata, "Artist");
            let description = meta_text(&info.extmetadata, "ImageDescription");
            let license_name = meta_text(&info.extmetadata, "LicenseShortName");
            let license_url = meta_text(&info.extmetadata, "LicenseUrl")
                .and_then(|raw| Url::parse(&raw).ok())
                .filter(|url| url.scheme() == "https");
            let attribution = artist
                .as_ref()
                .map(|name| format!("{name} via Wikimedia Commons"));
            items.push(WallpaperItem {
                id: format!("commons:{}", page.pageid),
                title: clean_title,
                description,
                author: artist.map(|name| Author { name, url: None }),
                source_page_url,
                license: license_name.map(|name| License {
                    name,
                    url: license_url,
                }),
                attribution,
                published_at: None,
                tags: vec!["wikimedia".into(), "featured".into()],
                content_rating: ContentRating::Safe,
                location: None,
                variants,
                metadata: BTreeMap::from([(
                    "mediarss.provider".into(),
                    serde_json::json!("wikimedia_featured"),
                )]),
            });
        }
    }
    if random_seed != 0 && items.len() > 1 {
        deterministic_shuffle(&mut items, random_seed);
    }
    items.truncate(limit.max(1));
    let next_cursor = payload
        .cont
        .and_then(|cont| cont.gcmcontinue)
        .filter(|token| !token.trim().is_empty());
    Ok(WallpaperPage { items, next_cursor })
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

fn meta_text(map: &BTreeMap<String, ExtMetaValue>, key: &str) -> Option<String> {
    let raw = map.get(key)?.value.as_ref()?.as_str()?;
    let stripped = strip_html(raw);
    let collapsed = stripped.split_whitespace().collect::<Vec<_>>().join(" ");
    (!collapsed.is_empty()).then_some(collapsed)
}

fn strip_html(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut in_tag = false;
    for ch in input.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => {
                in_tag = false;
                out.push(' ');
            }
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    quick_xml::escape::unescape(&out)
        .map(|value| value.into_owned())
        .unwrap_or(out)
}
