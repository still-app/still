//! Long-lived maintenance leases survive individual FFI calls and worker
//! threads. Tokens are process-local capabilities bound to a canonical root.

use std::{
    collections::HashMap,
    path::Path,
    sync::{Arc, Mutex, OnceLock},
    time::Duration,
};

use serde_json::{Value, json};
use uuid::Uuid;
use wallpaper_core::root_lease::{DEFAULT_LEASE_TIMEOUT, LeaseMode, RootLease, canonical_root};

type Registry = HashMap<String, Arc<RootLease>>;
static LEASES: OnceLock<Mutex<Registry>> = OnceLock::new();

fn registry() -> &'static Mutex<Registry> {
    LEASES.get_or_init(Mutex::default)
}
fn error(value: impl std::fmt::Display) -> String {
    value.to_string()
}

fn reject_local_exclusive(root: &Path) -> Result<(), String> {
    let Ok(root) = canonical_root(root) else {
        return Ok(());
    };
    let leases = registry().lock().map_err(error)?;
    if leases
        .values()
        .any(|lease| lease.root() == root && lease.mode() == LeaseMode::Exclusive)
    {
        return Err(
            "Portable root is busy with maintenance; this request requires its lease_token".into(),
        );
    }
    Ok(())
}

pub(super) fn acquire(
    root: &Path,
    mode: LeaseMode,
    timeout_ms: Option<u64>,
    expected_epoch: Option<&str>,
) -> Result<Value, String> {
    reject_local_exclusive(root)?;
    let timeout = timeout_ms
        .map(|value| Duration::from_millis(value.min(10_000)))
        .unwrap_or(DEFAULT_LEASE_TIMEOUT);
    // Never hold the registry mutex while waiting on an OS lock.
    let lease = Arc::new(
        RootLease::acquire_with_epoch(root, mode, timeout, expected_epoch).map_err(error)?,
    );
    let token = Uuid::new_v4().to_string();
    registry()
        .lock()
        .map_err(error)?
        .insert(token.clone(), lease.clone());
    Ok(
        json!({"token":token,"mode":lease.mode(),"epoch":lease.epoch(),"previous_epoch":lease.previous_epoch()}),
    )
}

pub(super) fn enter(
    root: &Path,
    token: Option<&str>,
    existing_only: bool,
    required_mode: LeaseMode,
) -> Result<Option<Arc<RootLease>>, String> {
    if let Some(token) = token {
        let lease = registry()
            .lock()
            .map_err(error)?
            .get(token)
            .cloned()
            .ok_or_else(|| "Invalid or released root lease_token".to_string())?;
        if lease.root() != canonical_root(root).map_err(error)? {
            return Err("Root lease_token belongs to a different portable root".into());
        }
        if required_mode == LeaseMode::Exclusive && lease.mode() != LeaseMode::Exclusive {
            return Err("This operation requires an exclusive root lease_token; a shared token cannot perform maintenance".into());
        }
        lease.verify_identity().map_err(error)?;
        return Ok(Some(lease));
    }
    reject_local_exclusive(root)?;
    let lease = if existing_only {
        RootLease::acquire_existing(root, required_mode, DEFAULT_LEASE_TIMEOUT).map_err(error)?
    } else {
        Some(RootLease::acquire(root, required_mode, DEFAULT_LEASE_TIMEOUT).map_err(error)?)
    };
    Ok(lease.map(Arc::new))
}

