use std::net::IpAddr;
use std::path::PathBuf;

use thiserror::Error;
use wallpaper_plugin_sdk::PluginError;

#[derive(Debug, Error)]
pub enum HostError {
    #[error("source_deferred:{retry_after_ms}")]
    RequestDeferred { retry_after_ms: u64 },
    #[error(transparent)]
    Plugin(#[from] PluginError),
    #[error("request blocked by plugin network policy: {0}")]
    NetworkPolicy(String),
    #[error("invalid secret reference: {0}")]
    InvalidSecretReference(String),
    #[error("secret is not available: {0}")]
    MissingSecret(String),
    #[error("network request failed: {0}")]
    Transport(String),
    #[error("proxy configuration is invalid: {0}")]
    InvalidProxy(String),
    #[error("source returned HTTP status {0}")]
    HttpStatus(u16),
    #[error("image download returned HTTP status {status} for {url}")]
    DownloadHttpStatus { status: u16, url: String },
    #[error("response exceeded {0} bytes")]
    ResponseTooLarge(u64),
    #[error("no usable image variant was returned")]
    NoUsableVariant,
    #[error("download URL is not allowed: {0}")]
    InvalidDownloadUrl(String),
    #[error("download resolved to a non-public address: {0}")]
    NonPublicAddress(IpAddr),
    #[error("downloaded data is not a supported image: {0}")]
    InvalidImage(String),
    #[error("download checksum did not match the source metadata")]
    ChecksumMismatch,
    #[error("I/O error for {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
}
