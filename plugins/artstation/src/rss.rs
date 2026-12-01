use std::collections::BTreeMap;

use chrono::{DateTime, Utc};
use url::Url;
use wallpaper_plugin_sdk::{Author, ContentRating, PluginError, WallpaperItem, WallpaperVariant};

pub(crate) fn parse_artwork_rss(body: &[u8]) -> Result<Vec<WallpaperItem>, PluginError> {
    if body.len() > 8 * 1024 * 1024 {
        return Err(PluginError::InvalidResponse(
            "ArtStation RSS feed exceeds 8 MiB".into(),
        ));
    }
    let xml = std::str::from_utf8(body)
        .map_err(|error| PluginError::InvalidResponse(error.to_string()))?;
    let mut items = Vec::new();
    let mut remainder = xml;
    while let Some(start) = remainder.find("<item>") {
        remainder = &remainder[start + "<item>".len()..];
        let Some(end) = remainder.find("</item>") else {
            break;
        };
        let block = &remainder[..end];
        if let Some(item) = parse_rss_item(block) {
            items.push(item);
        }
        remainder = &remainder[end + "</item>".len()..];
    }
    Ok(items)
}

fn parse_rss_item(block: &str) -> Option<WallpaperItem> {
    let raw_title = extract_tag(block, "title");
    let link_str = extract_tag(block, "link").or_else(|| extract_tag(block, "guid"))?;
    let source_page_url = Url::parse(link_str.trim()).ok()?;
    if source_page_url.scheme() != "https" {
        return None;
    }

    let content_html = extract_tag(block, "content:encoded").unwrap_or_default();
    let desc_raw = extract_tag(block, "description").unwrap_or_default();

    let mut image_urls = extract_img_srcs(&content_html);
    for url in extract_img_srcs(&desc_raw) {
        if !image_urls.contains(&url) {
            image_urls.push(url);
        }
    }
    let variants: Vec<WallpaperVariant> = image_urls
        .into_iter()
        .filter_map(|raw| Url::parse(&raw).ok())
        .filter(|url| url.scheme() == "https" && url.host_str().is_some())
        .map(|url| WallpaperVariant {
            url,
            mime_type: None,
            width: None,
            height: None,
            file_size: None,
            checksum: None,
        })
        .collect();
    if variants.is_empty() {
        return None;
    }

    let (title, title_author) = split_title_and_author(raw_title.as_deref());
    let author_name = extract_tag(block, "dc:creator")
        .or_else(|| extract_tag(block, "author"))
        .or(title_author);
    let author_url = extract_artstation_profile_url(&content_html);
    let author = author_name.as_ref().map(|name| Author {
        name: name.clone(),
        url: author_url,
    });
    let attribution = author_name
        .as_ref()
        .map(|name| format!("Artwork by {name} on ArtStation"))
        .or_else(|| Some("Artwork on ArtStation".into()));
    let published_at = extract_tag(block, "pubDate").and_then(|value| {
        DateTime::parse_from_rfc2822(value.trim())
            .or_else(|_| DateTime::parse_from_rfc3339(value.trim()))
            .map(|date| date.with_timezone(&Utc))
            .ok()
    });
    let description = clean_plain_text(&desc_raw);
    let id = source_page_url
        .path_segments()
        .and_then(|mut segments| segments.next_back())
        .filter(|segment| !segment.is_empty())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| source_page_url.as_str().to_owned());

    Some(WallpaperItem {
        id,
        title,
        description,
        author,
        source_page_url,
        license: None,
        attribution,
        published_at,
        tags: Vec::new(),
        content_rating: ContentRating::Safe,
        location: None,
        variants,
        metadata: BTreeMap::from([("artstation.feed".into(), serde_json::json!("artwork_rss"))]),
    })
}

fn split_title_and_author(raw_title: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(title) = raw_title.map(str::trim).filter(|value| !value.is_empty()) else {
        return (None, None);
    };
    if let Some((work, author)) = title.rsplit_once(" by ") {
        let work = work.trim();
        let author = author.trim();
        if !work.is_empty() && !author.is_empty() {
            return (Some(work.to_owned()), Some(author.to_owned()));
        }
    }
    (Some(title.to_owned()), None)
}

fn extract_tag(block: &str, tag: &str) -> Option<String> {
    let open_prefix = format!("<{tag}");
    let close = format!("</{tag}>");
    let start_idx = block.find(&open_prefix)?;
    let after_name = &block[start_idx + open_prefix.len()..];
    let first_byte = after_name.as_bytes().first().copied()?;
    if first_byte != b'>' && !first_byte.is_ascii_whitespace() {
        return None;
    }
    let gt_offset = after_name.find('>')?;
    let content_start = start_idx + open_prefix.len() + gt_offset + 1;
    let rest = &block[content_start..];
    let end_offset = rest.find(&close)?;
    let raw = rest[..end_offset].trim();
    let value = unwrap_cdata_or_unescape(raw);
    let trimmed = value.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_owned())
}

