use std::collections::{BTreeMap, BTreeSet};

use chrono::{DateTime, Utc};
use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, HostHttpResponse, License, Location, PluginError, SourceRequest,
    WallpaperItem, WallpaperPage, WallpaperVariant, ensure_success, page_number,
};

use crate::parse_picsum_cursor;

#[derive(Debug, Deserialize)]
struct SearchEnvelope {
    results: Vec<Photo>,
    #[serde(default)]
    total_pages: Option<u32>,
}

#[derive(Debug, Deserialize)]
struct Photo {
    id: String,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    alt_description: Option<String>,
    width: u32,
    height: u32,
    #[serde(default)]
    created_at: Option<DateTime<Utc>>,
    urls: PhotoUrls,
    links: PhotoLinks,
    user: PhotoUser,
    #[serde(default)]
    color: Option<String>,
    #[serde(default)]
    location: Option<PhotoLocation>,
    #[serde(default)]
    tags: Vec<PhotoTag>,
}

#[derive(Debug, Deserialize)]
struct PhotoUrls {
    raw: Url,
    full: Url,
    regular: Url,
}

#[derive(Debug, Deserialize)]
struct PhotoLinks {
    html: Url,
    download_location: Url,
}

#[derive(Debug, Deserialize)]
struct PhotoUser {
    name: String,
    links: UserLinks,
}

#[derive(Debug, Deserialize)]
struct UserLinks {
    html: Url,
}

#[derive(Debug, Deserialize)]
struct PhotoLocation {
    #[serde(default)]
    country: Option<String>,
    #[serde(default)]
    position: Option<Position>,
}

#[derive(Debug, Deserialize)]
struct Position {
    #[serde(default)]
    latitude: Option<f64>,
    #[serde(default)]
    longitude: Option<f64>,
}

#[derive(Debug, Deserialize)]
struct PhotoTag {
    title: String,
}

#[derive(Debug, Clone, Deserialize)]
struct PicsumPhoto {
    id: String,
    author: String,
    width: u32,
    height: u32,
    url: Url,
    download_url: Url,
}

