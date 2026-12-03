use std::collections::BTreeMap;

use chrono::{DateTime, NaiveDateTime, Utc};
use quick_xml::Reader;
use quick_xml::events::{BytesStart, Event};
use url::Url;
use wallpaper_plugin_sdk::{
    Author, ContentRating, PluginError, WallpaperItem, WallpaperPage, WallpaperVariant,
};

#[derive(Debug, Default)]
struct PendingItem {
    id: Option<String>,
    title: Option<String>,
    description: Option<String>,
    link: Option<String>,
    author: Option<String>,
    published_at: Option<DateTime<Utc>>,
    tags: Vec<String>,
    content_urls: Vec<PendingVariant>,
}

#[derive(Debug)]
struct PendingVariant {
    url: String,
    mime_type: Option<String>,
    width: Option<u32>,
    height: Option<u32>,
    priority: u8,
}

pub fn parse_feed(body: &[u8], feed_url: &Url, limit: usize) -> Result<WallpaperPage, PluginError> {
    if body.len() > 4 * 1024 * 1024 {
        return Err(PluginError::InvalidResponse("feed exceeds 4 MiB".into()));
    }
    let mut reader = Reader::from_reader(body);
    let mut items = Vec::new();
    let mut next_cursor: Option<String> = None;
    let mut current: Option<PendingItem> = None;
    let mut text_target: Option<Vec<u8>> = None;
    let mut text_buffer = String::new();
    let mut in_author = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(event)) => {
                let name = event.name().as_ref().to_vec();
                if name.as_slice() == b"item" || name.as_slice() == b"entry" {
                    current = Some(PendingItem::default());
                    in_author = false;
                } else if let Some(pending) = current.as_mut() {
                    if name.as_slice() == b"author" {
                        in_author = true;
                    }
                    if name.as_slice() == b"link" {
                        capture_atom_link(&event, pending);
                    }
                    if name.as_slice() == b"category" {
                        capture_category_attr(&event, pending);
                    }
                    text_target = Some(name.clone());
                    text_buffer.clear();
                    if is_media_element(&name) {
                        capture_media_element(
                            &event,
                            pending,
                            name.as_slice() == b"media:thumbnail",
                        );
                    }
                } else if name.as_slice() == b"link" || name.as_slice() == b"atom:link" {
                    capture_feed_next_link(&event, feed_url, &mut next_cursor);
                }
            }
            Ok(Event::Empty(event)) => {
                let name = event.name().as_ref().to_vec();
                if let Some(pending) = current.as_mut() {
                    if name.as_slice() == b"link" {
                        capture_atom_link(&event, pending);
                    } else if name.as_slice() == b"category" {
                        capture_category_attr(&event, pending);
                    } else if is_media_element(&name) {
                        capture_media_element(
                            &event,
                            pending,
                            name.as_slice() == b"media:thumbnail",
                        );
                    }
                } else if name.as_slice() == b"link" || name.as_slice() == b"atom:link" {
                    capture_feed_next_link(&event, feed_url, &mut next_cursor);
                }
            }
            Ok(Event::Text(text)) if current.is_some() => {
                text_buffer.push_str(&String::from_utf8_lossy(text.as_ref()));
            }
            Ok(Event::CData(text)) if current.is_some() => {
                text_buffer.push_str(&String::from_utf8_lossy(text.as_ref()));
            }
            Ok(Event::GeneralRef(reference)) if current.is_some() => {
                text_buffer.push('&');
                text_buffer.push_str(&String::from_utf8_lossy(reference.as_ref()));
                text_buffer.push(';');
            }
            Ok(Event::End(event)) => {
                let name = event.name().as_ref().to_vec();
                if name.as_slice() == b"author" {
                    in_author = false;
                }
                if text_target.as_deref() == Some(name.as_slice()) {
                    let value = quick_xml::escape::unescape(&text_buffer)
                        .map(|value| value.into_owned())
                        .unwrap_or_else(|_| text_buffer.clone());
                    let value = value.trim().to_owned();
                    if !value.is_empty() {
                        apply_text(
                            current.as_mut().unwrap(),
                            text_target.as_deref(),
                            value,
                            in_author,
                        );
                    }
                    text_buffer.clear();
                    text_target = None;
                }
                if (name.as_slice() == b"item" || name.as_slice() == b"entry")
                    && let Some(pending) = current.take()
                    && let Some(item) = finish_item(pending, feed_url)
                {
                    items.push(item);
                    if items.len() >= limit.max(1) {
                        break;
                    }
                }
            }
            Ok(Event::Eof) => break,
            Err(error) => return Err(PluginError::InvalidResponse(error.to_string())),
            _ => {}
        }
    }

    Ok(WallpaperPage { items, next_cursor })
}

