//! Client for the native driver protocol shared with the GUI.
//! Callers hold the profile shared root lease across discovery and execution.
mod client;
mod manifest;
mod process;
mod store;
#[cfg(windows)]
pub mod windows_native;

pub use client::{DesktopSnapshot, DriverClient, DriverRecord, DriverSession};
pub use manifest::{
    DisplayInfo, DriverCapabilities, DriverCommand, DriverManifest, DriverOperation,
};
pub use store::Selection as DriverSelection;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum PlatformError {
    #[error("platform driver: {0}")]
    Invalid(String),
    #[error("platform driver I/O: {0}")]
    Io(#[from] std::io::Error),
    #[error("platform driver JSON: {0}")]
    Json(#[from] serde_json::Error),
}
pub(crate) type Result<T> = std::result::Result<T, PlatformError>;
pub(crate) fn invalid(message: impl Into<String>) -> PlatformError {
    PlatformError::Invalid(message.into())
}
