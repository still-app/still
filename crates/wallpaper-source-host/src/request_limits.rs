use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use wallpaper_plugin_sdk::NetworkPolicy;

#[derive(Default)]
struct Usage {
    requests: VecDeque<Instant>,
    active: usize,
    not_before: Option<Instant>,
}

#[derive(Default)]
pub(crate) struct RequestLimits(Mutex<HashMap<String, Usage>>);

impl RequestLimits {
    pub(crate) fn shared() -> Arc<Self> {
        static LIMITS: OnceLock<Arc<RequestLimits>> = OnceLock::new();
        Arc::clone(LIMITS.get_or_init(Default::default))
    }

    pub(crate) fn acquire(
        self: &Arc<Self>,
        plugin_id: &str,
        policy: &NetworkPolicy,
    ) -> Result<RequestPermit, Duration> {
        let now = Instant::now();
        let mut guard = self.0.lock().expect("request limits poisoned");
        let usage = guard.entry(plugin_id.into()).or_default();
        if let Some(until) = usage.not_before.filter(|until| *until > now) {
            return Err(until.duration_since(now));
        }
        let window = Duration::from_secs(60);
        while usage
            .requests
            .front()
            .is_some_and(|at| now.duration_since(*at) >= window)
        {
            usage.requests.pop_front();
        }
        if policy.requests_per_minute > 0
            && usage.requests.len() >= usize::from(policy.requests_per_minute)
        {
            return Err(window.saturating_sub(now.duration_since(*usage.requests.front().unwrap())));
        }
        if usage.active >= usize::from(policy.max_concurrent_requests.max(1)) {
            return Err(Duration::from_secs(1));
        }
        if policy.requests_per_minute > 0 {
            usage.requests.push_back(now);
        }
        usage.active += 1;
        Ok(RequestPermit {
            limits: Arc::clone(self),
            plugin_id: plugin_id.into(),
        })
    }

    pub(crate) fn defer(&self, plugin_id: &str, delay: Duration) {
        if let Some(until) = Instant::now().checked_add(delay) {
            let mut guard = self.0.lock().expect("request limits poisoned");
            let usage = guard.entry(plugin_id.into()).or_default();
            usage.not_before = Some(usage.not_before.map_or(until, |old| old.max(until)));
        }
    }
}

pub(crate) struct RequestPermit {
    limits: Arc<RequestLimits>,
    plugin_id: String,
}

impl Drop for RequestPermit {
    fn drop(&mut self) {
        let mut guard = self.limits.0.lock().expect("request limits poisoned");
        if let Some(usage) = guard.get_mut(&self.plugin_id) {
            usage.active -= 1;
        }
    }
}
