#![cfg(windows)]

use std::{
    fs,
    io::{BufRead, BufReader, BufWriter, Write},
    path::Path,
    process::{Child, ChildStdin, ChildStdout, Command, Stdio},
    sync::{Mutex, OnceLock},
};
use wallpaper_core::private_storage::{ensure_private_directory, protect_private_file};
use wallpaper_storage::Database;

struct AclWorker {
    _child: Child,
    stdin: BufWriter<ChildStdin>,
    stdout: BufReader<ChildStdout>,
}

impl AclWorker {
    fn start() -> Self {
        let script = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../scripts/test-support/private_acl.ps1");
        let mut child = Command::new("powershell.exe")
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(script)
            .arg("-Batch")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .unwrap();
        let stdin = BufWriter::new(child.stdin.take().unwrap());
        let stdout = BufReader::new(child.stdout.take().unwrap());
        Self {
            _child: child,
            stdin,
            stdout,
        }
    }

    fn call(&mut self, mode: &str, path: &Path, target: Option<&Path>) -> serde_json::Value {
        let payload = serde_json::json!({
            "mode": mode,
            "path": path.to_string_lossy(),
            "target": target.map(|t| t.to_string_lossy().into_owned()),
        });
        serde_json::to_writer(&mut self.stdin, &payload).unwrap();
        self.stdin.write_all(b"\n").unwrap();
        self.stdin.flush().unwrap();
        let mut line = String::new();
        let read = self.stdout.read_line(&mut line).unwrap();
        assert!(read > 0, "private_acl.ps1 -Batch exited unexpectedly");
        serde_json::from_str(line.trim()).unwrap()
    }
}

fn acl_op(mode: &str, path: &Path, target: Option<&Path>) -> serde_json::Value {
    static WORKER: OnceLock<Mutex<AclWorker>> = OnceLock::new();
    let mutex = WORKER.get_or_init(|| Mutex::new(AclWorker::start()));
    mutex.lock().unwrap().call(mode, path, target)
}

fn acl(mode: &str, path: &Path) -> serde_json::Value {
    acl_op(mode, path, None)
}
fn private(path: &Path) {
    let descriptor = acl("inspect", path);
    assert_eq!(
        descriptor["outsider"],
        "granted=0;error=5",
        "{}: {descriptor}",
        path.display()
    );
    assert_eq!(descriptor["protected"], true);
}

fn share_file(path: &Path) {
    let result = Command::new("icacls.exe")
        .arg(path)
        .args(["/grant", "*S-1-1-0:R"])
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(acl("inspect", path)["outsider"], "granted=1;error=0");
}

// A process boundary is essential: an existing SQLite winShmNode in this
// process would reuse its mapping instead of reopening the legacy SHM file.
#[test]
#[ignore = "subprocess producer; invoked only by the legacy-file regression"]
fn legacy_wal_producer() {
    let path = std::env::var_os("STILL_TEST_LEGACY_SQLITE_PATH").unwrap();
    let database = Database::open(Path::new(&path)).unwrap();
    database
        .set_setting("legacy", "FAKE-LEGACY-SECRET")
        .unwrap();
    // Model a crashed application: leave the live WAL and SHM on disk.
    std::process::exit(0);
}

#[test]
fn legacy_database_wal_and_shm_are_repaired_on_their_sqlite_handles() {
    let scratch = tempfile::tempdir().unwrap();
    let before = acl("share", scratch.path());
    let path = scratch.path().join("旧图库-wallpaper.db");
    let producer = Command::new(std::env::current_exe().unwrap())
        .args(["--ignored", "--exact", "legacy_wal_producer"])
        .env("STILL_TEST_LEGACY_SQLITE_PATH", &path)
        .output()
        .unwrap();
    assert!(
        producer.status.success(),
        "{}",
        String::from_utf8_lossy(&producer.stderr)
    );
    for suffix in ["", "-wal", "-shm"] {
        share_file(&scratch.path().join(format!("旧图库-wallpaper.db{suffix}")));
    }
    let owner = acl("inspect", &path)["owner"].clone();
    let database = Database::open(&path).unwrap();
    assert_eq!(
        database.setting("legacy").unwrap().as_deref(),
        Some("FAKE-LEGACY-SECRET")
    );
    for suffix in ["", "-wal", "-shm"] {
        private(&scratch.path().join(format!("旧图库-wallpaper.db{suffix}")));
    }
    assert_eq!(acl("inspect", &path)["owner"], owner);
    assert_eq!(acl("inspect", scratch.path())["sddl"], before["sddl"]);
}

