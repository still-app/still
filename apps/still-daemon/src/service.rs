use std::collections::{BTreeMap, HashMap};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use chrono::Utc;
use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;
use wallpaper_core::automation::{AutomationPolicy, PolicyAdaptation};
use wallpaper_core::root_lease::{DEFAULT_LEASE_TIMEOUT, LeaseMode, RootLease};
use wallpaper_core::{HistoryEvent, Placement, PortablePaths};
#[cfg(windows)]
use wallpaper_platform::windows_native::NativeWindowsDesktop;
use wallpaper_platform::{DisplayInfo, DriverClient, DriverSelection, DriverSession};
use wallpaper_storage::{
    AutomationDocument, Database, RuleEvent, load_existing_automation, plan_rules_in_database,
};

const BUILTIN_IMAGE_FIT_PLUGIN_ID: &str = "org.wallpaper.processor.image-fit";
const DEFAULT_IMAGE_FIT_OPTION_ID: &str = "blur";
const IMAGE_PROCESSING_PREFS_KEY: &str = "image_processing.preferences";
#[cfg(windows)]
const BUNDLED_WINDOWS_DRIVER_ID: &str = "org.still.platform.windows";

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct ImageProcessingPrefs {
    disabled: Vec<String>,
    activated: Vec<String>,
    selection: HashMap<String, String>,
}

impl ImageProcessingPrefs {
    fn is_enabled(&self, plugin_id: &str) -> bool {
        !self.disabled.iter().any(|id| id == plugin_id)
            && (plugin_id == BUILTIN_IMAGE_FIT_PLUGIN_ID
                || self.activated.iter().any(|id| id == plugin_id))
    }
}

fn load_image_processing_prefs(database: &Database) -> ImageProcessingPrefs {
    let raw = database
        .setting(IMAGE_PROCESSING_PREFS_KEY)
        .ok()
        .flatten()
        .unwrap_or_default();
    if raw.is_empty() {
        ImageProcessingPrefs::default()
    } else {
        serde_json::from_str(&raw).unwrap_or_default()
    }
}

fn parse_processor_choice(key: &str) -> Option<(String, String)> {
    let (plugin_id, option_id) = key.split_once("::")?;
    if plugin_id.is_empty() || option_id.is_empty() {
        return None;
    }
    Some((plugin_id.to_owned(), option_id.to_owned()))
}

fn resolve_render_choice(
    prefs: &ImageProcessingPrefs,
    adaptation: Option<&PolicyAdaptation>,
    display_id: Option<&str>,
) -> Option<(String, String)> {
    match adaptation? {
        PolicyAdaptation::Processor {
            plugin_id,
            option_id,
        } => (!prefs.disabled.iter().any(|id| id == plugin_id))
            .then(|| (plugin_id.clone(), option_id.clone())),
        PolicyAdaptation::DisplayDefault => {
            if let Some(key) = display_id
                .and_then(|id| prefs.selection.get(id))
                .or_else(|| prefs.selection.get("*"))
                && let Some((plugin_id, option_id)) = parse_processor_choice(key)
                && prefs.is_enabled(&plugin_id)
            {
                return Some((plugin_id, option_id));
            }
            prefs.is_enabled(BUILTIN_IMAGE_FIT_PLUGIN_ID).then(|| {
                (
                    BUILTIN_IMAGE_FIT_PLUGIN_ID.to_owned(),
                    DEFAULT_IMAGE_FIT_OPTION_ID.to_owned(),
                )
            })
        }
    }
}

fn resolve_default_policy(automation: Option<&AutomationDocument>) -> Option<&AutomationPolicy> {
    let document = automation?;
    let active: Vec<&AutomationPolicy> = document
        .config
        .rules
        .iter()
        .filter(|policy| policy.rule.deleted_at.is_none())
        .collect();
    document
        .config
        .default_policy_id
        .and_then(|id| active.iter().copied().find(|policy| policy.rule.id == id))
        .or_else(|| active.first().copied())
}

enum DesktopBackend {
    #[cfg(windows)]
    NativeWindows,
    Driver(Box<DriverSession>),
}

