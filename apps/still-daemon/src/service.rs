use std::path::Path;

use chrono::Utc;
use uuid::Uuid;
use wallpaper_core::root_lease::{DEFAULT_LEASE_TIMEOUT, LeaseMode, RootLease};
use wallpaper_core::{HistoryEvent, PortablePaths};
use wallpaper_platform::DriverClient;
use wallpaper_storage::{Database, RuleEvent, load_existing_automation, plan_rules_in_database};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TickOutcome {
    pub applied: usize,
    pub next_check_seconds: u64,
    pub enabled: bool,
    pub current_title: Option<String>,
}

pub struct DaemonService {
    paths: PortablePaths,
}

impl DaemonService {
    pub fn new(paths: PortablePaths) -> Self {
        Self { paths }
    }

    #[cfg(windows)]
    pub fn paths(&self) -> &PortablePaths {
        &self.paths
    }

    fn enter_database(&self) -> Result<(RootLease, Database), String> {
        let lease = RootLease::acquire(&self.paths.root, LeaseMode::Shared, DEFAULT_LEASE_TIMEOUT)
            .map_err(|error| error.to_string())?;
        self.paths
            .ensure_layout()
            .map_err(|error| error.to_string())?;
        let database = Database::open(&self.paths.database).map_err(|error| error.to_string())?;
        database
            .bind_portable_root(&self.paths.root)
            .map_err(|error| error.to_string())?;
        Ok((lease, database))
    }

    #[cfg(any(windows, test))]
    pub fn status_summary(&self) -> (bool, Option<String>) {
        let Ok((_lease, database)) = self.enter_database() else {
            return (false, None);
        };
        read_status_summary(&database, &self.paths)
    }

