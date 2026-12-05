//! Bounded, network-free decoders for host-supplied quotation documents.
//! The host owns fetching, file selection, permissions, storage and refresh.
use std::collections::BTreeSet;

use quick_xml::{Reader, events::Event};
use serde_json::Value;
use url::Url;
use wallpaper_plugin_sdk::WidgetTextEntry;

pub const MAX_BYTES: usize = 256 * 1024;
pub const MAX_ENTRIES: usize = 256;
const MAX_TEXT: usize = 8 * 1024;
const MAX_METADATA: usize = 1024;
const MAX_URL: usize = 4096;

fn empty_entry() -> WidgetTextEntry {
    WidgetTextEntry {
        text: String::new(),
        author: None,
        source: None,
        source_url: None,
    }
}

/// `format` is auto, rss, atom, json or text; input is UTF-8, optionally BOM.
/// Invalid documents fail as a whole instead of silently switching collections.
pub fn decode(
    bytes: &[u8],
    format: &str,
    document_url: Option<&str>,
    max_entries: usize,
) -> Result<Vec<WidgetTextEntry>, String> {
    if max_entries == 0 || max_entries > MAX_ENTRIES {
        return Err("Entry limit must be between 1 and 256".into());
    }
    if bytes.len() > MAX_BYTES {
        return Err("Content document exceeds 256 KiB".into());
    }
    let raw = std::str::from_utf8(bytes)
        .map_err(|_| "Content document must be UTF-8")?
        .trim_start_matches('\u{feff}')
        .trim();
    if raw.is_empty() {
        return Err("Content document is empty".into());
    }
    let base = document_url.map(valid_url).transpose()?;
    let format = match format {
        "auto" if raw.starts_with('<') => "xml",
        "auto" if raw.starts_with('[') || raw.starts_with('{') => "json",
        "auto" => "text",
        "rss" | "atom" => "xml",
        other => other,
    };
    let entries = match format {
        "xml" => parse_feed(raw, base.as_ref())?,
        "json" => parse_json(raw, base.as_ref())?,
        "text" => parse_text(raw)?,
        _ => return Err("Unsupported content format; use auto, rss, atom, json or text".into()),
    };
    let entries = normalize(entries, base.as_ref())?;
    if entries.len() > max_entries {
        return Err(format!("Content document exceeds {max_entries} entries"));
    }
    Ok(entries)
}

fn valid_url(value: &str) -> Result<Url, String> {
    if value.len() > MAX_URL {
        return Err("Original page URL is too long".into());
    }
    let url = Url::parse(value).map_err(|_| "Original page URL must be an absolute HTTP(S) URL")?;
    if !matches!(url.scheme(), "https" | "http")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err("Original page URL must be HTTP(S), without embedded credentials".into());
    }
    Ok(url)
}

fn page_url(value: &str, base: Option<&Url>) -> Result<String, String> {
    let value = value.trim();
    let resolved = match Url::parse(value) {
        Ok(url) => url,
        Err(_) => base
            .ok_or("Relative original page URL has no document URL")?
            .join(value)
            .map_err(|_| "Invalid original page URL")?,
    };
    valid_url(resolved.as_str()).map(|url| url.to_string())
}

fn normalize(
    entries: Vec<WidgetTextEntry>,
    base: Option<&Url>,
) -> Result<Vec<WidgetTextEntry>, String> {
    if entries.len() > MAX_ENTRIES {
        return Err("Content document exceeds 256 entries".into());
    }
    let mut seen = BTreeSet::new();
    let mut output = Vec::new();
    for mut entry in entries {
        // JSON and line files are text, not HTML. Literal mathematical/code
        // brackets remain visible in the host's inert text renderer.
        entry.text = entry.text.split_whitespace().collect::<Vec<_>>().join(" ");
        if entry.text.is_empty() {
            return Err("A content entry has no text".into());
        }
        if entry.text.len() > MAX_TEXT {
            return Err("Content entry text exceeds 8 KiB".into());
        }
        entry.author = clean_metadata(entry.author)?;
        entry.source = clean_metadata(entry.source)?;
        entry.source_url = entry
            .source_url
            .as_deref()
            .map(|url| page_url(url, base))
            .transpose()?;
        let key = (
            entry.text.clone(),
            entry.author.clone(),
            entry.source.clone(),
            entry.source_url.clone(),
        );
        if seen.insert(key) {
            output.push(entry);
        }
    }
    if output.is_empty() {
        return Err("Content document contains no entries".into());
    }
    Ok(output)
}

fn clean_metadata(value: Option<String>) -> Result<Option<String>, String> {
    let text = value.map(|v| v.split_whitespace().collect::<Vec<_>>().join(" "));
    if text.as_ref().is_some_and(|v| v.len() > MAX_METADATA) {
        return Err("Content author/source exceeds 1024 bytes".into());
    }
    Ok(text.filter(|v| !v.is_empty()))
}

