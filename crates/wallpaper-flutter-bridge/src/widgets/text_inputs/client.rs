use std::{
    fs,
    io::{Read, Write},
    net::IpAddr,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use reqwest::{Client, redirect::Policy};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;
use wallpaper_core::{
    PortablePaths,
    private_storage::{ensure_private_directory, protect_private_file},
};
use wallpaper_plugin_sdk::{WidgetTextEntry, WidgetTextInputDefinition};

use super::{
    decode::decode,
    model::{validate_entries, validate_url},
};

const CACHE_SCHEMA: u8 = 2;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cached {
    schema: u8,
    fingerprint: String,
    fetched_at: u64,
    entries: Vec<WidgetTextEntry>,
}

#[derive(Debug)]
pub(super) struct LoadedText {
    pub entries: Vec<WidgetTextEntry>,
    pub stale: bool,
    pub cache_hit: bool,
    pub error: Option<String>,
}

fn cache_identity(url: &str, format: &str, definition: &WidgetTextInputDefinition) -> String {
    let input = format!(
        "{CACHE_SCHEMA}\n{url}\n{format}\n{}\n{}",
        definition.max_bytes, definition.max_entries
    );
    format!("{:x}", Sha256::digest(input.as_bytes()))
}

fn read_cache(
    path: &Path,
    fingerprint: &str,
    definition: &WidgetTextInputDefinition,
    now: u64,
) -> Option<Cached> {
    let max_bytes = u64::from(definition.max_bytes) + 1024;
    let metadata = fs::symlink_metadata(path).ok()?;
    if !metadata.is_file() || metadata.file_type().is_symlink() || metadata.len() > max_bytes {
        return None;
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .ok()?
        .take(max_bytes + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > max_bytes {
        return None;
    }
    let cached: Cached = serde_json::from_slice(&bytes).ok()?;
    if cached.schema != CACHE_SCHEMA
        || cached.fingerprint != fingerprint
        || cached.fetched_at == 0
        || cached.fetched_at > now.saturating_add(300)
    {
        return None;
    }
    validate_entries(
        &cached.entries,
        usize::from(definition.max_entries),
        definition.max_bytes as usize,
    )
    .ok()?;
    Some(cached)
}

fn write_cache(
    directory: &Path,
    path: &Path,
    fingerprint: String,
    entries: &[WidgetTextEntry],
    now: u64,
) -> Result<(), String> {
    let mut file = tempfile::NamedTempFile::new_in(directory).map_err(|e| e.to_string())?;
    let payload = serde_json::to_vec(&Cached {
        schema: CACHE_SCHEMA,
        fingerprint,
        fetched_at: now,
        entries: entries.to_vec(),
    })
    .map_err(|e| e.to_string())?;
    file.write_all(&payload).map_err(|e| e.to_string())?;
    file.as_file().sync_all().map_err(|e| e.to_string())?;
    protect_private_file(file.path(), false).map_err(|e| e.to_string())?;
    file.persist(path).map_err(|e| e.to_string())?;
    prune_cache(directory, path);
    Ok(())
}

fn prune_cache(directory: &Path, current: &Path) {
    let Ok(files) = fs::read_dir(directory) else {
        return;
    };
    let mut old: Vec<(SystemTime, PathBuf)> = files
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            let stem = path.file_stem()?.to_str()?;
            if path == current
                || path.extension()? != "json"
                || stem.len() != 64
                || !stem.bytes().all(|b| b.is_ascii_hexdigit())
                || !entry.file_type().ok()?.is_file()
            {
                return None;
            }
            Some((
                entry.metadata().ok()?.modified().unwrap_or(UNIX_EPOCH),
                path,
            ))
        })
        .collect();
    old.sort_by_key(|(time, _)| *time);
    let excess = old.len().saturating_sub(63);
    for (_, path) in old.into_iter().take(excess) {
        let _ = fs::remove_file(path);
    }
}

pub fn load(
    paths: &PortablePaths,
    url: &str,
    format: &str,
    interval: u32,
    definition: &WidgetTextInputDefinition,
    force: bool,
) -> Result<LoadedText, String> {
    definition.validate().map_err(|e| e.to_string())?;
    validate_url(url)?;
    if !definition.allow_remote
        || !definition.formats.iter().any(|f| f == format)
        || !(60..=86_400).contains(&interval)
    {
        return Err("Text feed format or update interval is not supported".into());
    }
    let directory = paths.layout.cache.join("widget-text");
    ensure_private_directory(&directory, true).map_err(|e| e.to_string())?;
    let fingerprint = cache_identity(url, format, definition);
    let path = directory.join(format!("{fingerprint}.json"));
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let cached = read_cache(&path, &fingerprint, definition, now);
    if !force
        && let Some(cached) = &cached
        && now.saturating_sub(cached.fetched_at) < u64::from(interval)
    {
        return Ok(LoadedText {
            entries: cached.entries.clone(),
            stale: false,
            cache_hit: true,
            error: None,
        });
    }
    let downloaded = shared_runtime()?.block_on(download(url, format, definition));
    match downloaded {
        Ok(entries) => {
            let error = write_cache(&directory, &path, fingerprint, &entries, now)
                .err()
                .map(|e| format!("Content loaded but could not be cached: {e}"));
            Ok(LoadedText {
                entries,
                stale: false,
                cache_hit: false,
                error,
            })
        }
        Err(error) => cached
            .map(|c| LoadedText {
                entries: c.entries,
                stale: true,
                cache_hit: true,
                error: Some(error.clone()),
            })
            .ok_or(error),
    }
}

fn shared_runtime() -> Result<&'static tokio::runtime::Runtime, String> {
    static RUNTIME: OnceLock<Result<tokio::runtime::Runtime, String>> = OnceLock::new();
    RUNTIME
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn shared_client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            Client::builder()
                .redirect(Policy::none())
                .connect_timeout(Duration::from_secs(4))
                .timeout(Duration::from_secs(8))
                .user_agent("Still/0.1 widget-text")
                .build()
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

fn is_non_public_host(url: &Url) -> bool {
    let Some(host) = url.host_str() else {
        return true;
    };
    let lower = host.trim().to_ascii_lowercase();
    if lower == "localhost"
        || lower.ends_with(".localhost")
        || lower.ends_with(".local")
        || lower.ends_with(".internal")
    {
        return true;
    }
    let bare = lower.trim_start_matches('[').trim_end_matches(']');
    if let Ok(ip) = bare.parse::<IpAddr>() {
        return match ip {
            IpAddr::V4(v4) => {
                v4.is_loopback()
                    || v4.is_private()
                    || v4.is_link_local()
                    || v4.is_unspecified()
                    || v4.is_multicast()
                    || (v4.octets()[0] == 100 && (64..=127).contains(&v4.octets()[1]))
            }
            IpAddr::V6(v6) => {
                v6.is_loopback()
                    || v6.is_unspecified()
                    || v6.is_multicast()
                    || (v6.segments()[0] & 0xfe00) == 0xfc00
                    || (v6.segments()[0] & 0xffc0) == 0xfe80
            }
        };
    }
    false
}

async fn download(
    url: &str,
    format: &str,
    definition: &WidgetTextInputDefinition,
) -> Result<Vec<WidgetTextEntry>, String> {
    let client = shared_client()?;
    let mut target = validate_url(url)?;
    let initial_was_public = !is_non_public_host(&target);
    for _ in 0..4 {
        let mut response = client
            .get(target.clone())
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if response.status().is_redirection() {
            let location = response
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok())
                .ok_or("Text source redirect has no location")?;
            let next = target.join(location).map_err(|e| e.to_string())?;
            if target.scheme() == "https" && next.scheme() != "https" {
                return Err("Text source redirect downgraded TLS".into());
            }
            if initial_was_public && is_non_public_host(&next) {
                return Err("Text source redirect to private or local address was blocked".into());
            }
            target = validate_url(next.as_str())?;
            continue;
        }
        response.error_for_status_ref().map_err(|e| e.to_string())?;
        if response
            .content_length()
            .is_some_and(|n| n > u64::from(definition.max_bytes))
        {
            return Err("Text source exceeds its size limit".into());
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|e| e.to_string())? {
            if bytes.len().saturating_add(chunk.len()) > definition.max_bytes as usize {
                return Err("Text source exceeds its size limit".into());
            }
            bytes.extend_from_slice(&chunk);
        }
        let entries = decode(
            &bytes,
            format,
            Some(target.as_str()),
            usize::from(definition.max_entries),
        )?;
        validate_entries(
            &entries,
            usize::from(definition.max_entries),
            definition.max_bytes as usize,
        )?;
        return Ok(entries);
    }
    Err("Too many text source redirects".into())
}

#[cfg(test)]
#[path = "client_tests.rs"]
mod tests;
