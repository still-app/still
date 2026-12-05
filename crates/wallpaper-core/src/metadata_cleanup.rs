use crate::Asset;

/// Detects raw technical header dumps (such as FITS astronomical headers or dense
/// `KEY = VALUE` blocks) that occasionally leak from upstream APIs into title or
/// description fields.
pub fn is_dirty_technical_metadata(text: &str) -> bool {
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

fn collapse_whitespace(raw: &str) -> String {
    raw.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn looks_like_opaque_id_suffix(segment: &str) -> bool {
    if !(6..=16).contains(&segment.len()) {
        return false;
    }
    if !segment
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_')
    {
        return false;
    }
    let has_digit = segment.bytes().any(|b| b.is_ascii_digit());
    let has_upper = segment.bytes().any(|b| b.is_ascii_uppercase());
    let has_lower = segment.bytes().any(|b| b.is_ascii_lowercase());
    (has_digit && (has_upper || has_lower)) || (has_upper && has_lower && segment.len() >= 8)
}

fn title_case_word(word: &str) -> String {
    let mut chars = word.chars();
    let Some(first) = chars.next() else {
        return String::new();
    };
    let mut out = String::new();
    for ch in first.to_uppercase() {
        out.push(ch);
    }
    for ch in chars {
        for lower in ch.to_lowercase() {
            out.push(lower);
        }
    }
    out
}

/// Extracts a human-readable Title Case title from a source page URL slug when
/// the upstream title is missing or polluted with technical header data.
///
/// For example, `https://unsplash.com/photos/north-america-nebula-with-gas-clouds-3lSdgBnv9ag`
/// yields `Some("North America Nebula With Gas Clouds")`.
pub fn title_from_source_page_url(url: Option<&str>) -> Option<String> {
    let raw = url?.trim();
    if raw.is_empty() {
        return None;
    }
    let without_fragment = raw.split('#').next().unwrap_or(raw);
    let without_query = without_fragment
        .split('?')
        .next()
        .unwrap_or(without_fragment);
    let path_part = match without_query.find("://") {
        Some(idx) => {
            let after_scheme = &without_query[idx + 3..];
            let slash = after_scheme.find('/')?;
            &after_scheme[slash..]
        }
        None => without_query,
    };
    let last_segment = path_part
        .split('/')
        .rev()
        .map(str::trim)
        .find(|seg| !seg.is_empty())?;
    let mut parts: Vec<&str> = last_segment
        .split(['-', '_'])
        .filter(|part| !part.is_empty())
        .collect();
    if parts.len() > 1
        && parts
            .last()
            .is_some_and(|tail| looks_like_opaque_id_suffix(tail))
    {
        parts.pop();
    }
    if parts.is_empty() {
        return None;
    }
    // Reject pure opaque/numeric tokens with only 1 part that look like IDs.
    if parts.len() == 1
        && (looks_like_opaque_id_suffix(parts[0]) || parts[0].bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }
    let title = parts
        .into_iter()
        .map(title_case_word)
        .collect::<Vec<_>>()
        .join(" ");
    (!title.is_empty()).then_some(title)
}

/// Sanitizes an asset's stored `title` and `description` in place, returning
/// `true` if either field changed.
///
/// - Normalizes repeated whitespace / newlines and turns empty values into `None`.
/// - Replaces dirty technical `title` dumps with a readable slug from
///   `source_page_url` when available, otherwise `None`.
/// - Clears dirty technical `description` values and removes redundant
///   `description` values that duplicate `title` (case-insensitively).
pub fn sanitize_asset_metadata(asset: &mut Asset) -> bool {
    let original_title = asset.title.clone();
    let original_description = asset.description.clone();

    let cleaned_title = asset
        .title
        .as_deref()
        .map(collapse_whitespace)
        .filter(|value| !value.is_empty())
        .and_then(|value| {
            if is_dirty_technical_metadata(&value) {
                title_from_source_page_url(asset.source_page_url.as_deref())
            } else {
                Some(value)
            }
        });
    asset.title = cleaned_title;

    let cleaned_description = asset
        .description
        .as_deref()
        .map(collapse_whitespace)
        .filter(|value| !value.is_empty() && !is_dirty_technical_metadata(value))
        .filter(|value| {
            asset
                .title
                .as_deref()
                .is_none_or(|title| !title.eq_ignore_ascii_case(value))
        });
    asset.description = cleaned_description;

    asset.title != original_title || asset.description != original_description
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use chrono::Utc;
    use uuid::Uuid;

    use super::*;
    use crate::{AssetKind, ContentRating};

    fn sample_asset() -> Asset {
        let now = Utc::now();
        Asset {
            id: Uuid::new_v4(),
            kind: AssetKind::Remote,
            content_hash: Some("hash".into()),
            local_path: None,
            source_plugin_id: Some("org.wallpaper.source.unsplash".into()),
            source_item_id: Some("3lSdgBnv9ag".into()),
            source_page_url: Some(
                "https://unsplash.com/photos/north-america-nebula-with-gas-clouds-3lSdgBnv9ag?utm_source=Still&utm_medium=referral"
                    .into(),
            ),
            title: None,
            description: None,
            width: 3840,
            height: 2160,
            mime_type: Some("image/jpeg".into()),
            tags: vec![],
            content_rating: ContentRating::Safe,
            attribution: None,
            metadata: BTreeMap::new(),
            created_at: now,
            updated_at: now,
            deleted_at: None,
            hidden_at: None,
        }
    }

    #[test]
    fn repairs_fits_header_title_and_description_using_source_page_slug() {
        let mut asset = sample_asset();
        let fits = "SIMPLE = T / file does conform to FITS standard BITPIX = -32 / number of bits per data pixel NAXIS = 2";
        asset.title = Some(fits.into());
        asset.description = Some(fits.into());

        assert!(sanitize_asset_metadata(&mut asset));
        assert_eq!(
            asset.title.as_deref(),
            Some("North America Nebula With Gas Clouds")
        );
        assert_eq!(asset.description, None);
    }

    #[test]
    fn clears_duplicate_description_matching_title_case_insensitively() {
        let mut asset = sample_asset();
        asset.title = Some("A dark ocean wave".into());
        asset.description = Some("  a   dark ocean\nwave  ".into());

        assert!(sanitize_asset_metadata(&mut asset));
        assert_eq!(asset.title.as_deref(), Some("A dark ocean wave"));
        assert_eq!(asset.description, None);
    }

    #[test]
    fn preserves_distinct_clean_title_and_description() {
        let mut asset = sample_asset();
        asset.title = Some("Misty Pine Ridge".into());
        asset.description = Some("Morning fog drifting through an alpine valley.".into());

        assert!(!sanitize_asset_metadata(&mut asset));
        assert_eq!(asset.title.as_deref(), Some("Misty Pine Ridge"));
        assert_eq!(
            asset.description.as_deref(),
            Some("Morning fog drifting through an alpine valley.")
        );
    }
}
