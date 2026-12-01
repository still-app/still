//! Bounded file hashing for content-cache validation, without decoding images.
use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{
    Mutex,
    atomic::{AtomicUsize, Ordering},
};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

const MAX_FILES: usize = 1024;

fn digest(path: &Path) -> Option<String> {
    if !path.is_absolute() || !path.symlink_metadata().ok()?.is_file() {
        return None;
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
    Some(format!("{:x}", hash.finalize()))
}

pub(super) fn execute(paths: Vec<PathBuf>) -> Result<Value, String> {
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
        .clamp(1, 8)
        .min(paths.len());
    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                loop {
                    let index = next.fetch_add(1, Ordering::Relaxed);
                    if index >= paths.len() {
                        break;
                    }
                    *results[index].lock().unwrap() = digest(&paths[index]);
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
}
