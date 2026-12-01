//! Private storage for files containing account or source credentials.
//! Existing caller-selected parent directories keep their permissions.

use std::{
    fs, io,
    path::{Path, PathBuf},
};

#[cfg(windows)]
#[path = "private_storage_windows.rs"]
pub mod windows;

#[cfg(unix)]
use std::os::unix::{ffi::OsStrExt, fs::DirBuilderExt};

fn invalid(path: &Path) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        format!(
            "Private storage must use a regular file or directory, not a symbolic link: {}",
            path.display()
        ),
    )
}

/// Resolve legitimate ancestor aliases (for example macOS /var) while keeping
/// the final database filename unresolved so NOFOLLOW can reject its links.
pub fn canonical_private_path(path: &Path) -> io::Result<PathBuf> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if !metadata.is_file() => return Err(invalid(path)),
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let name = path.file_name().ok_or_else(|| invalid(path))?;
    let parent = path
        .parent()
        .filter(|value| !value.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    Ok(fs::canonicalize(parent)?.join(name))
}

pub fn ensure_private_directory(path: &Path, restrict_existing: bool) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata)
            if metadata.file_type().is_symlink()
                && !restrict_existing
                && fs::metadata(path)?.is_dir() =>
        {
            return Ok(());
        }
        Ok(metadata) if !metadata.is_dir() => return Err(invalid(path)),
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            #[cfg(windows)]
            {
                if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
                    ensure_private_directory(parent, false)?;
                }
                windows::create_directory(path)?;
            }
            #[cfg(not(windows))]
            {
                let mut builder = fs::DirBuilder::new();
                builder.recursive(true);
                #[cfg(unix)]
                builder.mode(0o700);
                builder.create(path)?;
            }
        }
        Err(error) => return Err(error),
    }
    #[cfg(unix)]
    if restrict_existing {
        set_mode_without_following(path, 0o700)?;
    }
    #[cfg(windows)]
    if restrict_existing {
        windows::protect_path(path, true)?;
    }
    Ok(())
}

/// No raw open/close on a live SQLite inode: closing such a descriptor would
/// discard POSIX locks held by other SQLite connections in this process.
pub fn protect_private_file(path: &Path, missing_ok: bool) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if !metadata.is_file() => return Err(invalid(path)),
        Ok(_) => {}
        Err(error) if missing_ok && error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    }
    #[cfg(unix)]
    if let Err(error) = set_mode_without_following(path, 0o600)
        && !(missing_ok && error.kind() == io::ErrorKind::NotFound)
    {
        return Err(error);
    }
    #[cfg(windows)]
    if let Err(error) = windows::protect_path(path, false)
        && !(missing_ok && error.kind() == io::ErrorKind::NotFound)
    {
        return Err(error);
    }
    Ok(())
}

#[cfg(unix)]
fn set_mode_without_following(path: &Path, mode: u32) -> io::Result<()> {
    #[cfg(target_os = "macos")]
    type Mode = u16;
    #[cfg(not(target_os = "macos"))]
    type Mode = u32;
    unsafe extern "C" {
        fn fchmodat(directory: i32, path: *const std::ffi::c_char, mode: Mode, flags: i32) -> i32;
    }
    let name = std::ffi::CString::new(path.as_os_str().as_bytes()).map_err(|_| invalid(path))?;
    #[cfg(target_os = "macos")]
    let (current_directory, no_follow) = (-2, 0x20);
    #[cfg(not(target_os = "macos"))]
    let (current_directory, no_follow) = (-100, 0x100);
    if unsafe { fchmodat(current_directory, name.as_ptr(), mode as Mode, no_follow) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).unwrap().permissions().mode() & 0o7777
    }

    #[test]
    fn only_new_owned_directories_are_restricted_automatically() {
        let root = tempfile::tempdir().unwrap();
        fs::set_permissions(root.path(), fs::Permissions::from_mode(0o755)).unwrap();
        let data = root.path().join("nested/StillData");
        ensure_private_directory(&data, false).unwrap();
        assert_eq!(mode(&data), 0o700);
        assert_eq!(mode(data.parent().unwrap()), 0o700);
        assert_eq!(mode(root.path()), 0o755);
        ensure_private_directory(root.path(), false).unwrap();
        assert_eq!(mode(root.path()), 0o755);
    }

    #[test]
    fn sensitive_tree_and_file_symlinks_cannot_change_external_permissions() {
        let root = tempfile::tempdir().unwrap();
        let outside = root.path().join("outside");
        fs::create_dir(&outside).unwrap();
        fs::set_permissions(&outside, fs::Permissions::from_mode(0o755)).unwrap();
        let file = outside.join("secret");
        fs::write(&file, "outside").unwrap();
        fs::set_permissions(&file, fs::Permissions::from_mode(0o644)).unwrap();
        let directory_link = root.path().join("permissions");
        let file_link = root.path().join("wallpaper.db");
        symlink(&outside, &directory_link).unwrap();
        symlink(&file, &file_link).unwrap();
        assert!(ensure_private_directory(&directory_link, true).is_err());
        assert!(protect_private_file(&file_link, false).is_err());
        assert_eq!(mode(&outside), 0o755);
        assert_eq!(mode(&file), 0o644);
    }
}
