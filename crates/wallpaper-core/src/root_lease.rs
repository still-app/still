//! Cooperative portable-root coordination. The lock file has a permanent inode:
//! callers must never archive, rename, unlink or replace it during maintenance.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
    thread,
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::private_storage::{ensure_private_directory, protect_private_file};

pub const ROOT_LEASE_FILE: &str = ".still-root.lock";
pub const ROOT_EPOCH_FILE: &str = ".still-root.epoch";
pub const ROOT_EPOCH_TEMP_PREFIX: &str = ".still-root.epoch.tmp-";
pub const INITIAL_ROOT_EPOCH: &str = "initial";
pub const DEFAULT_LEASE_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum LeaseMode {
    Shared,
    #[default]
    Exclusive,
}

#[derive(Debug)]
pub struct RootLease {
    file: File,
    root: PathBuf,
    mode: LeaseMode,
    epoch: String,
    previous_epoch: String,
}

pub fn canonical_root(root: &Path) -> io::Result<PathBuf> {
    if !root.is_absolute() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Portable root must be absolute",
        ));
    }
    let canonical = root.canonicalize()?;
    if !canonical.is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Portable root must be a directory",
        ));
    }
    Ok(canonical)
}

impl RootLease {
    /// Creates a missing root privately, preserving existing parent/root modes.
    pub fn acquire(root: &Path, mode: LeaseMode, timeout: Duration) -> io::Result<Self> {
        Self::acquire_with_epoch(root, mode, timeout, None)
    }

    pub fn acquire_with_epoch(
        root: &Path,
        mode: LeaseMode,
        timeout: Duration,
        expected_epoch: Option<&str>,
    ) -> io::Result<Self> {
        if !root.is_absolute() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "Portable root must be absolute",
            ));
        }
        ensure_private_directory(root, false)?;
        Self::open_and_lock(canonical_root(root)?, mode, timeout, expected_epoch)
    }

    /// A dry run on an absent root has no filesystem effects. An existing root
    /// may gain only the private empty coordination file, not business data.
    pub fn acquire_existing(
        root: &Path,
        mode: LeaseMode,
        timeout: Duration,
    ) -> io::Result<Option<Self>> {
        match canonical_root(root) {
            Ok(root) => Self::open_and_lock(root, mode, timeout, None).map(Some),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    fn open_and_lock(
        root: PathBuf,
        mode: LeaseMode,
        timeout: Duration,
        expected_epoch: Option<&str>,
    ) -> io::Result<Self> {
        let path = root.join(ROOT_LEASE_FILE);
        match fs::symlink_metadata(&path) {
            Ok(metadata) if !metadata.is_file() => return Err(invalid_lock()),
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        let mut options = OpenOptions::new();
        options.read(true).write(true).create(true).truncate(false);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            // Reject reparse points after opening them, and prevent deletion or
            // renaming of the coordination file while any lease owns a handle.
            options.share_mode(0x1 | 0x2).custom_flags(0x0020_0000);
        }
        let file = options.open(&path)?;
        if !file.metadata()?.is_file() {
            return Err(invalid_lock());
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::MetadataExt;
            if file.metadata()?.file_attributes() & 0x400 != 0 {
                return Err(invalid_lock());
            }
        }
        protect_private_file(&path, false)?;
        let started = Instant::now();
        loop {
            let result = match mode {
                LeaseMode::Shared => fs2::FileExt::try_lock_shared(&file),
                LeaseMode::Exclusive => fs2::FileExt::try_lock_exclusive(&file),
            };
            match result {
                Ok(()) => break,
                Err(error)
                    if error.raw_os_error() == fs2::lock_contended_error().raw_os_error() =>
                {
                    let remaining = timeout.saturating_sub(started.elapsed());
                    if remaining.is_zero() {
                        return Err(io::Error::new(
                            io::ErrorKind::WouldBlock,
                            "Portable root is busy with another operation; retry after it finishes",
                        ));
                    }
                    thread::sleep(remaining.min(Duration::from_millis(20)));
                }
                Err(error) => return Err(error),
            }
        }
        // Inspect the version only after taking the OS lock. Exclusive owners
        // publish the boundary before doing any business-data mutation.
        let previous_epoch = read_epoch(&root)?;
        let mut lease = Self {
            file,
            root,
            mode,
            epoch: previous_epoch.clone(),
            previous_epoch,
        };
        lease.verify_identity()?;
        if expected_epoch.is_some_and(|expected| expected != lease.previous_epoch) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Portable root epoch changed during maintenance; reload its state before continuing",
            ));
        }
        if mode == LeaseMode::Exclusive {
            let epoch = Uuid::new_v4().to_string();
            write_epoch(&lease.root, &epoch)?;
            lease.epoch = epoch;
        }
        lease.verify_identity()?;
        Ok(lease)
    }

    pub fn root(&self) -> &Path {
        &self.root
    }
    pub fn mode(&self) -> LeaseMode {
        self.mode
    }
    pub fn epoch(&self) -> &str {
        &self.epoch
    }
    pub fn previous_epoch(&self) -> &str {
        &self.previous_epoch
    }

    /// Detect a removed/replaced lock rather than claiming that an orphaned
    /// handle still coordinates operations on the root's current lock file.
    pub fn verify_identity(&self) -> io::Result<()> {
        let metadata = fs::symlink_metadata(self.root.join(ROOT_LEASE_FILE))?;
        let held = self.file.metadata()?;
        if !metadata.is_file() || !held.is_file() {
            return Err(invalid_lock());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if held.dev() != metadata.dev() || held.ino() != metadata.ino() || held.nlink() == 0 {
                return Err(invalid_lock());
            }
        }
        if read_epoch(&self.root)? != self.epoch {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Portable root epoch changed while its lease was held",
            ));
        }
        Ok(())
    }
}

