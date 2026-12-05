pub mod file_hashes;
pub mod http_client;
pub mod image_limits;
pub mod thumbnails;

use std::path::PathBuf;
use wallpaper_core::PortablePaths;
use wallpaper_storage::Database;

/// Opens the SQLite library database anchored to an absolute portable root.
pub fn open_portable_database(root: PathBuf) -> Result<Database, String> {
    if !root.is_absolute() {
        return Err("Portable root must be an absolute path".into());
    }
    let paths = PortablePaths::open_root(root).map_err(|error| error.to_string())?;
    paths.ensure_layout().map_err(|error| error.to_string())?;
    let database = Database::open(&paths.database).map_err(|error| error.to_string())?;
    database
        .bind_portable_root(&paths.root)
        .map_err(|error| error.to_string())?;
    Ok(database)
}
