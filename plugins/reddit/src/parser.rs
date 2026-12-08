use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, PluginError, SourceRequest, WallpaperItem, WallpaperPage,
    WallpaperVariant,
};

#[derive(Debug, Deserialize)]
struct Listing {
    data: ListingData,
}

#[derive(Debug, Deserialize)]
struct ListingData {
    #[serde(default)]
    after: Option<String>,
    children: Vec<ListingChild>,
}

#[derive(Debug, Deserialize)]
struct ListingChild {
    data: Post,
}

#[derive(Debug, Deserialize)]
pub(crate) struct Post {
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    name: Option<String>,
    title: String,
    #[serde(default)]
    author: String,
    permalink: String,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    url_overridden_by_dest: Option<String>,
    #[serde(default)]
    over_18: bool,
    #[serde(default)]
    pub(crate) created_utc: Option<f64>,
    #[serde(default)]
    removed_by_category: Option<String>,
    #[serde(default)]
    promoted: bool,
    #[serde(default)]
    is_promoted: bool,
    #[serde(default)]
    stickied: bool,
    #[serde(default)]
    is_video: bool,
    #[serde(default)]
    preview: Option<Preview>,
    #[serde(default)]
    gallery_data: Option<GalleryData>,
    #[serde(default)]
    media_metadata: Option<BTreeMap<String, MediaMetadataItem>>,
}

#[derive(Debug, Deserialize)]
struct Preview {
    #[serde(default)]
    images: Vec<PreviewImage>,
}

#[derive(Debug, Deserialize)]
struct PreviewImage {
    source: PreviewSource,
}

#[derive(Debug, Deserialize)]
struct PreviewSource {
    url: String,
    #[serde(default)]
    width: Option<u32>,
    #[serde(default)]
    height: Option<u32>,
}

#[derive(Debug, Deserialize)]
struct GalleryData {
    #[serde(default)]
    items: Vec<GalleryItem>,
}

#[derive(Debug, Deserialize)]
struct GalleryItem {
    media_id: String,
}

#[derive(Debug, Deserialize)]
struct MediaMetadataItem {
    #[serde(default)]
    status: Option<String>,
    #[serde(default)]
    e: Option<String>,
    #[serde(default)]
    s: Option<MediaVariant>,
    #[serde(default)]
    p: Vec<MediaVariant>,
}

#[derive(Debug, Deserialize)]
struct MediaVariant {
    #[serde(default)]
    u: Option<String>,
    #[serde(default)]
    x: Option<u32>,
    #[serde(default)]
    y: Option<u32>,
}