/// Coordination state is host-owned, never portable backup payload. Compare
/// case-insensitively so archives cannot smuggle a Windows spelling variant.
pub fn is_root_coordination_file(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    matches!(
        name.as_str(),
        ROOT_LEASE_FILE | ".still-instance.lock" | ROOT_EPOCH_FILE
    ) || name.starts_with(ROOT_EPOCH_TEMP_PREFIX)
}

fn read_epoch(root: &Path) -> io::Result<String> {
    let path = root.join(ROOT_EPOCH_FILE);
    let metadata = match fs::symlink_metadata(&path) {
        Ok(metadata) if metadata.is_file() => metadata,
        Ok(_) => return Err(invalid_epoch()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            return Ok(INITIAL_ROOT_EPOCH.into());
        }
        Err(error) => return Err(error),
    };
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if metadata.nlink() != 1 {
            return Err(invalid_epoch());
        }
    }
    if metadata.len() > 64 {
        return Err(invalid_epoch());
    }
    protect_private_file(&path, false)?;
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.custom_flags(0x0020_0000);
    }
    let file = options.open(&path)?;
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        if file.metadata()?.file_attributes() & 0x400 != 0 {
            return Err(invalid_epoch());
        }
    }
    let mut text = String::new();
    file.take(65).read_to_string(&mut text)?;
    let value = text.trim();
    if text.len() > 64
        || Uuid::parse_str(value)
            .map(|uuid| uuid.to_string() != value)
            .unwrap_or(true)
    {
        return Err(invalid_epoch());
    }
    Ok(value.to_owned())
}

fn write_epoch(root: &Path, epoch: &str) -> io::Result<()> {
    let target = root.join(ROOT_EPOCH_FILE);
    let temporary = root.join(format!("{ROOT_EPOCH_TEMP_PREFIX}{}", Uuid::new_v4()));
    let result = (|| {
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
        }
        let mut file = options.open(&temporary)?;
        protect_private_file(&temporary, false)?;
        file.write_all(epoch.as_bytes())?;
        file.sync_all()?;
        drop(file);
        protect_private_file(&target, true)?;
        replace_epoch(&temporary, &target)?;
        #[cfg(unix)]
        File::open(root)?.sync_all()?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temporary);
    }
    result
}

