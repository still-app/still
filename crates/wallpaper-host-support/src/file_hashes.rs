//! Bounded file hashing for content-cache validation, without decoding images.
use std::collections::{BTreeMap, HashMap};
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{
    Mutex, OnceLock,
    atomic::{AtomicUsize, Ordering},
};
use std::time::SystemTime;

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const MAX_FILES: usize = 1024;
const MAX_HASH_WORKERS: usize = 4;
const MAX_HASH_CACHE_ENTRIES: usize = 512;

type FileHashCacheEntry = (u64, SystemTime, String);

fn file_hash_cache() -> &'static Mutex<HashMap<PathBuf, FileHashCacheEntry>> {
    static CACHE: OnceLock<Mutex<HashMap<PathBuf, FileHashCacheEntry>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Streams a regular file via an absolute path to compute its lowercase hex SHA-256 digest,
/// reusing process-local results when file length and modification timestamp are unchanged.
pub fn digest_file(path: &Path) -> Option<String> {
    if !path.is_absolute() {
        return None;
    }
    let meta = path.symlink_metadata().ok()?;
    if !meta.is_file() {
        return None;
    }
    let len = meta.len();
    let modified = meta.modified().ok();
    if let Some(mtime) = modified
        && let Ok(guard) = file_hash_cache().lock()
        && let Some((cached_len, cached_mtime, cached_hash)) = guard.get(path)
        && *cached_len == len
        && *cached_mtime == mtime
    {
        return Some(cached_hash.clone());
    }
    let mut file = File::open(path).ok()?;
    let mut hash = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    loop {
        let count = file.read(&mut buffer).ok()?;
        if count == 0 {
            break;
        }
        hash.update(&buffer[..count]);
    }
    let digest = format!("{:x}", hash.finalize());
    if let Some(mtime) = modified
        && let Ok(mut guard) = file_hash_cache().lock()
    {
        if guard.len() >= MAX_HASH_CACHE_ENTRIES && !guard.contains_key(path) {
            guard.clear();
        }
        guard.insert(path.to_path_buf(), (len, mtime, digest.clone()));
    }
    Some(digest)
}

pub fn execute(paths: Vec<PathBuf>) -> Result<Value, String> {
    if paths.len() > MAX_FILES {
        return Err(format!(
            "At most {MAX_FILES} files may be hashed per request"
        ));
    }
    let results: Vec<Mutex<Option<String>>> = (0..paths.len()).map(|_| Mutex::new(None)).collect();
    let next = AtomicUsize::new(0);
    let workers = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(1)
        .clamp(1, MAX_HASH_WORKERS)
        .min(paths.len());
    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                loop {
                    let index = next.fetch_add(1, Ordering::Relaxed);
                    if index >= paths.len() {
                        break;
                    }
                    *results[index].lock().unwrap() = digest_file(&paths[index]);
                }
            });
        }
    });
    let mut hashes = BTreeMap::new();
    let mut failed = 0;
    for (path, result) in paths.into_iter().zip(results) {
        if let Some(hash) = result.into_inner().unwrap() {
            hashes.insert(path.to_string_lossy().into_owned(), hash);
        } else {
            failed += 1;
        }
    }
    Ok(json!({"hashes":hashes,"failed":failed}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hashes_actual_bytes_and_streams_large_files_without_changing_mtime() {
        let dir = tempfile::tempdir().unwrap();
        let empty = dir.path().join("empty.bin");
        let large = dir.path().join("large.bin");
        std::fs::write(&empty, []).unwrap();
        let bytes = vec![73_u8; 192 * 1024 + 19];
        std::fs::write(&large, &bytes).unwrap();
        let stamp = large.metadata().unwrap().modified().unwrap();
        let result = execute(vec![empty.clone(), large.clone()]).unwrap();
        assert_eq!(result["failed"], 0);
        assert_eq!(
            result["hashes"][empty.to_string_lossy().as_ref()],
            format!("{:x}", Sha256::digest([]))
        );
        assert_eq!(
            result["hashes"][large.to_string_lossy().as_ref()],
            format!("{:x}", Sha256::digest(bytes))
        );
        assert_eq!(large.metadata().unwrap().modified().unwrap(), stamp);
    }

    #[test]
    fn missing_relative_and_nonfile_paths_fail_individually_and_batch_is_bounded() {
        let dir = tempfile::tempdir().unwrap();
        let valid = dir.path().join("valid");
        std::fs::write(&valid, b"abc").unwrap();
        let result = execute(vec![
            dir.path().to_owned(),
            dir.path().join("missing"),
            PathBuf::from("relative"),
            valid.clone(),
        ])
        .unwrap();
        assert_eq!(result["failed"], 3);
        assert_eq!(result["hashes"].as_object().unwrap().len(), 1);
        assert_eq!(execute(vec![]).unwrap(), json!({"hashes":{},"failed":0}));
        assert!(execute(vec![valid; MAX_FILES + 1]).is_err());
    }

    #[test]
    fn digest_cache_hits_on_unchanged_file_and_invalidates_on_content_update() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("cached.bin");
        std::fs::write(&file, b"version-1").unwrap();
        let first = digest_file(&file).unwrap();
        assert_eq!(digest_file(&file).unwrap(), first);

        // Rewrite with different length and advance mtime so cache invalidates deterministically.
        std::fs::write(&file, b"version-2-longer").unwrap();
        let second = digest_file(&file).unwrap();
        assert_ne!(first, second);
        assert_eq!(second, format!("{:x}", Sha256::digest(b"version-2-longer")));
    }
}
