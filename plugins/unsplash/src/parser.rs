use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, HostHttpResponse, License, Location, PluginError, SourceRequest,
    WallpaperItem, WallpaperPage, WallpaperVariant, ensure_success, page_number,
};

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
    #[serde(default)]
    sponsorship: Option<serde_json::Value>,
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

pub(crate) fn parse_response(
    request: &SourceRequest,
    response: HostHttpResponse,
    mode: &str,
    force_random: bool,
) -> Result<WallpaperPage, PluginError> {
    ensure_success(&response)?;
    let value: serde_json::Value = serde_json::from_slice(&response.body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let random = force_random || mode == "random";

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
            .filter(|photo| photo.sponsorship.is_none() && !is_watermarked_plus_photo(photo))
            .map(Photo::into_item)
            .collect(),
        next_cursor,
    })
}

/// Excludes watermarked Unsplash+ URLs.
fn is_watermarked_plus_photo(photo: &Photo) -> bool {
    photo.urls.full.host_str() == Some("plus.unsplash.com")
        || photo.urls.raw.host_str() == Some("plus.unsplash.com")
}

impl Photo {
    fn into_item(self) -> WallpaperItem {
        let mut author_url = self.user.links.html;
        author_url
            .query_pairs_mut()
            .append_pair("utm_source", "Still")
            .append_pair("utm_medium", "referral");
        let mut page_url = self.links.html;
        page_url
            .query_pairs_mut()
            .append_pair("utm_source", "Still")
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
        let (title, description) = resolve_title_and_description(
            self.description.as_deref(),
            self.alt_description.as_deref(),
        );
        WallpaperItem {
            id: self.id,
            title,
            description,
            author: Some(Author {
                name: self.user.name.clone(),
                url: Some(author_url),
            }),
            source_page_url: page_url,
            license: Some(License {
                name: "Unsplash License".into(),
                url: Url::parse("https://unsplash.com/license").ok(),
            }),
            attribution: Some(format!("Photo by {} on Unsplash", self.user.name)),
            published_at: self.created_at,
            tags: self.tags.into_iter().map(|tag| tag.title).collect(),
            content_rating: ContentRating::Safe,
            location,
            variants: [
                Some(unsplash_variant(
                    self.urls.raw.clone(),
                    self.width,
                    self.height,
                )),
                Some(unsplash_variant(self.urls.full, self.width, self.height)),
                scaled_unsplash_variant(&self.urls.raw, self.width, self.height, 2560),
                scaled_unsplash_variant(&self.urls.raw, self.width, self.height, 1920),
                Some(WallpaperVariant {
                    url: self.urls.regular,
                    mime_type: Some("image/jpeg".into()),
                    width: (self.width > 0).then(|| self.width.min(1080)),
                    height: regular_height(self.width, self.height),
                    file_size: None,
                    checksum: None,
                }),
            ]
            .into_iter()
            .flatten()
            .collect(),
            metadata,
        }
    }
}

fn sanitize_human_text(raw: Option<&str>) -> Option<String> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() || is_technical_metadata_dump(trimmed) {
        return None;
    }
    Some(trimmed.to_owned())
}

fn is_technical_metadata_dump(text: &str) -> bool {
    let upper = text.to_ascii_uppercase();
    let fits_markers = [
        "SIMPLE =",
        "SIMPLE=",
        "BITPIX =",
        "BITPIX=",
        "NAXIS =",
        "NAXIS1 =",
        "XTENSION=",
        "CRVAL1",
        "TELESCOP=",
        "TELESCOP =",
        "INSTRUME=",
        "INSTRUME =",
        "BSCALE =",
        "BZERO =",
        "FITS STANDARD",
    ];
    let marker_hits = fits_markers
        .iter()
        .filter(|marker| upper.contains(**marker))
        .count();
    if marker_hits >= 2 || (upper.contains("SIMPLE") && upper.contains("BITPIX")) {
        return true;
    }

    let kv_tokens = text.split_whitespace().filter(|tok| *tok == "=").count();
    let uppercase_keys = text
        .split(|c: char| c.is_whitespace() || c == '=')
        .filter(|tok| {
            tok.len() >= 3
                && tok.len() <= 16
                && tok
                    .bytes()
                    .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'-' || b == b'_')
                && tok.bytes().any(|b| b.is_ascii_uppercase())
        })
        .count();
    kv_tokens >= 4 && uppercase_keys >= 5
}

fn first_title_clause(text: &str) -> String {
    let first_line = text
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .unwrap_or(text);
    let compact: String = first_line.split_whitespace().collect::<Vec<_>>().join(" ");
    if compact.chars().count() <= 96 {
        return compact;
    }
    let truncated: String = compact.chars().take(93).collect();
    format!("{}...", truncated.trim_end())
}

fn resolve_title_and_description(
    raw_description: Option<&str>,
    raw_alt_description: Option<&str>,
) -> (Option<String>, Option<String>) {
    let clean_desc = sanitize_human_text(raw_description);
    let clean_alt = sanitize_human_text(raw_alt_description);

    match (clean_desc, clean_alt) {
        (None, None) => (None, None),
        (None, Some(alt)) => (Some(first_title_clause(&alt)), None),
        (Some(desc), None) => {
            if !desc.contains('\n') && desc.chars().count() <= 96 {
                (Some(desc), None)
            } else {
                (Some(first_title_clause(&desc)), Some(desc))
            }
        }
        (Some(desc), Some(alt)) => {
            if desc.eq_ignore_ascii_case(&alt) {
                if !desc.contains('\n') && desc.chars().count() <= 96 {
                    (Some(desc), None)
                } else {
                    (Some(first_title_clause(&desc)), Some(desc))
                }
            } else if !desc.contains('\n') && desc.chars().count() <= 96 {
                (Some(desc), Some(alt))
            } else {
                (Some(first_title_clause(&alt)), Some(desc))
            }
        }
    }
}

fn regular_height(width: u32, height: u32) -> Option<u32> {
    if width == 0 || height == 0 {
        return None;
    }
    let scaled_w = u64::from(width.min(1080));
    let scaled_h =
        ((scaled_w * u64::from(height) + u64::from(width) / 2) / u64::from(width)).max(1);
    u32::try_from(scaled_h).ok()
}

fn scaled_unsplash_variant(
    raw: &Url,
    orig_w: u32,
    orig_h: u32,
    max_w: u32,
) -> Option<WallpaperVariant> {
    if orig_w <= max_w || orig_h == 0 {
        return None;
    }
    let mut url = raw.clone();
    {
        let mut pairs = url.query_pairs_mut();
        pairs.append_pair("w", &max_w.to_string());
        pairs.append_pair("q", "85");
        pairs.append_pair("fm", "jpg");
        pairs.append_pair("fit", "max");
    }
    let scaled_h =
        ((u64::from(max_w) * u64::from(orig_h) + u64::from(orig_w) / 2) / u64::from(orig_w)).max(1);
    Some(WallpaperVariant {
        url,
        mime_type: Some("image/jpeg".into()),
        width: Some(max_w),
        height: u32::try_from(scaled_h).ok(),
        file_size: None,
        checksum: None,
    })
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn regular_variant_computes_proportional_height_below_original() {
        assert_eq!(regular_height(4000, 3000), Some(810));
        assert_eq!(regular_height(6000, 4000), Some(720));
        assert_eq!(regular_height(800, 600), Some(600));
        assert_eq!(regular_height(0, 600), None);
    }
}
