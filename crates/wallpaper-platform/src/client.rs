use crate::{
    Result, invalid,
    manifest::{
        DisplayInfo, DriverCapabilities, DriverManifest, DriverOperation, is_link, regular,
        valid_id,
    },
    process,
    store::{self, Selection},
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};
use wallpaper_core::{Placement, PortablePaths, private_storage::ensure_private_directory};

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DriverRecord {
    pub id: String,
    pub directory: PathBuf,
    pub manifest: Option<DriverManifest>,
    pub fingerprint: Option<String>,
    pub authorized: bool,
    pub supported: bool,
    pub error: Option<String>,
}

pub struct DriverClient {
    paths: PortablePaths,
    bundled: BTreeMap<String, String>,
}

pub(crate) fn discover_catalog_path(exe: &Path) -> Option<PathBuf> {
    let dir = exe.parent().unwrap_or(Path::new("."));
    let candidates = [
        dir.join("data/flutter_assets/assets/bundled-drivers/catalog.json"),
        dir.join("../Frameworks/App.framework/Resources/flutter_assets/assets/bundled-drivers/catalog.json"),
    ];
    candidates.into_iter().find(|path| path.is_file())
}

impl DriverClient {
    pub fn discover(paths: &PortablePaths) -> Result<Self> {
        let exe = std::env::current_exe()?;
        let catalog = discover_catalog_path(&exe);
        Self::with_catalog(paths, catalog.as_deref())
    }
    /// Catalogs are application resources, never a profile receipt or ID prefix.
    /// Supplying one does not authorize its packages; stored user trust is also required.
    pub fn with_catalog(paths: &PortablePaths, catalog: Option<&Path>) -> Result<Self> {
        let mut bundled = BTreeMap::new();
        if let Some(path) = catalog {
            let value =
                store::read_json(path)?.ok_or_else(|| invalid("Invalid bundled driver catalog"))?;
            if value["schemaVersion"] != 1 {
                return Err(invalid("Unsupported bundled driver catalog"));
            }
            let entries = value["drivers"]
                .as_array()
                .ok_or_else(|| invalid("Missing bundled driver entries"))?;
            for entry in entries {
                let id = entry["id"]
                    .as_str()
                    .filter(|id| valid_id(id))
                    .ok_or_else(|| invalid("Invalid bundled driver ID"))?;
                let hash = entry["fingerprint"]
                    .as_str()
                    .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
                    .ok_or_else(|| invalid("Invalid bundled driver fingerprint"))?;
                bundled.insert(id.to_owned(), hash.to_owned());
            }
        }
        Ok(Self {
            paths: paths.clone(),
            bundled,
        })
    }
    fn manifest(&self, id: &str) -> Result<DriverManifest> {
        if !valid_id(id) {
            return Err(invalid("Driver ID must be a reverse-domain identifier"));
        }
        let manifest =
            DriverManifest::load(&self.paths.root.join("drivers").join(id).join("driver.json"))?;
        if manifest.id != id {
            return Err(invalid(
                "Installed driver directory and manifest ID disagree",
            ));
        }
        Ok(manifest)
    }
    pub fn installed(&self) -> Result<Vec<DriverRecord>> {
        let directory = self.paths.root.join("drivers");
        if !directory.exists() {
            return Ok(vec![]);
        }
        if is_link(&fs::symlink_metadata(&directory)?) {
            return Err(invalid("Driver directory cannot be a link"));
        }
        let trusted = store::trust(&self.paths.root)?;
        let mut records = vec![];
        for entry in fs::read_dir(directory)? {
            let path = entry?.path();
            let meta = fs::symlink_metadata(&path)?;
            if !meta.is_dir() || is_link(&meta) {
                continue;
            }
            let id = path
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let result = (|| -> Result<(DriverManifest, String)> {
                let manifest = self.manifest(&id)?;
                let hash = manifest.fingerprint()?;
                Ok((manifest, hash))
            })();
            records.push(match result {
                Ok((manifest, hash)) => DriverRecord {
                    id,
                    directory: path,
                    authorized: trusted.get(&manifest.id) == Some(&hash),
                    supported: manifest.supports_current_platform(),
                    manifest: Some(manifest),
                    fingerprint: Some(hash),
                    error: None,
                },
                Err(error) => DriverRecord {
                    id,
                    directory: path,
                    manifest: None,
                    fingerprint: None,
                    authorized: false,
                    supported: false,
                    error: Some(error.to_string()),
                },
            });
        }
        records.sort_by(|a, b| a.id.cmp(&b.id));
        Ok(records)
    }
    pub fn selection(&self) -> Result<store::Selection> {
        store::selection(&self.paths.root)
    }
    pub fn active(&self) -> Result<DriverSession> {
        match store::selection(&self.paths.root)? {
            Selection::Disabled => Err(invalid(
                "Platform drivers are disabled. Run `wallpaper driver select ID` or enable automatic selection.",
            )),
            Selection::Manual(id) => {
                let session = DriverSession {
                    root: self.paths.root.clone(),
                    manifest: self.manifest(&id)?,
                };
                session.capabilities()?;
                Ok(session)
            }
            Selection::Automatic => {
                let mut failures = vec![];
                for record in self.installed()? {
                    if !record.authorized
                        || !record.supported
                        || record.fingerprint.as_ref() != self.bundled.get(&record.id)
                    {
                        continue;
                    }
                    let session = DriverSession {
                        root: self.paths.root.clone(),
                        manifest: record.manifest.unwrap(),
                    };
                    match session.capabilities() {
                        Ok(caps)
                            if caps.desktop
                                || caps.lock_screen
                                || session.manifest.api_version == 1 =>
                        {
                            return Ok(session);
                        }
                        Ok(caps) => failures.push(
                            caps.limitation
                                .unwrap_or_else(|| "Driver reports no wallpaper support".into()),
                        ),
                        Err(error) => failures.push(error.to_string()),
                    }
                }
                Err(invalid(format!(
                    "No authorized bundled platform driver is available. Run `wallpaper driver list`; install/review/authorize a package and `wallpaper driver select ID`. {}",
                    failures.join("; ")
                )))
            }
        }
    }
    pub fn authorize(&self, id: &str, expected_fingerprint: &str) -> Result<()> {
        let manifest = self.manifest(id)?;
        let actual = manifest.fingerprint()?;
        if actual != expected_fingerprint {
            return Err(invalid(format!(
                "Driver fingerprint changed; review it again. Current fingerprint: {actual}"
            )));
        }
        let mut trusted = store::trust(&self.paths.root)?;
        trusted.insert(id.into(), actual);
        store::write_trust(&self.paths.root, &trusted)
    }
    pub fn revoke(&self, id: &str) -> Result<()> {
        let mut trusted = store::trust(&self.paths.root)?;
        trusted.remove(id);
        store::write_trust(&self.paths.root, &trusted)?;
        if store::selection(&self.paths.root)? == Selection::Manual(id.into()) {
            store::write_selection(&self.paths.root, &Selection::Disabled)?;
        }
        Ok(())
    }
    pub fn select(&self, id: &str) -> Result<()> {
        let session = DriverSession {
            root: self.paths.root.clone(),
            manifest: self.manifest(id)?,
        };
        session.authorize()?;
        store::write_selection(&self.paths.root, &Selection::Manual(id.into()))
    }
    pub fn automatic(&self) -> Result<()> {
        store::write_selection(&self.paths.root, &Selection::Automatic)
    }
    pub fn disable(&self) -> Result<()> {
        store::write_selection(&self.paths.root, &Selection::Disabled)
    }
    pub fn install(&self, source: &Path) -> Result<String> {
        let manifest = DriverManifest::load(&source.join("driver.json"))?;
        let hash = manifest.fingerprint()?;
        ensure_private_directory(&self.paths.temporary, true)?;
        let stage = self
            .paths
            .temporary
            .join(format!("driver-install-{}", uuid::Uuid::new_v4()));
        let rollback = self
            .paths
            .temporary
            .join(format!("driver-rollback-{}", uuid::Uuid::new_v4()));
        let drivers = self.paths.root.join("drivers");
        ensure_private_directory(&drivers, true)?;
        let target = drivers.join(&manifest.id);
        if let Ok(meta) = fs::symlink_metadata(&target)
            && (!meta.is_dir() || is_link(&meta))
        {
            return Err(invalid("Installed driver target must be a real directory"));
        }
        ensure_private_directory(&stage, true)?;
        let mut moved = false;
        let mut preserve = false;
        let result = (|| -> Result<String> {
            for (name, path, _) in manifest.package_files()? {
                let destination = stage.join(name);
                fs::create_dir_all(destination.parent().unwrap())?;
                fs::copy(path, destination)?;
            }
            let staged = DriverManifest::load(&stage.join("driver.json"))?;
            if staged.id != manifest.id || staged.fingerprint()? != hash {
                return Err(invalid("Driver changed while installing"));
            }
            if target.exists() {
                fs::rename(&target, &rollback)?;
                moved = true;
            }
            if let Err(error) = fs::rename(&stage, &target) {
                if moved && let Err(restore) = fs::rename(&rollback, &target) {
                    preserve = true;
                    return Err(invalid(format!(
                        "Installation failed ({error}); rollback failed ({restore}). Previous driver preserved at {}",
                        rollback.display()
                    )));
                }
                return Err(error.into());
            }
            Ok(manifest.id)
        })();
        let _ = fs::remove_dir_all(&stage);
        if !preserve {
            let _ = fs::remove_dir_all(&rollback);
        }
        result
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DesktopSnapshot {
    pub driver_identity: String,
    pub state: Value,
}

#[derive(Debug)]
pub struct DriverSession {
    root: PathBuf,
    pub manifest: DriverManifest,
}
impl DriverSession {
    fn authorize(&self) -> Result<String> {
        if !self.manifest.supports_current_platform() {
            return Err(invalid(
                "Driver does not support this operating system or process architecture",
            ));
        }
        let hash = self.manifest.fingerprint()?;
        if store::trust(&self.root)?.get(&self.manifest.id) != Some(&hash) {
            return Err(invalid(format!(
                "Driver {} is not authorized or has changed. Review `wallpaper driver list`, then run `wallpaper driver authorize {} --fingerprint {hash}` and `wallpaper driver select {}`.",
                self.manifest.id, self.manifest.id, self.manifest.id
            )));
        }
        Ok(hash)
    }
    fn run(&self, operation: DriverOperation, values: &[(&str, &str)]) -> Result<String> {
        self.authorize()?;
        process::run(&self.manifest, &self.root, operation, values)
    }
    pub fn capabilities(&self) -> Result<DriverCapabilities> {
        self.authorize()?;
        if self.manifest.api_version == 1 {
            let mut caps = self.manifest.capabilities.clone();
            caps.adapter = self.manifest.id.clone();
            return Ok(caps);
        }
        let caps: DriverCapabilities =
            serde_json::from_str(&self.run(DriverOperation::Probe, &[])?)?;
        let declared = &self.manifest.capabilities;
        if caps.adapter.is_empty() {
            return Err(invalid("Probe must identify its adapter"));
        }
        if (caps.desktop && !declared.desktop)
            || (caps.lock_screen && !declared.lock_screen)
            || (caps.per_display && (!declared.per_display || !caps.desktop))
            || caps
                .placements
                .iter()
                .any(|p| !declared.placements.contains(p))
        {
            return Err(invalid("Probe exceeds declared driver capabilities"));
        }
        Ok(caps)
    }
    pub fn list_displays(&self) -> Result<Vec<DisplayInfo>> {
        let displays: Vec<DisplayInfo> =
            serde_json::from_str(&self.run(DriverOperation::ListDisplays, &[])?)?;
        let mut ids = std::collections::BTreeSet::new();
        if displays.iter().any(|d| {
            d.id.is_empty()
                || !ids.insert(&d.id)
                || !d.scale.is_finite()
                || d.scale <= 0.0
                || d.width == Some(0)
                || d.height == Some(0)
        }) {
            return Err(invalid("Invalid driver display descriptors"));
        }
        Ok(displays)
    }
    pub fn current_desktop_wallpapers(&self) -> Result<BTreeMap<String, String>> {
        if !self
            .manifest
            .commands
            .contains_key(&DriverOperation::CurrentDesktopWallpapers)
        {
            self.authorize()?;
            return Ok(BTreeMap::new());
        }
        Ok(serde_json::from_str(
            &self.run(DriverOperation::CurrentDesktopWallpapers, &[])?,
        )?)
    }
    pub fn current_lock_screen_wallpaper(&self) -> Result<Option<String>> {
        if !self
            .manifest
            .commands
            .contains_key(&DriverOperation::CurrentLockScreenWallpaper)
        {
            self.authorize()?;
            return Ok(None);
        }
        let output = self.run(DriverOperation::CurrentLockScreenWallpaper, &[])?;
        if self.manifest.api_version == 1 {
            let path = output.trim();
            return Ok(if path.is_empty() {
                None
            } else {
                Some(path.into())
            });
        }
        Ok(serde_json::from_str(&output)?)
    }
    pub fn set_lock_screen(&self, image: &Path) -> Result<()> {
        regular(image)?;
        if !self.capabilities()?.lock_screen {
            return Err(invalid(
                "Driver does not support lock-screen wallpaper control",
            ));
        }
        let image = fs::canonicalize(image)?;
        let output = self.run(
            DriverOperation::SetLockScreen,
            &[(
                "image",
                image
                    .to_str()
                    .ok_or_else(|| invalid("Image path must be UTF-8"))?,
            )],
        )?;
        if self.manifest.api_version >= 2 && serde_json::from_str::<Value>(&output)? != Value::Null
        {
            return Err(invalid("setLockScreen must return JSON null"));
        }
        Ok(())
    }
    pub fn set_desktop(
        &self,
        image: &Path,
        placement: Placement,
        display: Option<&str>,
    ) -> Result<Option<String>> {
        regular(image)?;
        let image = fs::canonicalize(image)?;
        let caps = self.capabilities()?;
        if !caps.desktop {
            return Err(invalid(
                caps.limitation
                    .unwrap_or_else(|| "Driver cannot set desktop wallpaper".into()),
            ));
        }
        if !caps.placements.contains(&placement) {
            return Err(invalid("Driver does not support the requested placement"));
        }
        let target = match display.filter(|d| !d.is_empty() && *d != "all") {
            None => None,
            Some(_) if !caps.per_display => {
                return Err(invalid(
                    "Driver does not support per-display wallpaper control; omit --display to target all",
                ));
            }
            Some(id) => Some(
                self.list_displays()?
                    .into_iter()
                    .find(|d| d.id == id || d.legacy_ids.iter().any(|s| s == id))
                    .ok_or_else(|| {
                        invalid(format!(
                            "Display {id} is unavailable; run `wallpaper displays`"
                        ))
                    })?
                    .id,
            ),
        };
        let image = image
            .to_str()
            .ok_or_else(|| invalid("Image path must be UTF-8"))?;
        let placement = serde_json::to_value(placement)?
            .as_str()
            .unwrap()
            .to_owned();
        let before = self.capture_desktop_state()?;
        let result = (|| -> Result<()> {
            let output = self.run(
                DriverOperation::SetDesktop,
                &[
                    ("image", image),
                    ("placement", &placement),
                    ("display", target.as_deref().unwrap_or("")),
                ],
            )?;
            if self.manifest.api_version >= 2
                && serde_json::from_str::<Value>(&output)? != Value::Null
            {
                return Err(invalid("setDesktop must return JSON null"));
            }
            Ok(())
        })();
        if let Err(error) = result {
            if let Some(snapshot) = before
                && let Err(rollback) = self.restore_desktop_state(&snapshot)
            {
                return Err(invalid(format!(
                    "{error}; native desktop rollback also failed: {rollback}"
                )));
            }
            return Err(error);
        }
        Ok(target)
    }
    pub fn capture_desktop_state(&self) -> Result<Option<DesktopSnapshot>> {
        if !self
            .manifest
            .commands
            .contains_key(&DriverOperation::CurrentDesktopState)
        {
            self.authorize()?;
            return Ok(None);
        }
        let hash = self.authorize()?;
        let state: Value =
            serde_json::from_str(&self.run(DriverOperation::CurrentDesktopState, &[])?)?;
        if state["restoration"] == "image_only" {
            return Ok(None);
        }
        validate_snapshot(&state)?;
        if self.authorize()? != hash {
            return Err(invalid("Driver changed while capturing desktop state"));
        }
        Ok(Some(DesktopSnapshot {
            driver_identity: format!("{}:{hash}", self.manifest.id),
            state,
        }))
    }
    pub fn restore_desktop_state(&self, snapshot: &DesktopSnapshot) -> Result<()> {
        validate_snapshot(&snapshot.state)?;
        if snapshot.driver_identity != format!("{}:{}", self.manifest.id, self.authorize()?) {
            return Err(invalid(
                "Snapshot belongs to another driver or package fingerprint",
            ));
        }
        let temp = self.root.join("temp");
        ensure_private_directory(&temp, true)?;
        let path = temp.join(format!("desktop-snapshot-{}.json", uuid::Uuid::new_v4()));
        let snapshot_path = path
            .to_str()
            .ok_or_else(|| invalid("Snapshot path must be UTF-8"))?;
        let bytes = serde_json::to_vec(&snapshot.state)?;
        if bytes.len() > 1024 * 1024 {
            return Err(invalid("Snapshot exceeds 1 MiB"));
        }
        store::private_write(&path, &bytes)?;
        let result = self.run(
            DriverOperation::RestoreDesktopState,
            &[("snapshot", snapshot_path)],
        );
        let cleanup = fs::remove_file(&path);
        let output = result?;
        cleanup?;
        if serde_json::from_str::<Value>(&output)? != Value::Null {
            return Err(invalid("restoreDesktopState must return JSON null"));
        }
        Ok(())
    }
}

fn validate_snapshot(state: &Value) -> Result<()> {
    if state["schemaVersion"] != 1
        || !state["adapter"].is_string()
        || state["restoration"] != "exact"
        || !["all", "per_display"].contains(&state["scope"].as_str().unwrap_or(""))
        || !state["sharedOptions"].is_object()
    {
        return Err(invalid("Invalid native desktop snapshot"));
    }
    let displays = state["displays"]
        .as_array()
        .ok_or_else(|| invalid("Snapshot displays are missing"))?;
    let mut ids = std::collections::BTreeSet::new();
    if displays.is_empty()
        || displays.iter().any(|d| {
            d["id"]
                .as_str()
                .is_none_or(|s| s.is_empty() || !ids.insert(s))
                || !d["imagePath"].is_string()
                || !d["options"].is_object()
        })
    {
        return Err(invalid("Invalid snapshot display scope"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn discovers_standard_and_macos_app_bundle_catalogs() {
        let root =
            std::env::temp_dir().join(format!("still-discover-catalog-{}", uuid::Uuid::new_v4()));
        let mac_app = root.join("Still.app/Contents");
        let mac_exe = mac_app.join("MacOS/still_desktop");
        let mac_catalog = mac_app.join(
            "Frameworks/App.framework/Resources/flutter_assets/assets/bundled-drivers/catalog.json",
        );
        fs::create_dir_all(mac_exe.parent().unwrap()).unwrap();
        fs::create_dir_all(mac_catalog.parent().unwrap()).unwrap();
        fs::write(&mac_catalog, r#"{"schemaVersion":1,"drivers":[]}"#).unwrap();

        let found_mac = discover_catalog_path(&mac_exe).expect("should find macOS bundle catalog");
        assert_eq!(
            fs::canonicalize(&found_mac).unwrap(),
            fs::canonicalize(&mac_catalog).unwrap()
        );

        let std_dir = root.join("dist");
        let std_exe = std_dir.join("still");
        let std_catalog = std_dir.join("data/flutter_assets/assets/bundled-drivers/catalog.json");
        fs::create_dir_all(std_catalog.parent().unwrap()).unwrap();
        fs::write(&std_catalog, r#"{"schemaVersion":1,"drivers":[]}"#).unwrap();
        let found_std = discover_catalog_path(&std_exe).expect("should find standard catalog");
        assert_eq!(
            fs::canonicalize(&found_std).unwrap(),
            fs::canonicalize(&std_catalog).unwrap()
        );

        let _ = fs::remove_dir_all(&root);
    }
}
