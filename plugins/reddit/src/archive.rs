//! Third-party archive transport. Its chronological windows are not Reddit hot/top feeds.
use crate::parser::Post;
use serde::Deserialize;
use std::collections::BTreeMap;
use url::Url;
use wallpaper_plugin_sdk::{
    HostHttpRequest, HttpMethod, NetworkScope, PluginError, SourceRequest, WallpaperPage,
};

const WINDOW_SIZE: usize = 100;

struct Cursor {
    before: u64,
    offset: usize,
}
impl Cursor {
    fn read(request: &SourceRequest) -> Result<Self, PluginError> {
        let invalid = || {
            PluginError::InvalidConfig("Invalid Arctic Shift cursor; refresh this content".into())
        };
        let Some(raw) = request.cursor.as_deref() else {
            return Ok(Self {
                before: request.context.requested_at.timestamp().max(0) as u64,
                offset: 0,
            });
        };
        if let Some(raw) = raw.strip_prefix("archive:") {
            let (before, offset) = raw.split_once(':').ok_or_else(invalid)?;
            let before = before.parse().map_err(|_| invalid())?;
            let offset = offset.parse::<usize>().map_err(|_| invalid())?;
            if offset >= WINDOW_SIZE {
                return Err(invalid());
            }
            return Ok(Self { before, offset });
        }
        let before = raw
            .strip_prefix("before:")
            .unwrap_or(raw)
            .parse()
            .map_err(|_| invalid())?;
        Ok(Self { before, offset: 0 })
    }
    fn encode(&self) -> String {
        format!("archive:{}:{}", self.before, self.offset)
    }
}

pub(crate) fn build(
    request: &SourceRequest,
    source_type: &str,
    name: &str,
) -> Result<HostHttpRequest, PluginError> {
    let cursor = Cursor::read(request)?;
    let mut url = Url::parse("https://arctic-shift.photon-reddit.com/api/posts/search").unwrap();
    {
        let mut pairs = url.query_pairs_mut();
        pairs
            .append_pair(
                if source_type == "user" {
                    "author"
                } else {
                    "subreddit"
                },
                name,
            )
            .append_pair("limit", &WINDOW_SIZE.to_string())
            .append_pair("sort", "desc");
        if cursor.before != 0 {
            pairs.append_pair("before", &cursor.before.to_string());
        }
    }
    Ok(HostHttpRequest {
        method: HttpMethod::Get,
        url,
        headers: BTreeMap::from([
            ("Accept".into(), "application/json".into()),
            ("User-Agent".into(), crate::user_agent()),
        ]),
        form_fields: BTreeMap::new(),
        max_response_bytes: 4 * 1024 * 1024,
        network_scope: NetworkScope::DeclaredHost,
        credential_injections: Vec::new(),
    })
}

#[derive(Deserialize)]
struct Response {
    data: Vec<Post>,
}

pub(crate) fn parse(
    request: &SourceRequest,
    raw: serde_json::Value,
    allow_nsfw: bool,
) -> Result<WallpaperPage, PluginError> {
    let payload: Response =
        serde_json::from_value(raw).map_err(|e| PluginError::InvalidResponse(e.to_string()))?;
    if payload.data.len() > WINDOW_SIZE {
        return Err(PluginError::InvalidResponse(
            "Arctic Shift window exceeds requested limit".into(),
        ));
    }
    let cursor = Cursor::read(request)?;
    let count = payload.data.len();
    let oldest = payload
        .data
        .iter()
        .filter_map(|p| p.created_utc)
        .filter(|v| v.is_finite() && *v > 0.0)
        .map(|v| v as u64)
        .min();
    let mut consumed = cursor.offset;
    let mut items = Vec::new();
    for post in payload.data.into_iter().skip(cursor.offset) {
        consumed += 1;
        if let Some(mut item) = post.into_item(allow_nsfw) {
            item.metadata
                .insert("reddit.provider".into(), serde_json::json!("arctic_shift"));
            items.push(item);
            if items.len() >= usize::from(request.limit.clamp(1, 100)) {
                break;
            }
        }
    }
    let next_cursor = if consumed < count {
        Some(
            Cursor {
                before: cursor.before,
                offset: consumed,
            }
            .encode(),
        )
    } else if count == WINDOW_SIZE {
        oldest
            .filter(|oldest| cursor.before == 0 || *oldest < cursor.before)
            .map(|before| Cursor { before, offset: 0 }.encode())
    } else {
        None
    };
    Ok(WallpaperPage { items, next_cursor })
}