fn capture_feed_next_link(
    event: &BytesStart<'_>,
    feed_url: &Url,
    next_cursor: &mut Option<String>,
) {
    if next_cursor.is_some() {
        return;
    }
    let mut href = None;
    let mut rel = None;
    for attribute in event.attributes().flatten() {
        let value = String::from_utf8_lossy(attribute.value.as_ref()).into_owned();
        match attribute.key.as_ref() {
            b"href" => href = Some(value),
            b"rel" => rel = Some(value),
            _ => {}
        }
    }
    if rel.as_deref() == Some("next")
        && let Some(href) = href
        && let Ok(resolved) = feed_url.join(href.trim())
        && resolved.scheme() == "https"
        && resolved.host_str() == feed_url.host_str()
        && resolved.port_or_known_default() == feed_url.port_or_known_default()
    {
        *next_cursor = Some(resolved.to_string());
    }
}

fn capture_category_attr(event: &BytesStart<'_>, item: &mut PendingItem) {
    for attribute in event.attributes().flatten() {
        if matches!(attribute.key.as_ref(), b"term" | b"label") {
            let value = String::from_utf8_lossy(attribute.value.as_ref())
                .trim()
                .to_owned();
            if !value.is_empty() && item.tags.len() < 32 && !item.tags.contains(&value) {
                item.tags.push(value);
            }
        }
    }
}

fn capture_atom_link(event: &BytesStart<'_>, item: &mut PendingItem) {
    let mut href = None;
    let mut rel = None;
    for attribute in event.attributes().flatten() {
        let value = String::from_utf8_lossy(attribute.value.as_ref()).into_owned();
        match attribute.key.as_ref() {
            b"href" => href = Some(value),
            b"rel" => rel = Some(value),
            _ => {}
        }
    }
    if let Some(href) = href
        && matches!(rel.as_deref(), None | Some("alternate"))
        && item.link.is_none()
    {
        item.link = Some(href);
    }
}

fn capture_media_element(event: &BytesStart<'_>, item: &mut PendingItem, is_thumbnail: bool) {
    let mut url = None;
    let mut mime = None;
    let mut width = None;
    let mut height = None;
    for attribute in event.attributes().flatten() {
        let value = String::from_utf8_lossy(attribute.value.as_ref()).into_owned();
        match attribute.key.as_ref() {
            b"url" | b"href" => url = Some(value),
            b"type" => mime = Some(value),
            b"width" => width = value.parse().ok(),
            b"height" => height = value.parse().ok(),
            _ => {}
        }
    }
    if let Some(url) = url {
        item.content_urls.push(PendingVariant {
            url,
            mime_type: mime,
            width,
            height,
            priority: if is_thumbnail { 0 } else { 1 },
        });
    }
}