impl DesktopBackend {
    fn open(paths: &PortablePaths) -> Result<Self, String> {
        let client = DriverClient::discover(paths).map_err(|error| error.to_string())?;
        match client.selection().map_err(|error| error.to_string())? {
            DriverSelection::Disabled => Err("Platform drivers are disabled".to_owned()),
            #[cfg(windows)]
            DriverSelection::Automatic => Ok(Self::NativeWindows),
            #[cfg(windows)]
            DriverSelection::Manual(ref id) if id == BUNDLED_WINDOWS_DRIVER_ID => {
                Ok(Self::NativeWindows)
            }
            _ => client
                .active()
                .map(|session| Self::Driver(Box::new(session)))
                .map_err(|error| error.to_string()),
        }
    }

    fn display_info(&self) -> (Vec<DisplayInfo>, bool) {
        match self {
            #[cfg(windows)]
            Self::NativeWindows => match NativeWindowsDesktop::list_displays() {
                Ok(displays) => (displays, true),
                Err(_) => (Vec::new(), false),
            },
            Self::Driver(session) => (
                session.list_displays().unwrap_or_default(),
                session.capabilities().is_ok_and(|caps| caps.per_display),
            ),
        }
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    fn current_desktop_wallpapers(&self) -> Option<BTreeMap<String, String>> {
        match self {
            #[cfg(windows)]
            Self::NativeWindows => NativeWindowsDesktop::current_desktop_wallpapers().ok(),
            Self::Driver(session) => session.current_desktop_wallpapers().ok(),
        }
    }

    fn set_desktop(
        &self,
        image: &Path,
        placement: Placement,
        target: Option<&str>,
    ) -> Result<(), String> {
        match self {
            #[cfg(windows)]
            Self::NativeWindows => NativeWindowsDesktop::set_desktop(image, placement, target)
                .map(|_| ())
                .map_err(|error| error.to_string()),
            Self::Driver(session) => session
                .set_desktop(image, placement, target)
                .map(|_| ())
                .map_err(|error| error.to_string()),
        }
    }
}

#[cfg_attr(not(windows), allow(dead_code))]
#[derive(Debug, Clone)]
pub struct TrayMenuPrefs {
    pub show_current_wallpaper: bool,
    pub show_next_wallpaper: bool,
    pub show_playback: bool,
    pub show_favorite: bool,
    pub item_order: Vec<String>,
}

impl Default for TrayMenuPrefs {
    fn default() -> Self {
        Self {
            show_current_wallpaper: true,
            show_next_wallpaper: true,
            show_playback: true,
            show_favorite: true,
            item_order: vec![
                "currentWallpaper".to_owned(),
                "nextWallpaper".to_owned(),
                "playback".to_owned(),
                "favorite".to_owned(),
            ],
        }
    }
}

#[cfg_attr(not(windows), allow(dead_code))]
pub fn load_tray_menu_prefs(paths: &PortablePaths) -> TrayMenuPrefs {
    let mut prefs = TrayMenuPrefs::default();
    let settings_path = paths.layout.config.join("settings.json");
    let Ok(raw) = fs::read_to_string(settings_path) else {
        return prefs;
    };
    let Ok(value) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return prefs;
    };
    let Some(menu) = value
        .get("data")
        .and_then(|v| v.get("trayMenu"))
        .or_else(|| value.get("trayMenu"))
        .and_then(|v| v.as_object())
    else {
        return prefs;
    };
    if let Some(b) = menu.get("showCurrentWallpaper").and_then(|v| v.as_bool()) {
        prefs.show_current_wallpaper = b;
    }
    if let Some(b) = menu.get("showNextWallpaper").and_then(|v| v.as_bool()) {
        prefs.show_next_wallpaper = b;
    }
    if let Some(b) = menu.get("showPlayback").and_then(|v| v.as_bool()) {
        prefs.show_playback = b;
    }
    if let Some(b) = menu.get("showFavorite").and_then(|v| v.as_bool()) {
        prefs.show_favorite = b;
    }
    if let Some(order) = menu.get("itemOrder").and_then(|v| v.as_array()) {
        let mut parsed = Vec::new();
        for entry in order {
            if let Some(key) = entry.as_str()
                && matches!(
                    key,
                    "currentWallpaper" | "nextWallpaper" | "playback" | "favorite"
                )
                && !parsed.iter().any(|existing: &String| existing == key)
            {
                parsed.push(key.to_owned());
            }
        }
        for key in ["currentWallpaper", "nextWallpaper", "playback", "favorite"] {
            if !parsed.iter().any(|existing| existing == key) {
                parsed.push(key.to_owned());
            }
        }
        prefs.item_order = parsed;
    }
    prefs
}

