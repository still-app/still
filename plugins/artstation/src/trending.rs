use std::collections::BTreeMap;

use serde::Deserialize;
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, PluginError, SourceRequest, WallpaperItem, WallpaperPage,
    WallpaperVariant, page_number,
};

#[derive(Debug, Deserialize)]
struct TrendingPayload {
    #[serde(default)]
    data: Vec<TrendingProject>,
    #[serde(default)]
    total_count: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct TrendingProject {
    id: u64,
    hash_id: String,
    title: String,
    #[serde(default)]
    url: Option<Url>,
    #[serde(default)]
    smaller_square_cover_url: Option<String>,
    #[serde(default)]
    hide_as_adult: bool,
    #[serde(default)]
    is_sponsored: bool,
    #[serde(default)]
    sponsored: bool,
    #[serde(default)]
    user: Option<TrendingUser>,
}

#[derive(Debug, Deserialize)]
struct TrendingUser {
    username: String,
    full_name: String,
}

pub(crate) fn parse_trending_json(
    request: &SourceRequest,
    body: &[u8],
) -> Result<WallpaperPage, PluginError> {
    let payload: TrendingPayload = serde_json::from_slice(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let allow_nsfw = request
        .config
        .get("allow_nsfw")
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false);
    let page = page_number(request.cursor.as_deref())?;
    let raw_count = payload.data.len();
    let limit = usize::from(request.limit.max(1));
    let mut items = Vec::new();
    for project in payload.data {
        if (project.hide_as_adult && !allow_nsfw) || project.is_sponsored || project.sponsored {
            continue;
        }
        let Some(cover_raw) = project.smaller_square_cover_url.as_deref() else {
            continue;
        };
        if is_square_cover_or_promo(cover_raw, &project.title) {
            continue;
        }
        let mut variants = Vec::new();
        if let Some(large) = upgrade_artstation_cover_to_large(cover_raw) {
            variants.push(WallpaperVariant {
                url: large,
                mime_type: None,
                width: None,
                height: None,
                file_size: None,
                checksum: None,
            });
        }
        if let Ok(fallback) = Url::parse(cover_raw)
            && is_https(&fallback)
            && !variants.iter().any(|variant| variant.url == fallback)
        {
            variants.push(WallpaperVariant {
                url: fallback,
                mime_type: None,
                width: None,
                height: None,
                file_size: None,
                checksum: None,
            });
        }
        if variants.is_empty() {
            continue;
        }
        let source_page_url = project
            .url
            .filter(is_https)
            .or_else(|| {
                Url::parse(&format!(
                    "https://www.artstation.com/artwork/{}",
                    project.hash_id
                ))
                .ok()
            })
            .unwrap_or_else(|| Url::parse("https://www.artstation.com/").unwrap());
        let author = project.user.map(|user| Author {
            url: Url::parse(&format!("https://www.artstation.com/{}", user.username)).ok(),
            name: user.full_name,
        });
        let attribution = author
            .as_ref()
            .map(|value| format!("Artwork by {} on ArtStation", value.name))
            .or_else(|| Some("Artwork on ArtStation".into()));
        let mut metadata = BTreeMap::new();
        metadata.insert(
            "artstation.project_id".into(),
            serde_json::json!(project.id),
        );
        metadata.insert("artstation.feed".into(), serde_json::json!("trending"));
        items.push(WallpaperItem {
            id: project.hash_id,
            title: Some(project.title),
            description: None,
            author,
            source_page_url,
            license: None,
            attribution,
            published_at: None,
            tags: Vec::new(),
            content_rating: if project.hide_as_adult {
                ContentRating::Adult
            } else {
                ContentRating::Safe
            },
            location: None,
            variants,
            metadata,
        });
        if items.len() >= limit {
            break;
        }
    }
    let per_page = u64::from(request.limit.saturating_mul(2).clamp(20, 50));
    let has_more = raw_count > 0
        && payload
            .total_count
            .is_none_or(|total| u64::from(page).saturating_mul(per_page) < total);
    Ok(WallpaperPage {
        items,
        next_cursor: has_more.then(|| (page + 1).to_string()),
    })
}

/// Upgrades ArtStation's thumbnail cover URL to the full-resolution
/// `/large/` asset URL, stripping the optional 14-digit timestamp segment that
/// only exists on thumbnail paths (`/20261124220406/smaller_square/` -> `/large/`).
pub(crate) fn upgrade_artstation_cover_to_large(raw: &str) -> Option<Url> {
    let mut url = Url::parse(raw).ok()?;
    if !is_https(&url) {
        return None;
    }
    let path = url.path();
    let (idx, segment_len) = [
        "/smaller_square/",
        "/small_square/",
        "/micro_square/",
        "/medium/",
    ]
    .iter()
    .find_map(|segment| path.find(segment).map(|pos| (pos, segment.len())))?;
    let prefix = &path[..idx];
    let suffix = &path[idx + segment_len..];
    let clean_prefix = match prefix.rsplit_once('/') {
        Some((head, ts)) if ts.len() == 14 && ts.bytes().all(|b| b.is_ascii_digit()) => head,
        _ => prefix,
    };
    url.set_path(&format!("{clean_prefix}/large/{suffix}"));
    Some(url)
}

/// ArtStation hosts artist-cropped 1:1 square thumbnail cards (often carrying
/// game titles, watermarks, or character-bust crops) under `/assets/covers/`,
/// whereas full widescreen artwork lives under `/assets/images/`.
fn is_square_cover_or_promo(raw_url: &str, title: &str) -> bool {
    let lower_url = raw_url.to_ascii_lowercase();
    if lower_url.contains("/assets/covers/") {
        return true;
    }
    let filename = lower_url
        .split('?')
        .next()
        .unwrap_or(&lower_url)
        .rsplit('/')
        .next()
        .unwrap_or("");
    if filename.contains("logo")
        || filename.contains("thumb")
        || filename.contains("cover-square")
        || filename.contains("-ico.")
        || filename.contains("_ico.")
    {
        return true;
    }
    let lower_title = title.to_ascii_lowercase();
    lower_title.contains("course")
        || lower_title.contains("mentorship")
        || lower_title.contains("tutorial")
        || lower_title.contains("open to work")
}

fn is_https(url: &Url) -> bool {
    url.scheme() == "https" && url.host_str().is_some()
}
