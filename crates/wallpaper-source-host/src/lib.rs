mod authorization;
mod download;
mod error;
mod host;
mod request_limits;
mod transport;

#[cfg(test)]
mod redirect_tests;
#[cfg(test)]
mod tests;

pub use authorization::{AuthorizedCredential, NoSecrets, SecretProvider};
pub use download::{
    DEFAULT_MAX_DOWNLOAD_BYTES, DownloadQuality, ImportOptions, choose_variant,
    sanitized_direct_url,
};
pub use error::HostError;
pub use host::{SourceHost, SourceOperation};
pub use transport::{HttpTransport, TransportResponse, UreqTransport};