pub(crate) fn parse_response(
    request: &SourceRequest,
    response: HostHttpResponse,
    mode: &str,
    query: &str,
    has_access_key: bool,
    force_random: bool,
) -> Result<WallpaperPage, PluginError> {
    ensure_success(&response)?;
    let value: serde_json::Value = serde_json::from_slice(&response.body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let random = force_random || mode == "random";

    if is_picsum_payload(&value, has_access_key) {
        return parse_picsum_response(request, value, mode, query, random);
    }

    let (photos, total_pages) = if value.get("results").is_some() {
        let envelope: SearchEnvelope = serde_json::from_value(value)
            .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
        (envelope.results, envelope.total_pages)
    } else if value.is_array() {
        (
            serde_json::from_value(value)
                .map_err(|error| PluginError::InvalidResponse(error.to_string()))?,
            None,
        )
    } else {
        (
            vec![
                serde_json::from_value(value)
                    .map_err(|error| PluginError::InvalidResponse(error.to_string()))?,
            ],
            None,
        )
    };
    let current_page = if random {
        1
    } else {
        page_number(request.cursor.as_deref())?
    };
    let next_cursor = if random {
        (!photos.is_empty()).then(|| format!("random:{}", request.context.random_seed))
    } else if total_pages.is_some_and(|total| current_page < total)
        || total_pages.is_none() && photos.len() >= usize::from(request.limit.clamp(1, 30))
    {
        Some((current_page + 1).to_string())
    } else {
        None
    };
    Ok(WallpaperPage {
        items: photos
            .into_iter()
            .filter(|photo| !is_watermarked_plus_photo(photo))
            .map(Photo::into_item)
            .collect(),
        next_cursor,
    })
}

/// Matches Variety's UnsplashDownloader exclusion of watermarked Unsplash+ URLs.
fn is_watermarked_plus_photo(photo: &Photo) -> bool {
    photo.urls.full.host_str() == Some("plus.unsplash.com")
        || photo.urls.raw.host_str() == Some("plus.unsplash.com")
}

fn is_picsum_payload(value: &serde_json::Value, has_access_key: bool) -> bool {
    let Some(array) = value.as_array() else {
        return false;
    };
    match array.first() {
        Some(first) => first.get("download_url").is_some() && first.get("urls").is_none(),
        None => !has_access_key,
    }
}

fn parse_picsum_response(
    request: &SourceRequest,
    value: serde_json::Value,
    mode: &str,
    query: &str,
    random: bool,
) -> Result<WallpaperPage, PluginError> {
    let photos: Vec<PicsumPhoto> = serde_json::from_value(value)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let fetched_count = photos.len();
    let limit = usize::from(request.limit.clamp(1, 100));
    if mode == "search" || !query.trim().is_empty() && request.query.is_some() {
        return Err(PluginError::InvalidConfig("Picsum does not provide keyword search; no unrelated catalogue results were substituted".into()));
    }

    // Curate for desktop wallpaper quality: skip repetitive early commercial
    // laptop/office stock bundles, reject portraits and low-resolution photos,
    // and enforce author diversity so one photographer never dominates a batch.
    let mut curated: Vec<PicsumPhoto> = photos
        .iter()
        .filter(|photo| is_curated_desktop_picsum(photo))
        .cloned()
        .collect();
    if curated.is_empty() {
        curated = photos
            .into_iter()
            .filter(|photo| photo.width >= photo.height)
            .collect();
    }

    let mut seen_authors = BTreeSet::new();
    let mut diverse = Vec::with_capacity(curated.len());
    let mut overflow = Vec::new();
    for photo in curated {
        if seen_authors.insert(photo.author.to_ascii_lowercase()) {
            diverse.push(photo);
        } else {
            overflow.push(photo);
        }
    }
    diverse.extend(overflow);

    let mut items: Vec<WallpaperItem> = diverse.into_iter().map(PicsumPhoto::into_item).collect();
    if random {
        deterministic_shuffle(&mut items, request.context.random_seed);
        items.truncate(limit);
        let next_cursor =
            (!items.is_empty()).then(|| format!("random:{}", request.context.random_seed));
        return Ok(WallpaperPage { items, next_cursor });
    }

    // Catalogue pagination must not reorder each page when the host supplies a
    // new execution seed; randomness belongs only to the explicit random mode.
    let (picsum_page, offset) = parse_picsum_cursor(request.cursor.as_deref())?;
    let total_curated = items.len();
    let slice: Vec<WallpaperItem> = items.into_iter().skip(offset).take(limit).collect();
    let consumed = offset.saturating_add(slice.len());
    let next_cursor = if consumed < total_curated {
        Some(format!("{picsum_page}:{consumed}"))
    } else if fetched_count >= 100 && picsum_page < 15 {
        Some(format!("{}:0", picsum_page + 1))
    } else {
        None
    };
    Ok(WallpaperPage {
        items: slice,
        next_cursor,
    })
}

fn is_curated_desktop_picsum(photo: &PicsumPhoto) -> bool {
    let blocked_author = matches!(photo.author.trim(), "Alejandro Escamilla" | "Paul Jarvis");
    if blocked_author {
        return false;
    }
    // Require crisp desktop widescreen photography (>= 1920px wide, aspect >= 1.3:1).
    photo.width >= 1920 && u64::from(photo.width) * 10 >= u64::from(photo.height) * 13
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

impl PicsumPhoto {
    fn into_item(self) -> WallpaperItem {
        let mut metadata = BTreeMap::new();
        metadata.insert("unsplash.provider".into(), serde_json::json!("picsum"));
        WallpaperItem {
            id: format!("picsum:{}", self.id),
            title: Some(format!("Photo by {}", self.author)),
            description: None,
            author: Some(Author {
                name: self.author.clone(),
                url: None,
            }),
            source_page_url: self.url,
            license: Some(License {
                name: "Unsplash License".into(),
                url: Url::parse("https://unsplash.com/license").ok(),
            }),
            attribution: Some(format!(
                "Photo by {} on Unsplash via Lorem Picsum",
                self.author
            )),
            published_at: None,
            tags: Vec::new(),
            content_rating: ContentRating::Unknown,
            location: None,
            variants: vec![unsplash_variant(self.download_url, self.width, self.height)],
            metadata,
        }
    }
}

impl Photo {
    fn into_item(self) -> WallpaperItem {
        let mut author_url = self.user.links.html;
        author_url
            .query_pairs_mut()
            .append_pair("utm_source", "wallpaper")
            .append_pair("utm_medium", "referral");
        let position = self
            .location
            .as_ref()
            .and_then(|location| location.position.as_ref());
        let location = self.location.as_ref().map(|source| Location {
            country: source.country.clone(),
            region: None,
            latitude: position.and_then(|value| value.latitude),
            longitude: position.and_then(|value| value.longitude),
        });
        let mut metadata = BTreeMap::new();
        metadata.insert(
            "unsplash.download_location".into(),
            serde_json::json!(self.links.download_location),
        );
        if let Some(color) = self.color {
            metadata.insert("unsplash.color".into(), serde_json::json!(color));
        }
        WallpaperItem {
            id: self.id,
            title: self.description.clone().or(self.alt_description.clone()),
            description: self.description.or(self.alt_description),
            author: Some(Author {
                name: self.user.name.clone(),
                url: Some(author_url),
            }),
            source_page_url: self.links.html,
            license: Some(License {
                name: "Unsplash License".into(),
                url: Url::parse("https://unsplash.com/license").ok(),
            }),
            attribution: Some(format!("Photo by {} on Unsplash", self.user.name)),
            published_at: self.created_at,
            tags: self.tags.into_iter().map(|tag| tag.title).collect(),
            content_rating: ContentRating::Safe,
            location,
            variants: vec![
                unsplash_variant(self.urls.raw, self.width, self.height),
                unsplash_variant(self.urls.full, self.width, self.height),
                WallpaperVariant {
                    url: self.urls.regular,
                    mime_type: Some("image/jpeg".into()),
                    width: Some(1080),
                    height: None,
                    file_size: None,
                    checksum: None,
                },
            ],
            metadata,
        }
    }
}

fn unsplash_variant(url: Url, width: u32, height: u32) -> WallpaperVariant {
    WallpaperVariant {
        url,
        mime_type: Some("image/jpeg".into()),
        width: Some(width),
        height: Some(height),
        file_size: None,
        checksum: None,
    }
}