#[test]
fn a_legacy_cold_journal_is_protected_even_when_sqlite_only_probes_it_read_only() {
    let scratch = tempfile::tempdir().unwrap();
    acl("share", scratch.path());
    let path = scratch.path().join("wallpaper.db");
    {
        let database = Database::open(&path).unwrap();
        database.set_setting("legacy", "FAKE-SECRET").unwrap();
    }
    share_file(&path);
    let journal = scratch.path().join("wallpaper.db-journal");
    // A zero first byte makes this a cold journal. It must not be replayed,
    // but its remaining bytes still require privacy before the probe returns.
    let contents = [vec![0; 512], b"FAKE-LEGACY-JOURNAL-SECRET".to_vec()].concat();
    fs::write(&journal, &contents).unwrap();
    assert_eq!(acl("inspect", &journal)["outsider"], "granted=1;error=0");
    let database = Database::open_read_only(&path).unwrap();
    assert_eq!(
        database.setting("legacy").unwrap().as_deref(),
        Some("FAKE-SECRET")
    );
    private(&path);
    private(&journal);
    assert_eq!(fs::read(&journal).unwrap(), contents);
}

#[test]
fn sqlite_private_creation_covers_live_sidecars_recreation_and_snapshot_without_parent_changes() {
    let scratch = tempfile::tempdir().unwrap();
    let before = acl("share", scratch.path());
    let path = scratch.path().join("wallpaper.db");
    for round in 0..2 {
        let db = Database::open(&path).unwrap();
        db.set_setting("private.fake", &format!("FAKE-SECRET-{round}"))
            .unwrap();
        for suffix in ["", "-wal", "-shm"] {
            private(&scratch.path().join(format!("wallpaper.db{suffix}")));
        }
        let snapshot = scratch.path().join(format!("snapshot-{round}.db"));
        db.export_backup(&snapshot, true).unwrap();
        private(&snapshot);
        let rollback = rusqlite::Connection::open(&snapshot).unwrap();
        rollback
            .pragma_update(None, "journal_mode", "DELETE")
            .unwrap();
        rollback.execute_batch("BEGIN IMMEDIATE; UPDATE settings SET value='FAKE-JOURNAL' WHERE key='private.fake';").unwrap();
        private(&scratch.path().join(format!("snapshot-{round}.db-journal")));
        rollback.execute_batch("ROLLBACK").unwrap();
        drop(rollback);
        assert_eq!(acl("inspect", scratch.path())["sddl"], before["sddl"]);
        // Drop deletes WAL/SHM; the second open must recreate them privately.
        drop(db);
        assert!(!scratch.path().join("wallpaper.db-wal").exists());
    }
    let db = Database::open(&path).unwrap();
    assert_eq!(
        db.setting("private.fake").unwrap().as_deref(),
        Some("FAKE-SECRET-1")
    );
}

#[test]
fn private_leaf_hardlinks_are_rejected_before_external_acl_or_database_mutation() {
    let scratch = tempfile::tempdir().unwrap();
    acl("share", scratch.path());
    let source = scratch.path().join("outside.db");
    fs::write(&source, "FAKE-OUTSIDE").unwrap();
    let before = acl("inspect", &source);
    let alias = scratch.path().join("wallpaper.db");
    fs::hard_link(&source, &alias).unwrap();
    assert!(protect_private_file(&alias, false).is_err());
    assert!(Database::open(&alias).is_err());
    assert_eq!(acl("inspect", &source)["sddl"], before["sddl"]);
    assert_eq!(fs::read_to_string(&source).unwrap(), "FAKE-OUTSIDE");
    // Failed VFS validation must close its handle, permitting immediate cleanup.
    fs::remove_file(alias).unwrap();
    fs::rename(&source, scratch.path().join("moved-outside.db")).unwrap();
}

#[test]
fn a_leaf_reparse_point_is_rejected_without_changing_its_target() {
    let scratch = tempfile::tempdir().unwrap();
    acl("share", scratch.path());
    let outside = scratch.path().join("outside");
    fs::create_dir(&outside).unwrap();
    let sentinel = outside.join("sentinel.txt");
    fs::write(&sentinel, "FAKE-OUTSIDE").unwrap();
    let before = acl("inspect", &outside);
    let alias = scratch.path().join("wallpaper.db");
    acl_op("junction", &alias, Some(&outside));
    assert!(Database::open(&alias).is_err());
    assert_eq!(acl("inspect", &outside)["sddl"], before["sddl"]);
    assert_eq!(fs::read_to_string(&sentinel).unwrap(), "FAKE-OUTSIDE");
    fs::remove_dir(alias).unwrap();
}

#[test]
fn private_directory_creation_and_inheritance_preserve_generic_parent_and_owner() {
    let scratch = tempfile::tempdir().unwrap();
    let before = acl("share", scratch.path());
    ensure_private_directory(scratch.path(), false).unwrap();
    let path = scratch.path().join("nested/permissions");
    ensure_private_directory(&path, true).unwrap();
    private(&path);
    private(path.parent().unwrap());
    assert_eq!(acl("inspect", scratch.path())["sddl"], before["sddl"]);
    // An old file in the shared root must be repaired, preserving its owner.
    let file = scratch.path().join("session.json");
    fs::write(&file, "FAKE-SESSION").unwrap();
    assert_eq!(acl("inspect", &file)["outsider"], "granted=1;error=0");
    let owner = acl("inspect", &file)["owner"].clone();
    protect_private_file(&file, false).unwrap();
    private(&file);
    assert_eq!(acl("inspect", &file)["owner"], owner);
}