fn apply_text(item: &mut PendingItem, target: Option<&[u8]>, value: String, in_author: bool) {
    match target {
        Some(b"guid" | b"id") => item.id = Some(value),
        Some(b"title") => item.title = Some(value),
        Some(b"description" | b"summary" | b"content" | b"content:encoded") => {
            for candidate in image_urls_from_markup(&value) {
                if let Some(full_res) = upgrade_wikimedia_thumb_url(&candidate)
                    && !item.content_urls.iter().any(|v| v.url == full_res)
                {
                    item.content_urls.push(PendingVariant {
                        url: full_res,
                        mime_type: None,
                        width: None,
                        height: None,
                        priority: 2,
                    });
                }
                if !item.content_urls.iter().any(|v| v.url == candidate) {
                    item.content_urls.push(PendingVariant {
                        url: candidate,
                        mime_type: None,
                        width: None,
                        height: None,
                        priority: 1,
                    });
                }
            }
            let plain = strip_html_tags(&value);
            if !plain.is_empty() {
                item.description = Some(plain);
            }
        }
        Some(b"link") => item.link = Some(value),
        Some(b"author" | b"dc:creator") => item.author = Some(value),
        Some(b"category") => {
            let clean = value.trim().to_owned();
            if !clean.is_empty() && item.tags.len() < 32 && !item.tags.contains(&clean) {
                item.tags.push(clean);
            }
        }
        Some(b"name") if in_author => item.author = Some(value),
        Some(b"pubDate" | b"published" | b"updated") => {
            item.published_at = parse_feed_date(&value);
        }
        _ => {}
    }
}

fn strip_html_tags(input: &str) -> String {
    let mut output = String::with_capacity(input.len());
    let mut in_tag = false;
    let mut last_was_space = true;
    for ch in input.chars() {
        match ch {
            '<' => {
                in_tag = true;
                if !last_was_space {
                    output.push(' ');
                    last_was_space = true;
                }
            }
            '>' => {
                in_tag = false;
            }
            _ if in_tag => {}
            c if c.is_whitespace() => {
                if !last_was_space {
                    output.push(' ');
                    last_was_space = true;
                }
            }
            c => {
                output.push(c);
                last_was_space = false;
            }
        }
    }
    let decoded = quick_xml::escape::unescape(&output)
        .map(|value| value.into_owned())
        .unwrap_or(output)
        .replace("&nbsp;", " ");
    decoded.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn parse_feed_date(value: &str) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc2822(value)
        .or_else(|_| DateTime::parse_from_rfc3339(value))
        .map(|date| date.with_timezone(&Utc))
        .ok()
        .or_else(|| {
            NaiveDateTime::parse_from_str(value, "%a, %d %b %Y %H:%M GMT")
                .or_else(|_| NaiveDateTime::parse_from_str(value, "%a, %d %b %Y %H:%M UTC"))
                .ok()
                .map(|date| DateTime::<Utc>::from_naive_utc_and_offset(date, Utc))
        })
}

fn image_urls_from_markup(markup: &str) -> Vec<String> {
    let decoded = quick_xml::escape::unescape(markup)
        .map(|value| value.into_owned())
        .unwrap_or_else(|_| markup.to_owned());
    let mut urls = Vec::new();
    for attribute in ["src", "srcset", "href"] {
        for quote in ['"', '\''] {
            let mut remainder = decoded.as_str();
            let needle = format!("{attribute}={quote}");
            while let Some(start) = remainder.find(&needle) {
                remainder = &remainder[start + needle.len()..];
                let Some(end) = remainder.find(quote) else {
                    break;
                };
                let value = &remainder[..end];
                let candidates: Vec<&str> = if attribute == "srcset" {
                    value
                        .split(',')
                        .filter_map(|candidate| candidate.split_whitespace().next())
                        .collect()
                } else {
                    vec![value]
                };
                for candidate in candidates {
                    let clean = candidate.replace("&amp;", "&");
                    if is_probable_image_url(&clean)
                        && !urls.iter().any(|existing| existing == &clean)
                    {
                        urls.push(clean);
                    }
                }
                remainder = &remainder[end + 1..];
            }
        }
    }
    let mut remainder = decoded.as_str();
    while let Some(start) = remainder.find("https://") {
        remainder = &remainder[start..];
        let end = remainder
            .find(|character: char| {
                character.is_whitespace() || matches!(character, '"' | '\'' | '<' | '>')
            })
            .unwrap_or(remainder.len());
        let candidate = remainder[..end].replace("&amp;", "&");
        if is_probable_image_url(&candidate) && !urls.iter().any(|existing| existing == &candidate)
        {
            urls.push(candidate);
        }
        remainder = &remainder[end.min(remainder.len())..];
        if remainder.starts_with("https://") {
            remainder = &remainder[8..];
        }
    }
    urls
}

