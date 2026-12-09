use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, License, PluginError, WallpaperItem, WallpaperPage, WallpaperVariant,
};

#[derive(Debug, Deserialize)]
struct StillFeedDocument {
    #[serde(default)]
    schema_version: Option<u32>,
    #[serde(default)]
    version: Option<String>,
    #[serde(default)]
    feed_url: Option<String>,
    #[serde(default)]
    next_cursor: Option<String>,
    #[serde(default)]
    next_url: Option<String>,
    #[serde(default)]
    items: Vec<serde_json::Value>,
}

#[derive(Debug, Deserialize)]
struct StillFeedItem {
    id: String,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    page_url: Option<String>,
    #[serde(default)]
    author: Option<StillFeedAuthor>,
    #[serde(default)]
    license: Option<StillFeedLicense>,
    #[serde(default)]
    attribution: Option<String>,
    #[serde(default)]
    published_at: Option<String>,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    content_rating: Option<String>,
    #[serde(default)]
    variants: Vec<StillFeedVariant>,
}

#[derive(Debug, Deserialize)]
#[serde(untagged)]
enum StillFeedAuthor {
    Name(String),
    Object {
        name: String,
        #[serde(default)]
        url: Option<String>,
    },
}

#[derive(Debug, Deserialize)]
struct StillFeedLicense {
    name: String,
    #[serde(default)]
    url: Option<String>,
}

#[derive(Debug, Deserialize)]
struct StillFeedVariant {
    url: String,
    #[serde(default)]
    mime_type: Option<String>,
    #[serde(default)]
    width: Option<u32>,
    #[serde(default)]
    height: Option<u32>,
    #[serde(default)]
    file_size: Option<u64>,
    #[serde(default)]
    sha256: Option<String>,
    #[serde(default)]
    checksum: Option<String>,
}

#[derive(Debug, Deserialize)]
struct JsonFeedItem {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    summary: Option<String>,
    #[serde(default)]
    content_text: Option<String>,
    #[serde(default)]
    image: Option<String>,
    #[serde(default)]
    banner_image: Option<String>,
    #[serde(default)]
    date_published: Option<String>,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    authors: Vec<JsonFeedAuthor>,
    #[serde(default)]
    attachments: Vec<JsonFeedAttachment>,
}

#[derive(Debug, Deserialize)]
struct JsonFeedAuthor {
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    url: Option<String>,
}

#[derive(Debug, Deserialize)]
struct JsonFeedAttachment {
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    mime_type: Option<String>,
    #[serde(default)]
    size_in_bytes: Option<u64>,
}

pub(crate) fn looks_like_json(body: &[u8], content_type: Option<&str>) -> bool {
    if content_type.is_some_and(|ct| ct.to_ascii_lowercase().contains("json")) {
        return true;
    }
    body.iter()
        .copied()
        .find(|byte| !byte.is_ascii_whitespace())
        == Some(b'{')
}

