use std::sync::{Arc, Barrier};

use super::*;

#[test]
fn parallel_short_read_connections_survive_repeated_last_close() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("wallpaper.db");
    {
        let database = Database::open(&path).unwrap();
        database.bind_portable_root(root.path()).unwrap();
        database.set_setting("parallel", "saved").unwrap();
    }
    let boundary = Arc::new(Barrier::new(8));
    let failures = std::thread::scope(|scope| {
        let workers: Vec<_> = (0..8)
            .map(|worker| {
                let boundary = boundary.clone();
                let path = &path;
                let root = root.path();
                scope.spawn(move || {
                    let mut failures = Vec::new();
                    for round in 0..256 {
                        boundary.wait();
                        // Stagger the starts so one reader may close the last
                        // connection while another is still opening sidecars.
                        let stagger_us = ((worker + round) % 8 * 150) as u64;
                        if stagger_us > 0 {
                            let target = std::time::Instant::now()
                                + std::time::Duration::from_micros(stagger_us);
                            while std::time::Instant::now() < target {
                                std::thread::yield_now();
                            }
                        }
                        let result = Database::open(path).and_then(|database| {
                            database.bind_portable_root(root)?;
                            database.setting("parallel")
                        });
                        if !matches!(&result, Ok(Some(value)) if value == "saved") {
                            failures.push(format!("worker {worker}, round {round}: {result:?}"));
                        }
                        // All eight connections close before the next wave.
                        // SQLite must repeatedly create and remove WAL/SHM;
                        // keeping one connection alive would hide that race.
                        boundary.wait();
                    }
                    failures
                })
            })
            .collect();
        workers
            .into_iter()
            .flat_map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>()
    });
    assert!(
        failures.is_empty(),
        "{} failures: {}",
        failures.len(),
        failures
            .iter()
            .take(12)
            .cloned()
            .collect::<Vec<_>>()
            .join("\n")
    );
}