fn optional_string(value: &Value, keys: &[&str]) -> Result<Option<String>, String> {
    for key in keys {
        if let Some(value) = value.get(*key).filter(|v| !v.is_null()) {
            return value
                .as_str()
                .map(|v| Some(v.to_owned()))
                .ok_or_else(|| format!("Content field {key} must be a string"));
        }
    }
    Ok(None)
}

fn parse_json(raw: &str, _base: Option<&Url>) -> Result<Vec<WidgetTextEntry>, String> {
    let value: Value =
        serde_json::from_str(raw).map_err(|e| format!("Invalid content JSON: {e}"))?;
    let array = if let Some(array) = value.as_array() {
        array.clone()
    } else if let Some(array) = ["entries", "quotes", "data"]
        .iter()
        .find_map(|key| value.get(key).and_then(Value::as_array))
    {
        array.clone()
    } else if value.is_object() {
        vec![value]
    } else {
        return Err("Content JSON must contain an entry or an array of entries".into());
    };
    if array.len() > MAX_ENTRIES {
        return Err("Content document exceeds 256 entries".into());
    }
    array
        .into_iter()
        .map(|value| {
            if let Some(text) = value.as_str() {
                return Ok(WidgetTextEntry {
                    text: text.into(),
                    ..empty_entry()
                });
            }
            if !value.is_object() {
                return Err("Each content JSON entry must be a string or object".into());
            }
            Ok(WidgetTextEntry {
                text: optional_string(&value, &["text", "quote", "content", "hitokoto", "q"])?
                    .ok_or("Content JSON entry has no text field")?,
                author: optional_string(&value, &["author", "from_who", "a"])?,
                source: optional_string(&value, &["source", "from"])?,
                source_url: optional_string(&value, &["source_url", "url"])?,
            })
        })
        .collect()
}

fn parse_text(raw: &str) -> Result<Vec<WidgetTextEntry>, String> {
    let mut entries = Vec::new();
    for line in raw.lines().map(str::trim).filter(|v| !v.is_empty()) {
        let mut entry = empty_entry();
        if let Some((text, attribution)) = line
            .split_once('—')
            .or_else(|| line.split_once('–'))
            .or_else(|| line.split_once(" -- "))
        {
            entry.text = text.trim().into();
            let mut parts = attribution.splitn(3, '|').map(str::trim);
            entry.author = parts.next().filter(|v| !v.is_empty()).map(str::to_owned);
            entry.source = parts.next().filter(|v| !v.is_empty()).map(str::to_owned);
            entry.source_url = parts.next().filter(|v| !v.is_empty()).map(str::to_owned);
        } else {
            entry.text = line.into();
        }
        entries.push(entry);
        if entries.len() > MAX_ENTRIES {
            return Err("Content document exceeds 256 entries".into());
        }
    }
    Ok(entries)
}

#[derive(Default)]
struct FeedItem {
    body: String,
    body_html: bool,
    summary: String,
    summary_html: bool,
    title: String,
    author: String,
    url: Option<String>,
    url_from_attr: bool,
}