pub(crate) fn parse_json_feed(body: &[u8], feed_url: &Url) -> Result<WallpaperPage, PluginError> {
    if body.len() > 4 * 1024 * 1024 {
        return Err(PluginError::InvalidResponse("feed exceeds 4 MiB".into()));
    }
    let doc: StillFeedDocument = serde_json::from_slice(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;

    let is_still_feed = doc.schema_version == Some(1);
    let is_json_feed = doc
        .version
        .as_deref()
        .is_some_and(|v| v.starts_with("https://jsonfeed.org/version/"));
    if !is_still_feed && !is_json_feed {
        return Err(PluginError::InvalidResponse(
            "expected still-feed schema_version=1 or JSON Feed 1.x".into(),
        ));
    }

    let base_url = doc
        .feed_url
        .as_deref()
        .and_then(|raw| parse_https_url(raw, feed_url))
        .unwrap_or_else(|| feed_url.clone());
    let next_cursor = doc
        .next_cursor
        .or(doc.next_url)
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .and_then(|raw| {
            let resolved = base_url.join(&raw).ok()?;
            (resolved.scheme() == "https"
                && resolved.host_str() == feed_url.host_str()
                && resolved.port_or_known_default() == feed_url.port_or_known_default()
                && resolved.username().is_empty()
                && resolved.password().is_none())
            .then(|| resolved.to_string())
        });

    let mut items = Vec::new();
    for raw_item in doc.items.into_iter().take(200) {
        if is_still_feed {
            let Ok(item) = serde_json::from_value::<StillFeedItem>(raw_item) else {
                continue;
            };
            if let Some(converted) = convert_still_item(item, &base_url) {
                items.push(converted);
            }
        } else {
            let Ok(item) = serde_json::from_value::<JsonFeedItem>(raw_item) else {
                continue;
            };
            if let Some(converted) = convert_json_feed_item(item, &base_url) {
                items.push(converted);
            }
        }
    }

    Ok(WallpaperPage { items, next_cursor })
}

fn convert_still_item(item: StillFeedItem, base_url: &Url) -> Option<WallpaperItem> {
    let id = item.id.trim();
    if id.is_empty() {
        return None;
    }
    let variants = item
        .variants
        .into_iter()
        .filter_map(|v| {
            let url = parse_https_url(&v.url, base_url)?;
            let checksum = normalize_sha256(v.sha256.or(v.checksum));
            Some(WallpaperVariant {
                url,
                mime_type: v.mime_type,
                width: v.width,
                height: v.height,
                file_size: v.file_size,
                checksum,
            })
        })
        .collect::<Vec<_>>();
    if variants.is_empty() {
        return None;
    }
    let source_page_url = item
        .page_url
        .as_deref()
        .and_then(|raw| parse_https_url(raw, base_url))
        .unwrap_or_else(|| base_url.clone());
    let author = item.author.map(|a| match a {
        StillFeedAuthor::Name(name) => Author { name, url: None },
        StillFeedAuthor::Object { name, url } => Author {
            name,
            url: url
                .as_deref()
                .and_then(|raw| parse_https_url(raw, base_url)),
        },
    });
    let license = item.license.map(|l| License {
        name: l.name,
        url: l
            .url
            .as_deref()
            .and_then(|raw| parse_https_url(raw, base_url)),
    });
    let published_at = item
        .published_at
        .as_deref()
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.with_timezone(&Utc));
    let content_rating = match item.content_rating.as_deref() {
        Some("safe") => ContentRating::Safe,
        Some("sketchy") => ContentRating::Sketchy,
        Some("adult") => ContentRating::Adult,
        _ => ContentRating::Unknown,
    };
    Some(WallpaperItem {
        id: id.to_owned(),
        title: item.title,
        description: item.description,
        author,
        source_page_url,
        license,
        attribution: item.attribution,
        published_at,
        tags: item
            .tags
            .into_iter()
            .map(|t| t.trim().to_owned())
            .filter(|t| !t.is_empty())
            .take(32)
            .collect(),
        content_rating,
        location: None,
        variants,
        metadata: BTreeMap::new(),
    })
}

fn convert_json_feed_item(item: JsonFeedItem, base_url: &Url) -> Option<WallpaperItem> {
    let mut variants = Vec::new();
    for att in item.attachments {
        let Some(url_raw) = att.url else {
            continue;
        };
        if let Some(mime) = att.mime_type.as_deref()
            && !mime.to_ascii_lowercase().starts_with("image/")
        {
            continue;
        }
        if let Some(url) = parse_https_url(&url_raw, base_url) {
            variants.push(WallpaperVariant {
                url,
                mime_type: att.mime_type,
                width: None,
                height: None,
                file_size: att.size_in_bytes,
                checksum: None,
            });
        }
    }
    for raw in [item.image, item.banner_image].into_iter().flatten() {
        if let Some(url) = parse_https_url(&raw, base_url)
            && !variants.iter().any(|v| v.url == url)
        {
            variants.push(WallpaperVariant {
                url,
                mime_type: None,
                width: None,
                height: None,
                file_size: None,
                checksum: None,
            });
        }
    }
    if variants.is_empty() {
        return None;
    }
    let id = item
        .id
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| variants[0].url.as_str().to_owned());
    let source_page_url = item
        .url
        .as_deref()
        .and_then(|raw| parse_https_url(raw, base_url))
        .unwrap_or_else(|| base_url.clone());
    let author = item.authors.into_iter().find_map(|a| {
        let name = a.name?.trim().to_owned();
        if name.is_empty() {
            return None;
        }
        Some(Author {
            name,
            url: a
                .url
                .as_deref()
                .and_then(|raw| parse_https_url(raw, base_url)),
        })
    });
    let published_at = item
        .date_published
        .as_deref()
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.with_timezone(&Utc));
    Some(WallpaperItem {
        id,
        title: item.title,
        description: item.summary.or(item.content_text),
        author,
        source_page_url,
        license: None,
        attribution: None,
        published_at,
        tags: item
            .tags
            .into_iter()
            .map(|t| t.trim().to_owned())
            .filter(|t| !t.is_empty())
            .take(32)
            .collect(),
        content_rating: ContentRating::Unknown,
        location: None,
        variants,
        metadata: BTreeMap::new(),
    })
}

fn parse_https_url(raw: &str, base: &Url) -> Option<Url> {
    let url = base.join(raw.trim()).ok()?;
    (url.scheme() == "https" && url.host_str().is_some()).then_some(url)
}

fn normalize_sha256(raw: Option<String>) -> Option<String> {
    let trimmed = raw?.trim().to_ascii_lowercase();
    let hex = trimmed.strip_prefix("sha256:").unwrap_or(&trimmed);
    if hex.len() == 64 && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        Some(format!("sha256:{hex}"))
    } else {
        None
    }
}