pub(crate) fn parse_listing_body(
    body: &[u8],
    allow_nsfw: bool,
    request: &SourceRequest,
) -> Result<WallpaperPage, PluginError> {
    let raw: serde_json::Value = serde_json::from_slice(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;

    if raw.get("data").is_some_and(serde_json::Value::is_array) {
        return crate::archive::parse(request, raw, allow_nsfw);
    }

    let listing: Listing = serde_json::from_value(raw)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let items: Vec<WallpaperItem> = listing
        .data
        .children
        .into_iter()
        .filter_map(|child| child.data.into_item(allow_nsfw))
        .take(usize::from(request.limit.clamp(1, 100)))
        .collect();
    Ok(WallpaperPage {
        items,
        next_cursor: listing.data.after,
    })
}

impl Post {
    pub(crate) fn into_item(self, allow_nsfw: bool) -> Option<WallpaperItem> {
        if self.removed_by_category.is_some()
            || (self.over_18 && !allow_nsfw)
            || self.promoted
            || self.is_promoted
            || self.stickied
            || self.is_video
        {
            return None;
        }
        let variants = self.extract_variants();
        if variants.is_empty() {
            return None;
        }
        let source_page_url = Url::parse("https://www.reddit.com")
            .ok()?
            .join(&self.permalink)
            .ok()?;
        let item_id = self
            .name
            .filter(|value| !value.trim().is_empty())
            .or_else(|| {
                self.id
                    .filter(|value| !value.trim().is_empty())
                    .map(|id| format!("t3_{id}"))
            })
            .unwrap_or_else(|| self.permalink.clone());
        let author_name = if self.author.trim().is_empty() {
            "[deleted]".to_owned()
        } else {
            self.author
        };
        let author_url = (author_name != "[deleted]")
            .then(|| Url::parse(&format!("https://www.reddit.com/user/{author_name}")).ok())
            .flatten();
        Some(WallpaperItem {
            id: item_id,
            title: Some(self.title),
            description: None,
            author: Some(Author {
                name: author_name.clone(),
                url: author_url,
            }),
            source_page_url,
            license: None,
            attribution: Some(format!(
                "Posted by u/{author_name} on Reddit; rights remain with the owner"
            )),
            published_at: self
                .created_utc
                .and_then(|seconds| DateTime::<Utc>::from_timestamp(seconds as i64, 0)),
            tags: Vec::new(),
            content_rating: if self.over_18 {
                ContentRating::Adult
            } else {
                ContentRating::Unknown
            },
            location: None,
            variants,
            metadata: BTreeMap::new(),
        })
    }

    fn extract_variants(&self) -> Vec<WallpaperVariant> {
        let direct_candidate = self
            .url_overridden_by_dest
            .as_deref()
            .or(self.url.as_deref())
            .and_then(resolve_direct_image_url);
        if let Some(url) = direct_candidate {
            return vec![variant(url, None, None)];
        }

        let gallery_variants = self.extract_gallery_variants();
        if !gallery_variants.is_empty() {
            return gallery_variants;
        }

        if let Some(preview_image) = self
            .preview
            .as_ref()
            .and_then(|preview| preview.images.first())
        {
            let decoded = decode_entities(&preview_image.source.url);
            if is_reddit_image_host(&decoded)
                && let Ok(url) = Url::parse(&decoded)
            {
                return vec![variant(
                    url,
                    preview_image.source.width,
                    preview_image.source.height,
                )];
            }
        }

        Vec::new()
    }

    fn extract_gallery_variants(&self) -> Vec<WallpaperVariant> {
        let Some(metadata) = self.media_metadata.as_ref() else {
            return Vec::new();
        };
        let ordered_ids: Vec<&str> = self
            .gallery_data
            .as_ref()
            .map(|data| {
                data.items
                    .iter()
                    .map(|item| item.media_id.as_str())
                    .collect()
            })
            .filter(|ids: &Vec<&str>| !ids.is_empty())
            .unwrap_or_else(|| metadata.keys().map(String::as_str).collect());

        for media_id in ordered_ids {
            let Some(entry) = metadata.get(media_id) else {
                continue;
            };
            if entry.status.as_deref() != Some("valid") || entry.e.as_deref() != Some("Image") {
                continue;
            }
            if let Some(source) = entry.s.as_ref().and_then(media_variant_to_wallpaper) {
                return vec![source];
            }
            if let Some(largest) = entry.p.iter().rev().find_map(media_variant_to_wallpaper) {
                return vec![largest];
            }
        }
        Vec::new()
    }
}

fn media_variant_to_wallpaper(item: &MediaVariant) -> Option<WallpaperVariant> {
    let raw = item.u.as_deref()?;
    let decoded = decode_entities(raw);
    if !is_reddit_image_host(&decoded) {
        return None;
    }
    let url = Url::parse(&decoded).ok()?;
    Some(variant(url, item.x, item.y))
}

fn variant(url: Url, width: Option<u32>, height: Option<u32>) -> WallpaperVariant {
    WallpaperVariant {
        url,
        mime_type: None,
        width,
        height,
        file_size: None,
        checksum: None,
    }
}

pub(crate) fn resolve_direct_image_url(raw: &str) -> Option<Url> {
    let decoded = decode_entities(raw.trim());
    if is_image_url(&decoded) && is_reddit_image_host(&decoded) {
        return Url::parse(&decoded).ok();
    }
    upgrade_imgur_page_url(&decoded)
}

/// Matches Variety's RedditDownloader behavior for single-image Imgur links
/// like `https://imgur.com/ABC123` -> `https://i.imgur.com/ABC123.jpg`.
fn upgrade_imgur_page_url(raw: &str) -> Option<Url> {
    let url = Url::parse(raw).ok()?;
    if !matches!(url.scheme(), "http" | "https")
        || !matches!(
            url.host_str(),
            Some("imgur.com" | "www.imgur.com" | "m.imgur.com")
        )
    {
        return None;
    }
    let segments: Vec<_> = url
        .path_segments()?
        .filter(|segment| !segment.is_empty())
        .collect();
    let [id] = segments.as_slice() else {
        return None;
    };
    if id.is_empty() || id.contains('.') || !id.bytes().all(|byte| byte.is_ascii_alphanumeric()) {
        return None;
    }
    Url::parse(&format!("https://i.imgur.com/{id}.jpg")).ok()
}

fn is_image_url(value: &str) -> bool {
    let lowercase = value.to_ascii_lowercase();
    [".jpg", ".jpeg", ".png", ".webp"].iter().any(|extension| {
        lowercase
            .split('?')
            .next()
            .is_some_and(|path| path.ends_with(extension))
    })
}

fn is_reddit_image_host(value: &str) -> bool {
    Url::parse(value).ok().is_some_and(|url| {
        url.scheme() == "https"
            && matches!(
                url.host_str(),
                Some("i.redd.it" | "preview.redd.it" | "i.imgur.com")
            )
    })
}

fn decode_entities(value: &str) -> String {
    value.replace("&amp;", "&")
}
