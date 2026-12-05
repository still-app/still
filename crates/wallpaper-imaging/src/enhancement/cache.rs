//! Shared atomic file writer and bounded disk LRU cache manager for rendered
//! image caches (`cache/enhanced` and `cache/processed`).

use std::{
    collections::{HashMap, HashSet},
    ffi::OsString,
    fs,
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
    time::{Duration, SystemTime},
};

/// Default disk quota per managed image cache root (256 MiB).
pub(crate) const DEFAULT_MAX_BYTES: u64 = 256 * 1024 * 1024;
/// Hysteresis watermark percentage: prune down to 85% of `max_bytes`.
const HYSTERESIS_PERCENT: u64 = 85;
/// `relatime`-style minimum interval before touching a cache hit's mtime.
const MTIME_TOUCH_INTERVAL: Duration = Duration::from_secs(60);
/// Orphaned temporary files older than 10 minutes are safe to sweep.
const STALE_TMP_AGE: Duration = Duration::from_secs(600);

/// Atomically write `dest` by writing into a sibling `.{name}.{uuid}.tmp` file
/// and renaming it into place on success. Cleans up the temp file on error.
pub(crate) fn atomic_write_file(
    dest: &Path,
    writer: impl FnOnce(&Path) -> Result<(), String>,
) -> Result<(), String> {
    let parent = dest
        .parent()
        .ok_or("Cache destination has no parent directory")?;
    let name = dest
        .file_name()
        .and_then(|v| v.to_str())
        .ok_or("Cache destination has invalid file name")?;
    let tmp = parent.join(format!(".{name}.{}.tmp", uuid::Uuid::new_v4()));

    if let Err(error) = writer(&tmp) {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    if let Err(error) = fs::rename(&tmp, dest) {
        let _ = fs::remove_file(&tmp);
        return Err(error.to_string());
    }
    Ok(())
}

/// Update `path`'s modification timestamp on a cache hit using `relatime`-style
/// throttling so immediate repeated hits avoid metadata write amplification and
/// preserve mtime stability within `MTIME_TOUCH_INTERVAL`.
pub(crate) fn touch_on_hit(path: &Path) {
    let Ok(meta) = fs::metadata(path) else {
        return;
    };
    let Ok(mtime) = meta.modified() else {
        return;
    };
    let now = SystemTime::now();
    let should_touch = now
        .duration_since(mtime)
        .is_ok_and(|elapsed| elapsed >= MTIME_TOUCH_INTERVAL);
    if should_touch && let Ok(file) = fs::OpenOptions::new().write(true).open(path) {
        let _ = file.set_modified(now);
    }
}

#[derive(Hash, PartialEq, Eq)]
enum GroupKey {
    /// Paired `{stem}.png` and `{stem}.json` sidecar in the same directory.
    Paired(PathBuf, OsString),
    /// Standalone file with any other extension.
    Single(PathBuf),
}

struct CacheGroup {
    paths: Vec<PathBuf>,
    bytes: u64,
    mtime: SystemTime,
    protected: bool,
}

fn is_temp_file_name(name: &str) -> bool {
    name.starts_with('.') && name.ends_with(".tmp")
}

fn collect_entries(
    dir: &Path,
    now: SystemTime,
    protected_set: &HashSet<PathBuf>,
    groups: &mut HashMap<GroupKey, CacheGroup>,
    depth: usize,
) {
    if depth > 4 {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    let canon_dir = (!protected_set.is_empty())
        .then(|| fs::canonicalize(dir).ok())
        .flatten();
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.is_dir() {
            collect_entries(&path, now, protected_set, groups, depth + 1);
            continue;
        }
        if !meta.is_file() {
            continue;
        }
        let mtime = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
        let file_name = entry.file_name();
        if let Some(name_str) = file_name.to_str()
            && is_temp_file_name(name_str)
        {
            if now
                .duration_since(mtime)
                .is_ok_and(|age| age >= STALE_TMP_AGE)
            {
                let _ = fs::remove_file(&path);
            }
            continue;
        }

        let ext = path.extension().and_then(|v| v.to_str());
        let key = if matches!(ext, Some("png" | "json"))
            && let Some(stem) = path.file_stem()
        {
            GroupKey::Paired(dir.to_path_buf(), stem.to_os_string())
        } else {
            GroupKey::Single(path.clone())
        };

        let is_protected = protected_set.contains(&path)
            || canon_dir
                .as_ref()
                .is_some_and(|canon| protected_set.contains(&canon.join(&file_name)));
        let len = meta.len();

        let group = groups.entry(key).or_insert_with(|| CacheGroup {
            paths: Vec::with_capacity(2),
            bytes: 0,
            mtime,
            protected: false,
        });
        group.paths.push(path);
        group.bytes = group.bytes.saturating_add(len);
        if mtime > group.mtime {
            group.mtime = mtime;
        }
        group.protected |= is_protected;
    }
}

/// Sweep stale `.*.tmp` files (>10 min old) and enforce a disk LRU quota on
/// `dir`, grouping paired `{stem}.png` + `{stem}.json` entries so evicting a
/// cached image also deletes its sidecar metadata. Evicts oldest-mtime
/// non-protected groups down to `max_bytes * 85 / 100`.
pub(crate) fn prune_directory(dir: &Path, max_bytes: u64, protect: &[&Path]) {
    if !dir.is_dir() {
        return;
    }
    let now = SystemTime::now();
    let mut protected_set = HashSet::with_capacity(protect.len() * 2);
    for &path in protect {
        protected_set.insert(path.to_path_buf());
        if let Ok(canon) = fs::canonicalize(path) {
            protected_set.insert(canon);
        }
    }

    let mut groups: HashMap<GroupKey, CacheGroup> = HashMap::new();
    collect_entries(dir, now, &protected_set, &mut groups, 0);

    let mut total_bytes: u64 = groups.values().map(|g| g.bytes).sum();
    if total_bytes <= max_bytes {
        return;
    }

    let target_bytes = max_bytes.saturating_mul(HYSTERESIS_PERCENT) / 100;
    let mut evictable: Vec<CacheGroup> = groups
        .into_values()
        .filter(|group| !group.protected)
        .collect();
    evictable.sort_by(|a, b| {
        a.mtime
            .cmp(&b.mtime)
            .then_with(|| a.paths.first().cmp(&b.paths.first()))
    });

    for group in evictable {
        if total_bytes <= target_bytes {
            break;
        }
        for path in group.paths {
            let _ = fs::remove_file(&path);
        }
        total_bytes = total_bytes.saturating_sub(group.bytes);
    }
}

/// Run a startup sweep at most once per process for each distinct cache root.
pub(crate) fn prune_on_startup_once(dir: &Path, max_bytes: u64) {
    static PRUNED: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();
    let key = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let should_prune = {
        let mut seen = PRUNED
            .get_or_init(Default::default)
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        seen.insert(key)
    };
    if should_prune {
        prune_directory(dir, max_bytes, &[]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write_with_age(path: &Path, bytes: &[u8], age_secs: u64) {
        fs::write(path, bytes).unwrap();
        let target_time = SystemTime::now() - Duration::from_secs(age_secs);
        let file = fs::OpenOptions::new().write(true).open(path).unwrap();
        file.set_modified(target_time).unwrap();
    }

    #[test]
    fn atomic_write_commits_on_success_and_cleans_up_temp_on_failure() {
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("asset.png");

        let err = atomic_write_file(&dest, |tmp| {
            fs::write(tmp, b"partial").unwrap();
            Err("simulated failure".into())
        })
        .unwrap_err();
        assert!(err.contains("simulated failure"));
        assert!(!dest.exists());
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

        atomic_write_file(&dest, |tmp| {
            fs::write(tmp, b"complete").map_err(|e| e.to_string())
        })
        .unwrap();
        assert_eq!(fs::read(&dest).unwrap(), b"complete");
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    #[test]
    fn prune_evicts_oldest_paired_png_and_json_preserves_protected_and_sweeps_stale_tmp() {
        let dir = tempfile::tempdir().unwrap();
        let sub = dir.path().join("plugin-a");
        fs::create_dir_all(&sub).unwrap();

        // Stale temp file (>10 min old) must be removed; fresh temp file must survive.
        let stale_tmp = sub.join(".abc.1234.tmp");
        let fresh_tmp = sub.join(".def.5678.tmp");
        write_with_age(&stale_tmp, &[0u8; 500], 900);
        write_with_age(&fresh_tmp, &[0u8; 500], 10);

        // Three paired entries (each 1000 + 200 = 1200 bytes -> total 3600 bytes).
        // Oldest is protected, middle should be evicted, newest should survive.
        let protected_png = sub.join("aaa.png");
        let protected_json = sub.join("aaa.json");
        write_with_age(&protected_png, &[1u8; 1000], 5000);
        write_with_age(&protected_json, &[1u8; 200], 5000);

        let middle_png = sub.join("bbb.png");
        let middle_json = sub.join("bbb.json");
        write_with_age(&middle_png, &[2u8; 1000], 3000);
        write_with_age(&middle_json, &[2u8; 200], 3000);

        let newest_png = sub.join("ccc.png");
        let newest_json = sub.join("ccc.json");
        write_with_age(&newest_png, &[3u8; 1000], 100);
        write_with_age(&newest_json, &[3u8; 200], 100);

        // Cap = 2600 bytes, 85% target = 2210 bytes.
        // Evicting `bbb` (1200 bytes) leaves 2400 > 2210? Wait: let's set cap = 3000
        // (target = 2550) so evicting only `bbb` drops 3600 -> 2400 <= 2550!
        prune_directory(dir.path(), 3000, &[protected_png.as_path()]);

        assert!(!stale_tmp.exists(), "stale tmp should be swept");
        assert!(fresh_tmp.exists(), "active tmp should not be swept");
        assert!(protected_png.exists(), "protected png must survive");
        assert!(
            protected_json.exists(),
            "paired sidecar of protected png must survive"
        );
        assert!(
            !middle_png.exists(),
            "oldest unprotected png must be evicted"
        );
        assert!(
            !middle_json.exists(),
            "paired json sidecar must be evicted with its png"
        );
        assert!(newest_png.exists(), "newest png must survive");
        assert!(newest_json.exists(), "newest json must survive");
    }

    #[test]
    fn touch_on_hit_respects_relatime_interval() {
        let dir = tempfile::tempdir().unwrap();
        let fresh = dir.path().join("fresh.png");
        fs::write(&fresh, b"fresh").unwrap();
        let mtime_before = fs::metadata(&fresh).unwrap().modified().unwrap();
        touch_on_hit(&fresh);
        let mtime_after = fs::metadata(&fresh).unwrap().modified().unwrap();
        assert_eq!(
            mtime_before, mtime_after,
            "fresh hit must not rewrite mtime"
        );

        let old = dir.path().join("old.png");
        write_with_age(&old, b"old", 180);
        let old_before = fs::metadata(&old).unwrap().modified().unwrap();
        touch_on_hit(&old);
        let old_after = fs::metadata(&old).unwrap().modified().unwrap();
        assert!(old_after > old_before, "stale hit must advance mtime");
    }
}