#[cfg(not(windows))]
fn replace_epoch(source: &Path, target: &Path) -> io::Result<()> {
    fs::rename(source, target)
}
#[cfg(windows)]
fn replace_epoch(source: &Path, target: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn MoveFileExW(source: *const u16, target: *const u16, flags: u32) -> i32;
    }
    let source: Vec<u16> = source.as_os_str().encode_wide().chain(Some(0)).collect();
    let target: Vec<u16> = target.as_os_str().encode_wide().chain(Some(0)).collect();
    // Atomic replacement plus write-through; the separate permanent lock inode
    // is never renamed, truncated or removed by an epoch transition.
    if unsafe { MoveFileExW(source.as_ptr(), target.as_ptr(), 0x1 | 0x8) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

fn invalid_epoch() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "Portable root epoch must be an unchanged regular private UUID file",
    )
}

fn invalid_lock() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "Portable root coordination file is not a regular unchanged file; do not remove or replace it",
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{BufRead, BufReader, Write},
        process::{Command, Stdio},
    };

    // Spawn the same test executable: no platform-specific helper language or
    // environment is required for actual two-process lock verification.
    fn child(root: &Path, mode: &str) -> Command {
        let mut command = Command::new(std::env::current_exe().unwrap());
        command
            .args(["--exact", "root_lease::tests::child_process", "--nocapture"])
            .env("STILL_LEASE_TEST_ROOT", root)
            .env("STILL_LEASE_TEST_MODE", mode);
        command
    }

    fn probe(root: &Path, mode: &str) -> String {
        let output = child(root, mode).output().unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8(output.stdout).unwrap()
    }

    #[test]
    fn child_process() {
        let Some(root) = std::env::var_os("STILL_LEASE_TEST_ROOT") else {
            return;
        };
        let mode = if std::env::var("STILL_LEASE_TEST_MODE").unwrap() == "shared" {
            LeaseMode::Shared
        } else {
            LeaseMode::Exclusive
        };
        let expected = std::env::var("STILL_LEASE_TEST_EXPECTED_EPOCH").ok();
        match RootLease::acquire_with_epoch(
            Path::new(&root),
            mode,
            Duration::from_millis(80),
            expected.as_deref(),
        ) {
            Ok(lease) => {
                println!("LEASE_READY {}", lease.epoch());
                std::io::stdout().flush().unwrap();
                let mut line = String::new();
                std::io::stdin().read_line(&mut line).unwrap();
            }
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => println!("LEASE_BUSY"),
            Err(error) if error.to_string().contains("epoch changed") => {
                println!("LEASE_EPOCH_CHANGED")
            }
            Err(error) => panic!("child lease failed: {error}"),
        }
    }

    fn identity(path: &Path) -> (u64, u128) {
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            let metadata = fs::metadata(path).unwrap();
            (metadata.dev(), u128::from(metadata.ino()))
        }
        #[cfg(windows)]
        {
            use std::os::windows::io::AsRawHandle;
            #[link(name = "kernel32")]
            unsafe extern "system" {
                fn GetFileInformationByHandleEx(
                    handle: *mut std::ffi::c_void,
                    class: i32,
                    info: *mut std::ffi::c_void,
                    size: u32,
                ) -> i32;
            }
            let file = File::open(path).unwrap();
            let mut info = [0u64; 3];
            assert_ne!(
                unsafe {
                    GetFileInformationByHandleEx(
                        file.as_raw_handle(),
                        18,
                        info.as_mut_ptr().cast(),
                        size_of_val(&info) as u32,
                    )
                },
                0
            );
            (info[0], u128::from(info[1]) << 64 | u128::from(info[2]))
        }
    }

    #[test]
    fn epoch_detects_external_maintenance_before_old_state_can_resume() {
        let folder = tempfile::tempdir().unwrap();
        let shared = RootLease::acquire(folder.path(), LeaseMode::Shared, Duration::ZERO).unwrap();
        let initial = shared.epoch().to_owned();
        assert_eq!(initial, INITIAL_ROOT_EPOCH);
        assert!(!folder.path().join(ROOT_EPOCH_FILE).exists());
        let lock = folder.path().join(ROOT_LEASE_FILE);
        let original_identity = identity(&lock);
        assert!(probe(folder.path(), "exclusive").contains("LEASE_BUSY"));
        drop(shared);
        assert!(probe(folder.path(), "exclusive").contains("LEASE_READY"));
        let external_epoch = read_epoch(folder.path()).unwrap();
        assert_ne!(initial, external_epoch);
        for mode in [LeaseMode::Shared, LeaseMode::Exclusive] {
            let error =
                RootLease::acquire_with_epoch(folder.path(), mode, Duration::ZERO, Some(&initial))
                    .unwrap_err();
            assert!(error.to_string().contains("epoch changed"));
            assert_eq!(
                read_epoch(folder.path()).unwrap(),
                external_epoch,
                "mismatch cannot advance the epoch"
            );
        }
        let own = RootLease::acquire_with_epoch(
            folder.path(),
            LeaseMode::Exclusive,
            Duration::ZERO,
            Some(&external_epoch),
        )
        .unwrap();
        assert_eq!(own.previous_epoch(), external_epoch);
        let current = own.epoch().to_owned();
        assert_ne!(current, external_epoch);
        assert_eq!(identity(&lock), original_identity);
        drop(own);
        let reloaded = RootLease::acquire_with_epoch(
            folder.path(),
            LeaseMode::Shared,
            Duration::ZERO,
            Some(&current),
        )
        .unwrap();
        assert_eq!(reloaded.epoch(), current);
        assert_eq!(reloaded.previous_epoch(), current);
        assert_eq!(identity(&lock), original_identity);
    }

    #[test]
    fn bad_epoch_metadata_is_fail_closed_and_coordination_names_are_not_backup_data() {
        let root = tempfile::tempdir().unwrap();
        for text in ["", "initial", "not-a-uuid", &"x".repeat(100)] {
            fs::write(root.path().join(ROOT_EPOCH_FILE), text).unwrap();
            assert!(RootLease::acquire(root.path(), LeaseMode::Shared, Duration::ZERO).is_err());
            assert_eq!(
                fs::read_to_string(root.path().join(ROOT_EPOCH_FILE)).unwrap(),
                text
            );
        }
        for name in [
            ROOT_LEASE_FILE,
            ".still-instance.lock",
            ROOT_EPOCH_FILE,
            ".STILL-ROOT.EPOCH",
            ".still-root.epoch.tmp-random",
            ".STILL-ROOT.EPOCH.TMP-random",
        ] {
            assert!(is_root_coordination_file(name));
        }
        assert!(!is_root_coordination_file("automation.json"));
        assert!(!is_root_coordination_file("image.still-root.epoch.png"));
    }

    #[cfg(unix)]
    #[test]
    fn epoch_links_cannot_read_or_modify_external_files() {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let root = tempfile::tempdir().unwrap();
        let outside = root.path().join("outside");
        fs::write(&outside, Uuid::new_v4().to_string()).unwrap();
        fs::set_permissions(&outside, fs::Permissions::from_mode(0o644)).unwrap();
        let epoch = root.path().join(ROOT_EPOCH_FILE);
        symlink(&outside, &epoch).unwrap();
        assert!(RootLease::acquire(root.path(), LeaseMode::Exclusive, Duration::ZERO).is_err());
        assert_eq!(
            fs::metadata(&outside).unwrap().permissions().mode() & 0o777,
            0o644
        );
        fs::remove_file(&epoch).unwrap();
        fs::hard_link(&outside, &epoch).unwrap();
        assert!(RootLease::acquire(root.path(), LeaseMode::Shared, Duration::ZERO).is_err());
        assert_eq!(
            fs::metadata(&outside).unwrap().permissions().mode() & 0o777,
            0o644
        );
    }

    #[test]
    fn shared_processes_coexist_and_exclusive_waits_with_a_bound() {
        let folder = tempfile::tempdir().unwrap();
        let lease = RootLease::acquire(folder.path(), LeaseMode::Shared, Duration::ZERO).unwrap();
        assert!(probe(folder.path(), "shared").contains("LEASE_READY"));
        assert!(probe(folder.path(), "exclusive").contains("LEASE_BUSY"));
        drop(lease);
        assert!(probe(folder.path(), "exclusive").contains("LEASE_READY"));
    }

    #[test]
    fn process_exit_releases_an_exclusive_lock_without_deleting_the_file() {
        let folder = tempfile::tempdir().unwrap();
        let mut process = child(folder.path(), "exclusive")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut output = BufReader::new(process.stdout.take().unwrap());
        loop {
            let mut line = String::new();
            assert_ne!(
                output.read_line(&mut line).unwrap(),
                0,
                "child exited before taking its lease"
            );
            if line.contains("LEASE_READY") {
                break;
            }
        }
        let result =
            RootLease::acquire(folder.path(), LeaseMode::Shared, Duration::from_millis(50));
        assert_eq!(result.unwrap_err().kind(), io::ErrorKind::WouldBlock);
        process.kill().unwrap();
        process.wait().unwrap();
        let _lease =
            RootLease::acquire(folder.path(), LeaseMode::Exclusive, Duration::from_secs(1))
                .unwrap();
        assert!(folder.path().join(ROOT_LEASE_FILE).is_file());
    }

    #[test]
    fn absent_dry_run_has_no_effect_existing_dry_run_adds_only_an_empty_lock() {
        let folder = tempfile::tempdir().unwrap();
        let absent = folder.path().join("absent");
        assert!(
            RootLease::acquire_existing(&absent, LeaseMode::Shared, Duration::ZERO)
                .unwrap()
                .is_none()
        );
        assert!(!absent.exists());
        let lease = RootLease::acquire_existing(folder.path(), LeaseMode::Shared, Duration::ZERO)
            .unwrap()
            .unwrap();
        assert_eq!(fs::read_dir(folder.path()).unwrap().count(), 1);
        assert_eq!(
            fs::metadata(folder.path().join(ROOT_LEASE_FILE))
                .unwrap()
                .len(),
            0
        );
        lease.verify_identity().unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(folder.path().join(ROOT_LEASE_FILE))
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777,
                0o600
            );
        }
    }

    #[cfg(unix)]
    #[test]
    fn aliases_coordinate_leaf_links_are_rejected_and_removed_locks_are_detected() {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let folder = tempfile::tempdir().unwrap();
        let root = folder.path().join("root");
        fs::create_dir(&root).unwrap();
        fs::set_permissions(&root, fs::Permissions::from_mode(0o755)).unwrap();
        let alias = folder.path().join("alias");
        symlink(&root, &alias).unwrap();
        let lease = RootLease::acquire(&root, LeaseMode::Shared, Duration::ZERO).unwrap();
        assert!(probe(&alias, "exclusive").contains("LEASE_BUSY"));
        assert_eq!(
            fs::metadata(&root).unwrap().permissions().mode() & 0o777,
            0o755
        );
        let lock = root.join(ROOT_LEASE_FILE);
        fs::remove_file(&lock).unwrap();
        assert!(lease.verify_identity().is_err());
        fs::write(&lock, "").unwrap();
        assert!(
            lease.verify_identity().is_err(),
            "replacement must not validate an orphaned old lock"
        );
        drop(lease);
        fs::remove_file(&lock).unwrap();
        let outside = folder.path().join("outside");
        fs::write(&outside, "outside").unwrap();
        fs::set_permissions(&outside, fs::Permissions::from_mode(0o644)).unwrap();
        symlink(&outside, &lock).unwrap();
        assert!(RootLease::acquire(&root, LeaseMode::Shared, Duration::ZERO).is_err());
        assert_eq!(fs::read_to_string(&outside).unwrap(), "outside");
        assert_eq!(
            fs::metadata(&outside).unwrap().permissions().mode() & 0o777,
            0o644
        );
    }
}