pub(super) fn release(root: &Path, token: &str) -> Result<Value, String> {
    let root = canonical_root(root).map_err(error)?;
    let mut leases = registry().lock().map_err(error)?;
    let lease = leases
        .get(token)
        .ok_or_else(|| "Invalid or released root lease_token".to_string())?;
    if lease.root() != root {
        return Err("Root lease_token belongs to a different portable root".into());
    }
    // Removing the capability rejects future calls. In-flight calls retain an
    // Arc, so the OS handle closes only after their entire operation finishes.
    leases.remove(token);
    Ok(Value::Null)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn request(value: Value) -> Value {
        serde_json::from_str(&crate::response_json(&value.to_string())).unwrap()
    }

    #[test]
    fn maintenance_token_crosses_worker_threads_and_rejects_missing_wrong_or_released_tokens() {
        let root = tempfile::tempdir().unwrap();
        let other = tempfile::tempdir().unwrap();
        let acquired = request(json!({"operation":"acquire_root_lease","root":root.path()}));
        assert_eq!(acquired["ok"], true, "{acquired}");
        let token = acquired["value"]["token"].as_str().unwrap().to_owned();
        let start = Instant::now();
        let missing = request(json!({"operation":"ping","root":root.path()}));
        assert_eq!(missing["ok"], false);
        assert!(missing["error"].as_str().unwrap().contains("lease_token"));
        assert!(start.elapsed() < Duration::from_millis(500));
        let wrong = request(json!({"operation":"ping","root":other.path(),"lease_token":token}));
        assert_eq!(wrong["ok"], false);
        assert!(
            wrong["error"]
                .as_str()
                .unwrap()
                .contains("different portable root")
        );
        for index in 0..3 {
            let root = root.path().to_owned();
            let token = token.clone();
            let result = std::thread::spawn(move || request(json!({"operation":"set_setting","root":root,"lease_token":token,"key":"lease.worker","value":index.to_string()}))).join().unwrap();
            assert_eq!(result["ok"], true, "{result}");
        }
        let released = request(
            json!({"operation":"release_root_lease","root":root.path(),"lease_token":token}),
        );
        assert_eq!(released["ok"], true, "{released}");
        let stale = request(json!({"operation":"ping","root":root.path(),"lease_token":token}));
        assert_eq!(stale["ok"], false);
        assert_eq!(
            request(json!({"operation":"get_setting","root":root.path(),"key":"lease.worker"}))["value"],
            "2"
        );
    }

    #[test]
    fn shared_tokens_cannot_authorize_maintenance_and_expected_epochs_cannot_resume_stale_state() {
        let root = tempfile::tempdir().unwrap();
        let acquired = request(
            json!({"operation":"acquire_root_lease","root":root.path(),"mode":"shared","expected_epoch":"initial"}),
        );
        assert_eq!(acquired["ok"], true, "{acquired}");
        assert_eq!(acquired["value"]["mode"], "shared");
        assert_eq!(acquired["value"]["epoch"], "initial");
        assert_eq!(acquired["value"]["previous_epoch"], "initial");
        let token = acquired["value"]["token"].as_str().unwrap();
        let wrong_level = request(
            json!({"operation":"backup","command":"export_database","include_credentials":false,"root":root.path(),"lease_token":token}),
        );
        assert_eq!(wrong_level["ok"], false);
        assert!(wrong_level["error"].as_str().unwrap().contains("exclusive"));
        assert!(!root.path().join("wallpaper.db").exists());
        assert!(
            !root
                .path()
                .join(wallpaper_core::root_lease::ROOT_EPOCH_FILE)
                .exists()
        );
        assert_eq!(
            request(
                json!({"operation":"release_root_lease","root":root.path(),"lease_token":token})
            )["ok"],
            true
        );
        let own = request(
            json!({"operation":"acquire_root_lease","root":root.path(),"mode":"exclusive","expected_epoch":"initial"}),
        );
        assert_eq!(own["ok"], true, "{own}");
        assert_eq!(own["value"]["mode"], "exclusive");
        assert_eq!(own["value"]["previous_epoch"], "initial");
        let epoch = own["value"]["epoch"].as_str().unwrap();
        assert!(Uuid::parse_str(epoch).is_ok());
        let own_token = own["value"]["token"].as_str().unwrap();
        assert!(enter(root.path(), Some(own_token), false, LeaseMode::Exclusive).is_ok());
        assert_eq!(
            request(
                json!({"operation":"release_root_lease","root":root.path(),"lease_token":own_token})
            )["ok"],
            true
        );
        for mode in ["shared", "exclusive"] {
            let stale = request(
                json!({"operation":"acquire_root_lease","root":root.path(),"mode":mode,"expected_epoch":"initial"}),
            );
            assert_eq!(stale["ok"], false, "{stale}");
            assert!(stale["error"].as_str().unwrap().contains("epoch changed"));
            assert!(stale["value"].is_null());
        }
        let current = acquire(root.path(), LeaseMode::Shared, Some(10), Some(epoch)).unwrap();
        assert_eq!(current["epoch"], epoch);
        release(root.path(), current["token"].as_str().unwrap()).unwrap();
    }

    #[test]
    fn release_revokes_the_token_but_waits_for_in_flight_borrows_to_drop() {
        let root = tempfile::tempdir().unwrap();
        let acquired = acquire(root.path(), LeaseMode::Exclusive, Some(100), None).unwrap();
        let token = acquired["token"].as_str().unwrap();
        let in_flight = enter(root.path(), Some(token), false, LeaseMode::Shared).unwrap();
        release(root.path(), token).unwrap();
        assert!(enter(root.path(), Some(token), false, LeaseMode::Shared).is_err());
        assert!(
            RootLease::acquire(root.path(), LeaseMode::Shared, Duration::from_millis(20)).is_err()
        );
        drop(in_flight);
        // Parallel tests spawn subprocesses; allow brief FD_CLOEXEC fork/exec teardown before asserting lock release.
        RootLease::acquire(root.path(), LeaseMode::Shared, DEFAULT_LEASE_TIMEOUT).unwrap();
    }

    #[test]
    fn preview_of_an_existing_root_creates_only_the_empty_coordination_file() {
        let root = tempfile::tempdir().unwrap();
        let config =
            wallpaper_core::automation::AutomationConfig::migrate(vec![], Default::default());
        let preview = request(
            json!({"operation":"preview_automation","root":root.path(),"config":config,"event":"timer","now":"2030-01-01T00:00:00Z"}),
        );
        assert_eq!(preview["ok"], true, "{preview}");
        let entries = std::fs::read_dir(root.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect::<Vec<_>>();
        assert_eq!(
            entries,
            [std::ffi::OsString::from(
                wallpaper_core::root_lease::ROOT_LEASE_FILE
            )]
        );
        assert_eq!(
            std::fs::metadata(
                root.path()
                    .join(wallpaper_core::root_lease::ROOT_LEASE_FILE)
            )
            .unwrap()
            .len(),
            0
        );
    }
}