pub(crate) fn log_daemon_error(paths: &PortablePaths, context: &str, detail: &str) {
    let _ = fs::create_dir_all(&paths.logs);
    let path = paths.logs.join("still-daemon.log");
    let Ok(mut file) = OpenOptions::new().create(true).append(true).open(path) else {
        return;
    };
    let line = json!({
        "time": Utc::now().to_rfc3339(),
        "level": "error",
        "context": context,
        "detail": detail,
    });
    let _ = writeln!(file, "{line}");
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TickOutcome {
    pub applied: usize,
    pub next_check_seconds: u64,
    pub enabled: bool,
    pub current_title: Option<String>,
    pub current_favorited: bool,
    pub has_current_asset: bool,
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

    #[cfg(test)]
    pub fn status_summary(&self) -> (bool, Option<String>) {
        let (enabled, title, _) = self.tray_summary();
        (enabled, title)
    }

    #[cfg(test)]
    pub fn tray_summary(&self) -> (bool, Option<String>, bool) {
        let (enabled, title, favorited, _) = self.tray_summary_with_asset();
        (enabled, title, favorited)
    }

    #[cfg(any(windows, test))]
    pub fn tray_summary_with_asset(&self) -> (bool, Option<String>, bool, bool) {
        let Ok((_lease, database)) = self.enter_database() else {
            return (false, None, false, false);
        };
        read_tray_summary(&database, &self.paths)
    }

    #[cfg(any(windows, test))]
    pub fn try_tray_summary_with_asset(&self) -> Option<(bool, Option<String>, bool, bool)> {
        let (_lease, database) = self.enter_database().ok()?;
        Some(read_tray_summary(&database, &self.paths))
    }

    pub fn run_event(&self, event: RuleEvent, force_default: bool) -> Result<TickOutcome, String> {
        let (_lease, database) = self.enter_database()?;
        let automation = if force_default {
            Some(
                database
                    .load_automation(&self.paths.automation, Default::default())
                    .map_err(|error| error.to_string())?,
            )
        } else {
            load_existing_automation(&database, &self.paths)?
        };

        let force_rule_id = if force_default {
            resolve_default_policy(automation.as_ref()).map(|policy| policy.rule.id)
        } else {
            None
        };

        let should_plan = force_default
            || automation
                .as_ref()
                .is_some_and(|document| document.config.enabled);
        let backend = if should_plan {
            match DesktopBackend::open(&self.paths) {
                Ok(backend) => Some(backend),
                Err(error) => {
                    log_daemon_error(&self.paths, "driver_discover", &error);
                    None
                }
            }
        } else {
            None
        };
        if should_plan && backend.is_none() {
            let (latest_enabled, title, favorited, has_current_asset) =
                read_tray_summary(&database, &self.paths);
            return Ok(TickOutcome {
                applied: 0,
                next_check_seconds: 60,
                enabled: latest_enabled,
                current_title: title,
                current_favorited: favorited,
                has_current_asset,
            });
        }
        let (displays, supports_per_display) = backend
            .as_ref()
            .map(DesktopBackend::display_info)
            .unwrap_or_default();
        let display_ids: Vec<String> = displays.iter().map(|display| display.id.clone()).collect();

        let now = chrono::Local::now().to_rfc3339();
        let plan = if force_default && force_rule_id.is_none() {
            wallpaper_storage::RulePlanBatch {
                actions: Vec::new(),
                next_check_seconds: 3600,
                decisions: Vec::new(),
            }
        } else {
            plan_rules_in_database(
                &database,
                automation.as_ref().map(|document| &document.config),
                event,
                &now,
                &display_ids,
                force_rule_id,
            )?
        };

        let mut applied = 0usize;
        if !plan.actions.is_empty() {
            let prefs = load_image_processing_prefs(&database);
            let mut rendered_cache: HashMap<(PathBuf, String, String, u32, u32), PathBuf> =
                HashMap::new();
            let has_backend = backend.is_some();

            for action in &plan.actions {
                let image = Path::new(&action.image_path);
                let targets: Vec<Option<&str>> =
                    if has_backend && supports_per_display && !action.display_ids.is_empty() {
                        action
                            .display_ids
                            .iter()
                            .map(|id| Some(id.as_str()))
                            .collect()
                    } else {
                        vec![None]
                    };

                for target in targets {
                    let (effective_path, effective_placement) = prepare_render_for_target(
                        &self.paths,
                        image,
                        action.placement,
                        action.adaptation.as_ref(),
                        &prefs,
                        &displays,
                        target,
                        &mut rendered_cache,
                    );
                    let result = match backend.as_ref() {
                        Some(backend) => {
                            backend.set_desktop(&effective_path, effective_placement, target)
                        }
                        None => Err("No active platform driver is available".to_owned()),
                    };
                    let succeeded = result.is_ok();
                    let error_code = result
                        .err()
                        .map(|error| error.chars().take(1000).collect::<String>());
                    if let Some(err) = error_code.as_deref() {
                        log_daemon_error(&self.paths, "set_desktop", err);
                    }
                    if succeeded {
                        applied += 1;
                    }
                    let rule_id = (action.rule_id != Uuid::nil()).then_some(action.rule_id);
                    if let Err(err) = database.record_history(&HistoryEvent {
                        id: Uuid::new_v4(),
                        asset_id: action.asset_id,
                        display_id: target.map(str::to_owned),
                        rule_id,
                        applied_at: Utc::now(),
                        succeeded,
                        error_code,
                    }) {
                        log_daemon_error(&self.paths, "record_history", &err.to_string());
                    }
                }
            }
        }

        let (latest_enabled, title, favorited, has_current_asset) =
            read_tray_summary(&database, &self.paths);
        Ok(TickOutcome {
            applied,
            next_check_seconds: plan.next_check_seconds.clamp(1, 3600),
            enabled: latest_enabled,
            current_title: title,
            current_favorited: favorited,
            has_current_asset,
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
        let (_, title, _, _) = read_tray_summary(&database, &self.paths);
        Ok((next_enabled, title))
    }

    #[cfg(test)]
    pub fn toggle_favorite_current(&self) -> Result<bool, String> {
        let (_, _, next, _) = self.toggle_favorite_summary()?;
        Ok(next)
    }

    #[cfg(any(windows, test))]
    pub fn toggle_favorite_summary(&self) -> Result<(bool, Option<String>, bool, bool), String> {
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
        Ok(read_tray_summary(&database, &self.paths))
    }
}

fn read_tray_summary(
    database: &Database,
    paths: &PortablePaths,
) -> (bool, Option<String>, bool, bool) {
    let enabled = load_existing_automation(database, paths)
        .ok()
        .flatten()
        .is_some_and(|document| document.config.enabled);
    let current = database.history(10).ok().and_then(|events| {
        events
            .into_iter()
            .find(|event| event.succeeded)
            .map(|event| event.asset_id)
    });
    let title = current
        .and_then(|asset_id| database.asset(asset_id).ok().flatten())
        .and_then(|asset| asset.title);
    let favorited = current.is_some_and(|asset_id| {
        database.favorites().ok().is_some_and(|favs| {
            favs.iter()
                .any(|fav| fav.asset_id == asset_id && fav.deleted_at.is_none())
        })
    });
    (enabled, title, favorited, current.is_some())
}

#[allow(clippy::too_many_arguments)]
fn prepare_render_for_target(
    paths: &PortablePaths,
    image: &Path,
    placement: Placement,
    adaptation: Option<&PolicyAdaptation>,
    prefs: &ImageProcessingPrefs,
    displays: &[DisplayInfo],
    target: Option<&str>,
    cache: &mut HashMap<(PathBuf, String, String, u32, u32), PathBuf>,
) -> (PathBuf, Placement) {
    let display = match target {
        Some(id) => displays.iter().find(|d| d.id == id),
        None => displays
            .iter()
            .find(|d| d.is_primary)
            .or_else(|| displays.first()),
    };
    let effective_display_id = target.or_else(|| display.map(|d| d.id.as_str()));
    let Some((plugin_id, option_id)) =
        resolve_render_choice(prefs, adaptation, effective_display_id)
    else {
        return (image.to_path_buf(), placement);
    };
    let Some((width, height)) = display.and_then(|d| Some((d.width?, d.height?))) else {
        return (image.to_path_buf(), placement);
    };
    if width == 0 || height == 0 {
        return (image.to_path_buf(), placement);
    }
    let cache_key = (
        image.to_path_buf(),
        plugin_id.clone(),
        option_id.clone(),
        width,
        height,
    );
    if let Some(cached) = cache.get(&cache_key) {
        return (cached.clone(), Placement::Fill);
    }
    match wallpaper_imaging::image_processing::render(
        paths.root.clone(),
        plugin_id,
        option_id,
        image.to_path_buf(),
        width,
        height,
        None,
    ) {
        Ok(value) => {
            if let Some(rendered_path) = value.get("path").and_then(|v| v.as_str()) {
                let path = PathBuf::from(rendered_path);
                cache.insert(cache_key, path.clone());
                (path, Placement::Fill)
            } else {
                log_daemon_error(paths, "image_processing", "Missing path in render result");
                (image.to_path_buf(), placement)
            }
        }
        Err(error) => {
            log_daemon_error(paths, "image_processing", &error);
            (image.to_path_buf(), placement)
        }
    }
}

#[cfg(any(windows, test))]
fn current_active_asset_id(
    database: &Database,
    paths: &PortablePaths,
) -> Result<Option<Uuid>, String> {
    if let Some(latest) = database
        .history(20)
        .map_err(|error| error.to_string())?
        .into_iter()
        .find(|event| event.succeeded)
    {
        return Ok(Some(latest.asset_id));
    }

    if let Ok(backend) = DesktopBackend::open(paths)
        && let Some(bindings) = backend.current_desktop_wallpapers()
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

    Ok(None)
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
        assert!(service.tray_summary().2);
        assert!(!service.toggle_favorite_current().unwrap());
        assert!(!service.tray_summary().2);
    }

    #[test]
    fn load_tray_menu_prefs_reads_nested_data_section() {
        let dir = tempfile::tempdir().unwrap();
        let paths = PortablePaths::from_root(dir.path());
        paths.ensure_layout().unwrap();
        let settings = json!({
            "schemaVersion": 1,
            "data": {
                "trayMenu": {
                    "showCurrentWallpaper": false,
                    "showFavorite": false,
                    "itemOrder": ["playback", "nextWallpaper", "favorite", "currentWallpaper"]
                }
            }
        });
        std::fs::write(
            paths.layout.config.join("settings.json"),
            serde_json::to_vec(&settings).unwrap(),
        )
        .unwrap();

        let prefs = load_tray_menu_prefs(&paths);
        assert!(!prefs.show_current_wallpaper);
        assert!(prefs.show_next_wallpaper);
        assert!(prefs.show_playback);
        assert!(!prefs.show_favorite);
        assert_eq!(
            prefs.item_order,
            vec!["playback", "nextWallpaper", "favorite", "currentWallpaper"]
        );
    }

    #[test]
    fn resolve_render_choice_honors_display_default_processor_and_disabled() {
        let mut prefs = ImageProcessingPrefs::default();
        assert_eq!(
            resolve_render_choice(
                &prefs,
                Some(&PolicyAdaptation::DisplayDefault),
                Some("disp-1")
            ),
            Some((
                BUILTIN_IMAGE_FIT_PLUGIN_ID.to_owned(),
                DEFAULT_IMAGE_FIT_OPTION_ID.to_owned()
            ))
        );
        assert_eq!(resolve_render_choice(&prefs, None, Some("disp-1")), None);

        prefs
            .selection
            .insert("*".into(), format!("{BUILTIN_IMAGE_FIT_PLUGIN_ID}::fit"));
        prefs.selection.insert(
            "disp-2".into(),
            format!("{BUILTIN_IMAGE_FIT_PLUGIN_ID}::stretch"),
        );
        assert_eq!(
            resolve_render_choice(
                &prefs,
                Some(&PolicyAdaptation::DisplayDefault),
                Some("disp-1")
            ),
            Some((BUILTIN_IMAGE_FIT_PLUGIN_ID.to_owned(), "fit".to_owned()))
        );
        assert_eq!(
            resolve_render_choice(
                &prefs,
                Some(&PolicyAdaptation::DisplayDefault),
                Some("disp-2")
            ),
            Some((BUILTIN_IMAGE_FIT_PLUGIN_ID.to_owned(), "stretch".to_owned()))
        );

        assert_eq!(
            resolve_render_choice(
                &prefs,
                Some(&PolicyAdaptation::Processor {
                    plugin_id: BUILTIN_IMAGE_FIT_PLUGIN_ID.into(),
                    option_id: "original".into(),
                }),
                Some("disp-2"),
            ),
            Some((
                BUILTIN_IMAGE_FIT_PLUGIN_ID.to_owned(),
                "original".to_owned()
            ))
        );

        prefs.disabled.push(BUILTIN_IMAGE_FIT_PLUGIN_ID.into());
        assert_eq!(
            resolve_render_choice(
                &prefs,
                Some(&PolicyAdaptation::DisplayDefault),
                Some("disp-2")
            ),
            None
        );
    }
}