fn unwrap_cdata_or_unescape(raw: &str) -> String {
    if let Some(inner) = raw
        .strip_prefix("<![CDATA[")
        .and_then(|value| value.strip_suffix("]]>"))
    {
        return inner.to_owned();
    }
    unescape_xml(raw)
}

fn extract_img_srcs(html: &str) -> Vec<String> {
    let mut urls = Vec::new();
    let lower = html.to_ascii_lowercase();
    let mut cursor = 0;
    while let Some(rel) = lower[cursor..].find("<img") {
        let tag_start = cursor + rel;
        let Some(tag_end_rel) = lower[tag_start..].find('>') else {
            break;
        };
        let tag_end = tag_start + tag_end_rel + 1;
        let tag = &html[tag_start..tag_end];
        if let Some(src) = extract_html_attr(tag, "src") {
            let unescaped = unescape_xml(&src);
            if is_https_image_url(&unescaped) && !urls.contains(&unescaped) {
                urls.push(unescaped);
            }
        }
        cursor = tag_end;
    }
    urls
}

fn extract_artstation_profile_url(html: &str) -> Option<Url> {
    let mut cursor = 0;
    while let Some(rel) = html[cursor..].find("href=") {
        let attr_start = cursor + rel;
        if let Some(href) = extract_html_attr(&html[attr_start..], "href") {
            let normalized =
                href.replace("http://www.artstation.com/", "https://www.artstation.com/");
            if let Ok(url) = Url::parse(&normalized)
                && url.scheme() == "https"
                && url.host_str() == Some("www.artstation.com")
            {
                let segments: Vec<_> = url
                    .path_segments()
                    .map(|parts| parts.filter(|part| !part.is_empty()).collect())
                    .unwrap_or_default();
                if let [user] = segments.as_slice()
                    && !matches!(*user, "artwork" | "search" | "marketplace" | "prints")
                {
                    return Some(url);
                }
            }
        }
        cursor = attr_start + "href=".len();
    }
    None
}

fn extract_html_attr(snippet: &str, attr: &str) -> Option<String> {
    let lower = snippet.to_ascii_lowercase();
    for quote in ['"', '\''] {
        let needle = format!("{attr}={quote}");
        if let Some(start) = lower.find(&needle) {
            let value_start = start + needle.len();
            let rest = &snippet[value_start..];
            if let Some(end) = rest.find(quote) {
                return Some(rest[..end].to_owned());
            }
        }
    }
    None
}

fn is_https_image_url(raw: &str) -> bool {
    Url::parse(raw).ok().is_some_and(|url| {
        url.scheme() == "https"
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

fn clean_plain_text(html: &str) -> Option<String> {
    if html.trim().is_empty() {
        return None;
    }
    let mut out = String::with_capacity(html.len());
    let mut in_tag = false;
    for ch in html.chars() {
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
    let text = unescape_xml(&out);
    let collapsed = text
        .lines()
        .map(|line| line.split_whitespace().collect::<Vec<_>>().join(" "))
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    (!collapsed.is_empty()).then_some(collapsed)
}

fn unescape_xml(input: &str) -> String {
    let mut result = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        result.push_str(&rest[..amp]);
        rest = &rest[amp..];
        if let Some(semi) = rest.find(';')
            && semi <= 12
        {
            let entity = &rest[1..semi];
            let replacement = match entity {
                "amp" => Some("&".to_owned()),
                "lt" => Some("<".to_owned()),
                "gt" => Some(">".to_owned()),
                "quot" => Some("\"".to_owned()),
                "apos" => Some("'".to_owned()),
                "nbsp" => Some(" ".to_owned()),
                _ if entity.starts_with("#x") || entity.starts_with("#X") => {
                    u32::from_str_radix(&entity[2..], 16)
                        .ok()
                        .and_then(char::from_u32)
                        .map(|ch| ch.to_string())
                }
                _ if entity.starts_with('#') => entity[1..]
                    .parse::<u32>()
                    .ok()
                    .and_then(char::from_u32)
                    .map(|ch| ch.to_string()),
                _ => None,
            };
            if let Some(decoded) = replacement {
                result.push_str(&decoded);
                rest = &rest[semi + 1..];
                continue;
            }
        }
        result.push('&');
        rest = &rest[1..];
    }
    result.push_str(rest);
    result
}
