use serde_json::{Value, json};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
};

type Key = (PathBuf, String);
static JOBS: OnceLock<Mutex<HashMap<Key, Arc<Job>>>> = OnceLock::new();
fn jobs() -> &'static Mutex<HashMap<Key, Arc<Job>>> {
    JOBS.get_or_init(Default::default)
}

pub struct Job {
    pub cancelled: Arc<AtomicBool>,
    state: Mutex<Value>,
}

impl Job {
    #[cfg(test)]
    pub fn for_test(_label: PathBuf) -> Self {
        Self {
            cancelled: Arc::new(AtomicBool::new(false)),
            state: Mutex::new(json!({"stage":"preparing","fraction":null})),
        }
    }
    #[cfg(test)]
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }
    pub fn check(&self) -> Result<(), String> {
        if self.cancelled.load(Ordering::Relaxed) {
            Err("Image enhancement cancelled".into())
        } else {
            Ok(())
        }
    }
    pub fn progress(&self, stage: &str, fraction: Option<f64>) {
        *self.state.lock().unwrap_or_else(|e| e.into_inner()) =
            json!({"stage":stage,"fraction":fraction});
    }
}

pub struct Ticket {
    key: Key,
    pub job: Arc<Job>,
}
impl Ticket {
    pub fn begin(root: &Path, plugin: &str) -> Result<Self, String> {
        let key = (
            std::fs::canonicalize(root).map_err(|_| "Enhancement data root is unavailable")?,
            plugin.into(),
        );
        let mut active = jobs().lock().map_err(|_| "Enhancement job lock failed")?;
        if active.contains_key(&key) {
            return Err("An enhancement task is already running for this plugin".into());
        }
        if active.len() >= 16 {
            return Err("Too many enhancement tasks".into());
        }
        let job = Arc::new(Job {
            cancelled: Arc::new(AtomicBool::new(false)),
            state: Mutex::new(json!({"stage":"preparing","fraction":null})),
        });
        active.insert(key.clone(), job.clone());
        Ok(Self { key, job })
    }
}
impl Drop for Ticket {
    fn drop(&mut self) {
        if let Ok(mut active) = jobs().lock() {
            active.remove(&self.key);
        }
    }
}

pub fn status(root: &Path, plugin: &str, cancel: bool) -> Value {
    let active = jobs().lock().unwrap_or_else(|e| e.into_inner());
    if let Some(job) = active.get(&(
        std::fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf()),
        plugin.into(),
    )) {
        if cancel {
            job.cancelled.store(true, Ordering::Relaxed);
        }
        return job.state.lock().unwrap_or_else(|e| e.into_inner()).clone();
    }
    Value::Null
}
