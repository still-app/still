use serde::{Deserialize, Serialize};
use wallpaper_plugin_sdk::{WidgetTextEntry, WidgetTextInputDefinition};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum WidgetTextSource {
    Remote {
        id: String,
        label: String,
        url: String,
        format: String,
        refresh_seconds: u32,
    },
    Imported {
        id: String,
        label: String,
        entries: Vec<WidgetTextEntry>,
    },
}

pub fn validate_url(value: &str) -> Result<url::Url, String> {
    let url = url::Url::parse(value).map_err(|_| "Enter a complete HTTP(S) source URL")?;
    if value.len() > 4096
        || !matches!(url.scheme(), "http" | "https")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
    {
        return Err("Text sources require credential-free HTTP(S) URLs".into());
    }
    if url.query_pairs().any(|(key, _)| {
        matches!(
            key.to_lowercase().as_str(),
            "token"
                | "access_token"
                | "api_key"
                | "apikey"
                | "key"
                | "secret"
                | "password"
                | "authorization"
        )
    }) {
        return Err("Text sources cannot store authentication in a synchronised URL".into());
    }
    Ok(url)
}

pub(super) fn validate_entries(
    entries: &[WidgetTextEntry],
    max_entries: usize,
    max_bytes: usize,
) -> Result<(), String> {
    if entries.is_empty() || entries.len() > max_entries {
        return Err("Text collection is empty or exceeds its declared entry limit".into());
    }
    for entry in entries {
        if entry.text.trim().is_empty()
            || entry.text.len() > 8192
            || entry.author.as_ref().is_some_and(|v| v.len() > 1024)
            || entry.source.as_ref().is_some_and(|v| v.len() > 1024)
        {
            return Err("A text entry is empty or too large".into());
        }
        if let Some(value) = &entry.source_url {
            // An original article may have an anchor. It is inert attribution,
            // not a request to a synchronised authenticated API endpoint.
            let url = url::Url::parse(value).map_err(|_| "Invalid original text URL")?;
            if value.len() > 4096
                || !matches!(url.scheme(), "http" | "https")
                || url.host_str().is_none()
                || !url.username().is_empty()
                || url.password().is_some()
            {
                return Err("Original text URLs must be credential-free HTTP(S)".into());
            }
        }
    }
    if serde_json::to_vec(entries)
        .map_err(|e| e.to_string())?
        .len()
        > max_bytes
    {
        return Err("Normalised text collection exceeds its declared size limit".into());
    }
    Ok(())
}

impl WidgetTextSource {
    pub fn id(&self) -> &str {
        match self {
            Self::Remote { id, .. } | Self::Imported { id, .. } => id,
        }
    }
    pub fn label(&self) -> &str {
        match self {
            Self::Remote { label, .. } | Self::Imported { label, .. } => label,
        }
    }
    pub fn validate(&self, definition: Option<&WidgetTextInputDefinition>) -> Result<(), String> {
        if self.id().is_empty()
            || self.id().len() > 80
            || !self
                .id()
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
            || self.label().trim().is_empty()
            || self.label().len() > 200
        {
            return Err("Text source requires a valid identity and name".into());
        }
        match self {
            Self::Remote {
                url,
                format,
                refresh_seconds,
                ..
            } => {
                validate_url(url)?;
                if !(60..=86_400).contains(refresh_seconds)
                    || !matches!(format.as_str(), "rss" | "atom" | "json" | "text")
                    || definition.is_some_and(|d| !d.allow_remote || !d.formats.contains(format))
                {
                    return Err("Text feed format or update interval is not supported".into());
                }
            }
            Self::Imported { entries, .. } => {
                if entries.is_empty()
                    || entries.len() > definition.map_or(256, |d| usize::from(d.max_entries))
                    || definition.is_some_and(|d| !d.allow_import)
                {
                    return Err(
                        "Imported text collection is empty or exceeds its declared limit".into(),
                    );
                }
                validate_entries(
                    entries,
                    definition.map_or(256, |d| usize::from(d.max_entries)),
                    definition.map_or(262_144, |d| d.max_bytes as usize),
                )?;
            }
        }
        Ok(())
    }
}
