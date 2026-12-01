use crate::{Result, invalid};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    io::Read,
    path::{Path, PathBuf},
};
use wallpaper_core::Placement;

pub(crate) const MAX_MANIFEST: u64 = 256 * 1024;
const MAX_PACKAGE: u64 = 64 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DriverOperation {
    Probe,
    SetDesktop,
    SetLockScreen,
    ListDisplays,
    CurrentDesktopWallpapers,
    CurrentLockScreenWallpaper,
    CurrentDesktopState,
    RestoreDesktopState,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriverCommand {
    pub executable: String,
    #[serde(default)]
    pub arguments: Vec<String>,
    #[serde(default = "default_timeout")]
    pub timeout_seconds: u64,
}
fn default_timeout() -> u64 {
    15
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriverCapabilities {
    #[serde(default)]
    pub adapter: String,
    #[serde(default)]
    pub desktop: bool,
    #[serde(default)]
    pub lock_screen: bool,
    #[serde(default)]
    pub per_display: bool,
    #[serde(default)]
    pub placements: Vec<Placement>,
    #[serde(default)]
    pub limitation: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DisplayInfo {
    pub id: String,
    pub name: String,
    pub width: Option<u32>,
    pub height: Option<u32>,
    #[serde(default = "default_scale")]
    pub scale: f64,
    #[serde(default)]
    pub is_primary: bool,
    #[serde(default)]
    pub legacy_ids: Vec<String>,
}
fn default_scale() -> f64 {
    1.0
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriverManifest {
    pub api_version: u32,
    pub id: String,
    pub name: String,
    pub version: String,
    pub platforms: Vec<String>,
    #[serde(default)]
    pub architectures: Vec<String>,
    #[serde(default)]
    pub session_environment: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub configuration: Option<serde_json::Value>,
    #[serde(default)]
    pub capabilities: DriverCapabilities,
    pub commands: BTreeMap<DriverOperation, DriverCommand>,
    #[serde(skip)]
    pub directory: PathBuf,
}

pub(crate) fn is_link(metadata: &fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        if metadata.file_attributes() & 0x400 != 0 {
            return true;
        }
    }
    metadata.file_type().is_symlink()
}
pub(crate) fn regular(path: &Path) -> Result<fs::Metadata> {
    let meta = fs::symlink_metadata(path)?;
    if !meta.is_file() || is_link(&meta) {
        return Err(invalid(format!(
            "Expected a regular non-linked file: {}",
            path.display()
        )));
    }
    Ok(meta)
}
pub(crate) fn valid_id(value: &str) -> bool {
    let pieces: Vec<_> = value.split(['.', '-']).collect();
    pieces.len() >= 2
        && pieces.iter().all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
        })
}

impl DriverManifest {
    pub fn load(path: &Path) -> Result<Self> {
        if regular(path)?.len() > MAX_MANIFEST {
            return Err(invalid("Driver manifest exceeds 256 KiB"));
        }
        let mut bytes = Vec::new();
        fs::File::open(path)?
            .take(MAX_MANIFEST + 1)
            .read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_MANIFEST {
            return Err(invalid("Driver manifest exceeds 256 KiB"));
        }
        let mut manifest: Self = serde_json::from_slice(&bytes)?;
        let directory = path
            .parent()
            .ok_or_else(|| invalid("Driver directory is missing"))?;
        if is_link(&fs::symlink_metadata(directory)?) {
            return Err(invalid("Driver packages cannot be linked directories"));
        }
        manifest.directory = fs::canonicalize(directory)?;
        manifest.validate()?;
        Ok(manifest)
    }
    pub fn supports_current_platform(&self) -> bool {
        let arch = match std::env::consts::ARCH {
            "x86_64" => "x64",
            "aarch64" => "arm64",
            "x86" => "ia32",
            "riscv64" => "riscv64",
            "arm" => "arm",
            other => other,
        };
        self.platforms.iter().any(|s| s == std::env::consts::OS)
            && (self.architectures.is_empty() || self.architectures.iter().any(|s| s == arch))
    }
    pub fn executable_for(&self, operation: DriverOperation) -> Result<PathBuf> {
        let command = self
            .commands
            .get(&operation)
            .ok_or_else(|| invalid(format!("Unsupported operation: {operation:?}")))?;
        if command.executable.trim().is_empty() || command.executable.contains('\0') {
            return Err(invalid("Invalid driver executable path"));
        }
        let executable = fs::canonicalize(self.directory.join(&command.executable))?;
        if !executable.starts_with(&self.directory) {
            return Err(invalid("Driver executable escapes its package"));
        }
        regular(&executable)?;
        Ok(executable)
    }
    fn validate(&self) -> Result<()> {
        use DriverOperation::*;
        let caps = &self.capabilities;
        if ![1, 2].contains(&self.api_version)
            || (self.api_version == 2 && !self.commands.contains_key(&Probe))
        {
            return Err(invalid(
                "Driver API 2 requires probe; supported APIs are 1 and 2",
            ));
        }
        if self.api_version == 1 && self.session_environment {
            return Err(invalid("sessionEnvironment requires API 2"));
        }
        if !valid_id(&self.id) || self.name.trim().is_empty() || self.version.trim().is_empty() {
            return Err(invalid(
                "Driver requires a reverse-domain ID, name and version",
            ));
        }
        if self.platforms.is_empty()
            || self
                .platforms
                .iter()
                .any(|s| !["windows", "linux", "macos"].contains(&s.as_str()))
            || self
                .architectures
                .iter()
                .any(|s| !["x64", "arm64", "ia32", "arm", "riscv64"].contains(&s.as_str()))
        {
            return Err(invalid("Unsupported platform or architecture"));
        }
        if (!caps.desktop && !caps.lock_screen && !self.commands.contains_key(&ListDisplays))
            || (caps.desktop
                && (!self.commands.contains_key(&SetDesktop) || caps.placements.is_empty()))
            || (caps.lock_screen && !self.commands.contains_key(&SetLockScreen))
            || (caps.per_display && !caps.desktop)
        {
            return Err(invalid("Driver capabilities lack their required commands"));
        }
        for (&operation, command) in &self.commands {
            if !(1..=120).contains(&command.timeout_seconds) {
                return Err(invalid("Driver timeout must be between 1 and 120 seconds"));
            }
            self.executable_for(operation)?;
            let allowed: &[&str] = match operation {
                SetDesktop => &["image", "placement", "display"],
                SetLockScreen => &["image"],
                RestoreDesktopState => &["snapshot"],
                _ => &[],
            };
            for argument in &command.arguments {
                if argument.contains('\0') {
                    return Err(invalid("Driver arguments cannot contain null characters"));
                }
                let mut rest = argument.as_str();
                while let Some(start) = rest.find('{') {
                    rest = &rest[start + 1..];
                    if let Some(end) = rest.find('}') {
                        let name = rest[..end].rsplit('{').next().unwrap_or("");
                        if !name.is_empty() && !allowed.contains(&name) {
                            return Err(invalid(format!("Unknown placeholder: {name}")));
                        }
                        rest = &rest[end + 1..];
                    } else {
                        break;
                    }
                }
            }
        }
        let has = |operation, placeholder| {
            self.commands
                .get(&operation)
                .is_some_and(|command| command.arguments.iter().any(|s| s.contains(placeholder)))
        };
        if (caps.desktop && !has(SetDesktop, "{image}"))
            || (caps.placements.len() > 1 && caps.desktop && !has(SetDesktop, "{placement}"))
            || (caps.per_display && !has(SetDesktop, "{display}"))
            || (caps.lock_screen && !has(SetLockScreen, "{image}"))
        {
            return Err(invalid(
                "Required image, placement or display placeholder is missing",
            ));
        }
        let capture = self.commands.contains_key(&CurrentDesktopState);
        let restore = self.commands.contains_key(&RestoreDesktopState);
        if capture != restore
            || (capture && self.api_version != 2)
            || (restore && !has(RestoreDesktopState, "{snapshot}"))
        {
            return Err(invalid(
                "Native snapshots require paired API 2 commands and {snapshot}",
            ));
        }
        self.package_files()?;
        Ok(())
    }
    pub(crate) fn package_files(&self) -> Result<Vec<(String, PathBuf, u64)>> {
        let mut stack = vec![self.directory.clone()];
        let mut files = vec![];
        let mut bytes = 0;
        while let Some(directory) = stack.pop() {
            for entry in fs::read_dir(directory)? {
                let path = entry?.path();
                let meta = fs::symlink_metadata(&path)?;
                if is_link(&meta) {
                    return Err(invalid(
                        "Driver packages cannot contain symbolic links or junctions",
                    ));
                }
                if meta.is_dir() {
                    stack.push(path);
                } else if meta.is_file() {
                    bytes += meta.len();
                    let name = path
                        .strip_prefix(&self.directory)
                        .map_err(|_| invalid("Package path escaped"))?
                        .to_str()
                        .ok_or_else(|| invalid("Driver paths must be UTF-8"))?
                        .replace(std::path::MAIN_SEPARATOR, "/");
                    files.push((name, path, meta.len()));
                    if files.len() > 512 || bytes > MAX_PACKAGE {
                        return Err(invalid("Driver package exceeds 512 files or 64 MiB"));
                    }
                } else {
                    return Err(invalid(
                        "Driver packages must contain only regular files and directories",
                    ));
                }
            }
        }
        // Dart's compareTo orders UTF-16 code units, including non-BMP names.
        files.sort_by(|a, b| a.0.encode_utf16().cmp(b.0.encode_utf16()));
        Ok(files)
    }
    pub fn fingerprint(&self) -> Result<String> {
        let mut digest = Sha256::new();
        for (name, path, size) in self.package_files()? {
            digest.update(serde_json::to_vec(
                &serde_json::json!({"path":name,"size":size}),
            )?);
            digest.update([0]);
            let mut file = fs::File::open(path)?.take(MAX_PACKAGE + 1);
            let mut total = 0;
            let mut buffer = [0u8; 65536];
            loop {
                let read = file.read(&mut buffer)?;
                if read == 0 {
                    break;
                }
                total += read as u64;
                if total > size {
                    return Err(invalid("Driver changed while hashing"));
                }
                digest.update(&buffer[..read]);
            }
            if total != size {
                return Err(invalid("Driver changed while hashing"));
            }
            digest.update([0]);
        }
        Ok(format!("{:x}", digest.finalize()))
    }
}