/// Upgrades Wikimedia Commons thumbnail URLs such as
/// `https://thumb.wikimedia.org/wikipedia/commons/thumb/a/af/Foo.jpg/960px-Foo.jpg?...`
/// to their original full-resolution URL on `upload.wikimedia.org` when the
/// underlying file is itself a standard raster image (`.jpg`/`.jpeg`/`.png`/`.webp`).
pub(crate) fn upgrade_wikimedia_thumb_url(raw: &str) -> Option<String> {
    let url = Url::parse(raw).ok()?;
    if url.scheme() != "https"
        || !matches!(
            url.host_str(),
            Some("thumb.wikimedia.org" | "upload.wikimedia.org")
        )
    {
        return None;
    }
    let rest = url.path().strip_prefix("/wikipedia/commons/thumb/")?;
    let (original_rel, _thumb_filename) = rest.rsplit_once('/')?;
    let ext = original_rel.rsplit('.').next().map(str::to_ascii_lowercase);
    if !matches!(ext.as_deref(), Some("jpg" | "jpeg" | "png" | "webp")) {
        return None;
    }
    Some(format!(
        "https://upload.wikimedia.org/wikipedia/commons/{original_rel}"
    ))
}

fn is_probable_image_url(value: &str) -> bool {
    Url::parse(value).is_ok_and(|url| {
        url.scheme() == "https"
            && !url.path().contains("/wiki/File:")
            && matches!(
                url.path()
                    .rsplit('.')
                    .next()
                    .map(str::to_ascii_lowercase)
                    .as_deref(),
                Some("jpg" | "jpeg" | "png" | "webp")
            )
    })
}

fn finish_item(item: PendingItem, feed_url: &Url) -> Option<WallpaperItem> {
    let source_page_url = item
        .link
        .as_deref()
        .and_then(|value| feed_url.join(value).ok())
        .unwrap_or_else(|| feed_url.clone());
    let mut ranked: Vec<(u8, WallpaperVariant)> = item
        .content_urls
        .into_iter()
        .filter_map(|variant| {
            feed_url.join(&variant.url).ok().map(|url| {
                (
                    variant.priority,
                    WallpaperVariant {
                        url,
                        mime_type: variant.mime_type,
                        width: variant.width,
                        height: variant.height,
                        file_size: None,
                        checksum: None,
                    },
                )
            })
        })
        .collect();
    ranked.sort_by_key(|(priority, variant)| {
        std::cmp::Reverse((
            *priority,
            variant
                .width
                .or_else(|| inferred_pixel_width(&variant.url))
                .unwrap_or(0),
        ))
    });
    let variants: Vec<WallpaperVariant> = ranked.into_iter().map(|(_, variant)| variant).collect();
    if variants.is_empty() {
        return None;
    }
    let id = item
        .id
        .unwrap_or_else(|| variants[0].url.as_str().to_owned());
    Some(WallpaperItem {
        id,
        title: item.title,
        description: item.description,
        author: item.author.map(|name| Author { name, url: None }),
        source_page_url,
        license: None,
        attribution: None,
        published_at: item.published_at,
        tags: item.tags,
        content_rating: ContentRating::Unknown,
        location: None,
        variants,
        metadata: BTreeMap::new(),
    })
}

fn inferred_pixel_width(url: &Url) -> Option<u32> {
    url.path_segments()?.find_map(|segment| {
        let (width, _) = segment.split_once("px-")?;
        width.parse().ok()
    })
}

fn is_media_element(name: &[u8]) -> bool {
    matches!(name, b"media:content" | b"media:thumbnail" | b"enclosure")
}