    pub fn run_event(&self, event: RuleEvent, force_default: bool) -> Result<TickOutcome, String> {
        let (_lease, database) = self.enter_database()?;
        let automation = load_existing_automation(&database, &self.paths)?;
        let enabled = automation
            .as_ref()
            .is_some_and(|document| document.config.enabled);

        let force_rule_id = if force_default {
            let Some(rule_id) = automation
                .as_ref()
                .and_then(|document| document.config.default_policy_id)
            else {
                let (_, title) = read_status_summary(&database, &self.paths);
                return Ok(TickOutcome {
                    applied: 0,
                    next_check_seconds: 3600,
                    enabled,
                    current_title: title,
                });
            };
            Some(rule_id)
        } else {
            None
        };

        let driver_session = DriverClient::discover(&self.paths)
            .and_then(|client| client.active())
            .ok();
        let display_ids = driver_session
            .as_ref()
            .and_then(|session| session.list_displays().ok())
            .map(|displays| {
                displays
                    .into_iter()
                    .map(|display| display.id)
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();

        let now = chrono::Local::now().to_rfc3339();
        let plan = plan_rules_in_database(
            &database,
            automation.as_ref().map(|document| &document.config),
            event,
            &now,
            &display_ids,
            force_rule_id,
        )?;

        let mut applied = 0usize;
        if let Some(session) = driver_session.as_ref()
            && !plan.actions.is_empty()
        {
            let caps = session.capabilities().ok();
            let supports_per_display = caps.as_ref().is_some_and(|c| c.per_display);

            for action in &plan.actions {
                let image = Path::new(&action.image_path);
                let targets: Vec<Option<&str>> =
                    if supports_per_display && !action.display_ids.is_empty() {
                        action
                            .display_ids
                            .iter()
                            .map(|id| Some(id.as_str()))
                            .collect()
                    } else {
                        vec![None]
                    };

                for target in targets {
                    let result = session.set_desktop(image, action.placement, target);
                    let succeeded = result.is_ok();
                    let error_code = result
                        .err()
                        .map(|error| error.to_string().chars().take(1000).collect());
                    if succeeded {
                        applied += 1;
                    }
                    let _ = database.record_history(&HistoryEvent {
                        id: Uuid::new_v4(),
                        asset_id: action.asset_id,
                        display_id: target.map(str::to_owned),
                        rule_id: Some(action.rule_id),
                        applied_at: Utc::now(),
                        succeeded,
                        error_code,
                    });
                }
            }
        }

        let (latest_enabled, title) = read_status_summary(&database, &self.paths);
        Ok(TickOutcome {
            applied,
            next_check_seconds: plan.next_check_seconds.clamp(1, 3600),
            enabled: latest_enabled,
            current_title: title,
        })
    }

    #[cfg(any(windows, test))]
    pub fn toggle_playback(&self) -> Result<(bool, Option<String>), String> {
        let (_lease, database) = self.enter_database()?;
        let document = database
            .load_automation(&self.paths.automation, Default::default())
            .map_err(|error| error.to_string())?;
        let next_enabled = !document.config.enabled;
        let mut next_config = document.config;
        next_config.enabled = next_enabled;
        database
            .save_automation(
                &self.paths.automation,
                next_config,
                Some(&document.revision),
            )
            .map_err(|error| error.to_string())?;
        let (_, title) = read_status_summary(&database, &self.paths);
        Ok((next_enabled, title))
    }

    #[cfg(any(windows, test))]
    pub fn toggle_favorite_current(&self) -> Result<bool, String> {
        let (_lease, database) = self.enter_database()?;
        let asset_id = current_active_asset_id(&database, &self.paths)?
            .ok_or_else(|| "No active wallpaper is recorded yet".to_string())?;
        let currently_favorited = database
            .favorites()
            .map_err(|error| error.to_string())?
            .into_iter()
            .any(|fav| fav.asset_id == asset_id && fav.deleted_at.is_none());
        let next = !currently_favorited;
        database
            .set_favorite(asset_id, next)
            .map_err(|error| error.to_string())?;
        Ok(next)
    }
}

fn read_status_summary(database: &Database, paths: &PortablePaths) -> (bool, Option<String>) {
    let enabled = load_existing_automation(database, paths)
        .ok()
        .flatten()
        .is_some_and(|document| document.config.enabled);
    let title = database
        .history(10)
        .ok()
        .and_then(|events| {
            events
                .into_iter()
                .find(|event| event.succeeded)
                .map(|event| event.asset_id)
        })
        .and_then(|asset_id| database.asset(asset_id).ok().flatten())
        .and_then(|asset| asset.title);
    (enabled, title)
}

#[cfg(any(windows, test))]
fn current_active_asset_id(
    database: &Database,
    paths: &PortablePaths,
) -> Result<Option<Uuid>, String> {
    if let Ok(client) = DriverClient::discover(paths)
        && let Ok(session) = client.active()
        && let Ok(bindings) = session.current_desktop_wallpapers()
    {
        for raw_path in bindings.values() {
            let path = Path::new(raw_path);
            let canonical = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
            if let Ok(Some(asset)) = database.asset_by_local_path(&canonical) {
                return Ok(Some(asset.id));
            }
            if let Ok(Some(asset)) = database.asset_by_local_path(path) {
                return Ok(Some(asset.id));
            }
        }
    }

    let fallback = database
        .history(10)
        .map_err(|error| error.to_string())?
        .into_iter()
        .find(|event| event.succeeded)
        .map(|event| event.asset_id);
    Ok(fallback)
}

#[cfg(test)]
mod tests {
    use super::*;
    use wallpaper_core::{Asset, AssetKind, ContentRating};

    fn fixture_asset(root: &Path, name: &str) -> Asset {
        let image = root.join(name);
        std::fs::write(&image, b"fixture-bytes").unwrap();
        Asset {
            id: Uuid::new_v4(),
            kind: AssetKind::Local,
            content_hash: Some("hash-1".into()),
            local_path: Some(image),
            source_plugin_id: None,
            source_item_id: None,
            source_page_url: None,
            title: Some("Alpine Dawn".into()),
            description: None,
            width: 1920,
            height: 1080,
            mime_type: Some("image/png".into()),
            tags: vec![],
            content_rating: ContentRating::Safe,
            attribution: None,
            metadata: Default::default(),
            created_at: Utc::now(),
            updated_at: Utc::now(),
            deleted_at: None,
            hidden_at: None,
        }
    }

    #[test]
    fn toggle_playback_and_favorite_persist_and_run_event_handles_paused_state() {
        let dir = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(dir.path());
        paths.ensure_layout().unwrap();
        let service = DaemonService::new(paths.clone());

        let (enabled, title) = service.status_summary();
        assert!(!enabled);
        assert!(title.is_none());

        let asset = fixture_asset(dir.path(), "alpine.png");
        let db = Database::open(&paths.database).unwrap();
        db.bind_portable_root(&paths.root).unwrap();
        db.upsert_asset(&asset).unwrap();
        db.record_history(&HistoryEvent {
            id: Uuid::new_v4(),
            asset_id: asset.id,
            display_id: Some("main".into()),
            rule_id: None,
            applied_at: Utc::now(),
            succeeded: true,
            error_code: None,
        })
        .unwrap();
        drop(db);

        let (enabled, title) = service.toggle_playback().unwrap();
        assert!(enabled);
        assert_eq!(title.as_deref(), Some("Alpine Dawn"));

        let (enabled_again, _) = service.toggle_playback().unwrap();
        assert!(!enabled_again);

        let paused_tick = service.run_event(RuleEvent::Timer, false).unwrap();
        assert_eq!(paused_tick.applied, 0);
        assert!(!paused_tick.enabled);
        assert_eq!(paused_tick.current_title.as_deref(), Some("Alpine Dawn"));

        assert!(service.toggle_favorite_current().unwrap());
        assert!(!service.toggle_favorite_current().unwrap());
    }
}