fn local_name(name: &[u8]) -> String {
    String::from_utf8_lossy(name)
        .rsplit(':')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn parse_feed(raw: &str, base: Option<&Url>) -> Result<Vec<WidgetTextEntry>, String> {
    let mut reader = Reader::from_str(raw);
    reader.config_mut().trim_text(false);
    let mut path: Vec<String> = Vec::new();
    let mut current: Option<FeedItem> = None;
    let mut title = String::new();
    let mut entries = Vec::new();
    let mut root = String::new();
    loop {
        match reader
            .read_event()
            .map_err(|e| format!("Invalid RSS/Atom document: {e}"))?
        {
            Event::Start(event) => {
                let name = local_name(event.name().as_ref());
                if root.is_empty() {
                    root = name.clone();
                }
                if path.len() >= 32 {
                    return Err("Content XML nesting exceeds 32 levels".into());
                }
                if matches!(name.as_str(), "item" | "entry") {
                    if current.is_some() {
                        return Err("Nested feed entries are not supported".into());
                    }
                    current = Some(FeedItem::default());
                }
                if name == "link"
                    && let Some(item) = current.as_mut()
                {
                    atom_link(&event, item)?;
                }
                if let Some(item) = current.as_mut() {
                    if matches!(name.as_str(), "content" | "encoded") {
                        item.body_html = name == "encoded" || html_type(&event)?;
                    } else if matches!(name.as_str(), "summary" | "description") {
                        item.summary_html = name == "description" || html_type(&event)?;
                    }
                }
                if matches!(name.as_str(), "p" | "div" | "br" | "li") {
                    feed_text(&path, " ", &mut current, &mut title);
                }
                path.push(name);
            }
            Event::Empty(event) => {
                let name = local_name(event.name().as_ref());
                if name == "link"
                    && let Some(item) = current.as_mut()
                {
                    atom_link(&event, item)?;
                }
                if matches!(name.as_str(), "p" | "div" | "br" | "li") {
                    feed_text(&path, " ", &mut current, &mut title);
                }
            }
            Event::Text(text) => {
                let text = text.decode().map_err(|_| "Feed text is not valid UTF-8")?;
                let text =
                    quick_xml::escape::unescape(&text).map_err(|_| "Invalid feed text entity")?;
                feed_text(&path, &text, &mut current, &mut title);
            }
            Event::CData(text) => {
                let text = text.decode().map_err(|_| "Feed text is not valid UTF-8")?;
                feed_text(&path, &text, &mut current, &mut title);
            }
            Event::GeneralRef(reference) => {
                let name = reference.decode().map_err(|_| "Invalid XML entity")?;
                let entity = resolve_entity(&name)
                    .ok_or_else(|| format!("Unsupported XML entity: &{name};"))?;
                feed_text(&path, &entity, &mut current, &mut title);
            }
            Event::End(event) => {
                let name = local_name(event.name().as_ref());
                if matches!(name.as_str(), "item" | "entry")
                    && let Some(item) = current.take()
                {
                    entries.push(WidgetTextEntry {
                        text: if !item.body.trim().is_empty() {
                            if item.body_html {
                                plain_text(&item.body)?
                            } else {
                                item.body
                            }
                        } else if !item.summary.trim().is_empty() {
                            if item.summary_html {
                                plain_text(&item.summary)?
                            } else {
                                item.summary
                            }
                        } else {
                            item.title
                        },
                        author: Some(item.author),
                        source: Some(title.clone()),
                        source_url: item.url,
                    });
                    if entries.len() > MAX_ENTRIES {
                        return Err("Content document exceeds 256 entries".into());
                    }
                }
                if matches!(name.as_str(), "p" | "div" | "br" | "li") {
                    feed_text(&path, " ", &mut current, &mut title);
                }
                path.pop();
            }
            Event::DocType(_) => {
                return Err("DTD/entity declarations are not accepted in content documents".into());
            }
            Event::Eof => break,
            _ => {}
        }
    }
    if !matches!(root.as_str(), "rss" | "feed" | "rdf") {
        return Err("Document is not an RSS or Atom feed".into());
    }
    if !path.is_empty() || current.is_some() {
        return Err("Incomplete RSS/Atom document".into());
    }
    // Canonicalize relative entry links against the feed, never against local files.
    for entry in &mut entries {
        entry.source_url = entry
            .source_url
            .as_deref()
            .map(|v| page_url(v, base))
            .transpose()?;
    }
    Ok(entries)
}

fn html_type(event: &quick_xml::events::BytesStart<'_>) -> Result<bool, String> {
    for attribute in event.attributes() {
        let attribute = attribute.map_err(|_| "Invalid feed content attribute")?;
        if attribute.key.as_ref() == b"type" {
            return Ok(matches!(
                attribute
                    .unescape_value()
                    .map_err(|_| "Invalid feed content type")?
                    .as_ref(),
                "html" | "xhtml" | "text/html"
            ));
        }
    }
    Ok(false)
}

fn atom_link(event: &quick_xml::events::BytesStart<'_>, item: &mut FeedItem) -> Result<(), String> {
    let mut href = None;
    let mut rel = None;
    for attr in event.attributes() {
        let attr = attr.map_err(|_| "Invalid Atom link attribute")?;
        let value = attr
            .unescape_value()
            .map_err(|_| "Invalid Atom link value")?
            .into_owned();
        match attr.key.as_ref() {
            b"href" => href = Some(value),
            b"rel" => rel = Some(value),
            _ => {}
        }
    }
    if rel.as_deref().is_none_or(|v| v == "alternate") && href.is_some() {
        item.url = href;
        item.url_from_attr = true;
    }
    Ok(())
}

fn feed_text(path: &[String], text: &str, item: &mut Option<FeedItem>, title: &mut String) {
    if path
        .iter()
        .any(|name| matches!(name.as_str(), "script" | "style"))
    {
        return;
    }
    let Some(name) = path.last() else {
        return;
    };
    if let Some(item) = item.as_mut() {
        match name.as_str() {
            "encoded" | "content" => item.body.push_str(text),
            "description" | "summary" => item.summary.push_str(text),
            "title" => item.title.push_str(text),
            "creator" | "author" => item.author.push_str(text),
            "name" if path.iter().any(|v| v == "author") => item.author.push_str(text),
            "link" => {
                // Append multi-chunk XML text/entity fragments for RSS <link>,
                // but never concatenate onto an Atom href attribute.
                if !item.url_from_attr {
                    item.url.get_or_insert_with(String::new).push_str(text);
                }
            }
            _ if path.iter().any(|v| v == "content" || v == "encoded") => item.body.push_str(text),
            _ if path.iter().any(|v| v == "description" || v == "summary") => {
                item.summary.push_str(text)
            }
            _ => {}
        }
    } else if name == "title" && path.len() <= 3 {
        title.push_str(text);
    }
}

fn resolve_entity(name: &str) -> Option<String> {
    if let Ok(decoded) = quick_xml::escape::unescape(&format!("&{name};")) {
        return Some(decoded.into_owned());
    }
    let mapped = match name {
        "nbsp" => " ",
        "mdash" => "—",
        "ndash" => "–",
        "rsquo" => "’",
        "lsquo" => "‘",
        "ldquo" => "“",
        "rdquo" => "”",
        "hellip" => "…",
        "copy" => "©",
        "reg" => "®",
        "trade" => "™",
        "middot" => "·",
        "bull" => "•",
        "laquo" => "«",
        "raquo" => "»",
        _ => return None,
    };
    Some(mapped.to_owned())
}

fn unescape_html_entities(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut rest = input;
    while let Some(amp) = rest.find('&') {
        out.push_str(&rest[..amp]);
        let after = &rest[amp + 1..];
        if let Some(semi) = after.find(';').filter(|&idx| idx > 0 && idx <= 16) {
            let name = &after[..semi];
            if let Some(decoded) = resolve_entity(name) {
                out.push_str(&decoded);
                rest = &after[semi + 1..];
                continue;
            }
        }
        out.push('&');
        rest = after;
    }
    out.push_str(rest);
    out
}

fn strip_html_fallback(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut in_tag = false;
    let mut skip_block: Option<&'static str> = None;
    let bytes = raw.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if let Some(end_tag) = skip_block {
            if raw[i..].to_ascii_lowercase().starts_with(end_tag) {
                i += end_tag.len();
                skip_block = None;
                continue;
            }
            let ch = raw[i..].chars().next().unwrap();
            i += ch.len_utf8();
            continue;
        }
        if bytes[i] == b'<' {
            let lower = raw[i..].to_ascii_lowercase();
            if lower.starts_with("<script") {
                skip_block = Some("</script>");
                i += 7;
                continue;
            }
            if lower.starts_with("<style") {
                skip_block = Some("</style>");
                i += 6;
                continue;
            }
            in_tag = true;
            out.push(' ');
            i += 1;
            continue;
        }
        if in_tag {
            if bytes[i] == b'>' {
                in_tag = false;
            }
            i += 1;
            continue;
        }
        let ch = raw[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    unescape_html_entities(&out)
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Extract inert text only. No markup is ever forwarded to the renderer.
fn plain_text(raw: &str) -> Result<String, String> {
    if !raw.contains('<') || !raw.contains('>') {
        return Ok(unescape_html_entities(raw)
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" "));
    }
    let mut reader = Reader::from_str(raw);
    reader.config_mut().check_end_names = false;
    let mut output = String::new();
    let mut skipped: Option<String> = None;
    loop {
        match reader.read_event() {
            Ok(Event::Start(event)) => {
                let name = local_name(event.name().as_ref());
                if matches!(name.as_str(), "script" | "style") {
                    skipped = Some(name);
                } else if skipped.is_none() && matches!(name.as_str(), "br" | "p" | "div" | "li") {
                    output.push(' ');
                }
            }
            Ok(Event::Empty(_)) if skipped.is_none() => output.push(' '),
            Ok(Event::End(event)) => {
                let name = local_name(event.name().as_ref());
                if skipped.as_deref() == Some(&name) {
                    skipped = None;
                }
                if skipped.is_none() && matches!(name.as_str(), "p" | "div" | "li") {
                    output.push(' ');
                }
            }
            Ok(Event::Text(text)) if skipped.is_none() => {
                output.push_str(&text.decode().map_err(|_| "Invalid text encoding")?)
            }
            Ok(Event::CData(text)) if skipped.is_none() => {
                output.push_str(&text.decode().map_err(|_| "Invalid text encoding")?)
            }
            Ok(Event::GeneralRef(reference)) if skipped.is_none() => {
                let name = reference.decode().map_err(|_| "Invalid text entity")?;
                output.push_str(&format!("&{name};"));
            }
            Ok(Event::DocType(_)) => {
                return Err("DTD declarations are not accepted in content".into());
            }
            Ok(Event::Eof) => break,
            Ok(_) => {}
            // Real-world RSS HTML frequently contains unescaped `&` or void tags.
            Err(_) => return Ok(strip_html_fallback(raw)),
        }
    }
    Ok(unescape_html_entities(&output)
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" "))
}

#[cfg(test)]
#[path = "decode_tests.rs"]
mod tests;
