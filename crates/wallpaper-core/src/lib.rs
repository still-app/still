pub mod library;
pub mod metadata_cleanup;
pub mod palette;
pub mod portable;
pub mod private_storage;
pub mod root_lease;
pub mod rules;
pub mod storage_layout;
pub mod sync;

pub use library::{DiscoveredAsset, LibraryError, scan_path, scan_path_with_existing};
pub use palette::extract_palette;
pub use portable::{PortablePathError, PortablePaths, clean_windows_path};
pub use wallpaper_model as model;
pub use wallpaper_model::*;
pub mod automation;
