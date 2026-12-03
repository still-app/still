#![allow(dead_code)]
use serde_json::json;
use std::{fs, path::PathBuf, process::Command, sync::OnceLock};
use wallpaper_core::PortablePaths;
use wallpaper_platform::DriverClient;

pub struct Scratch(pub PathBuf);
impl Scratch {
    pub fn new() -> Self {
        let path = std::env::temp_dir().join(format!("still-driver-test-{}", uuid::Uuid::new_v4()));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn driver_binary() -> &'static [u8] {
    static BINARY: OnceLock<Vec<u8>> = OnceLock::new();
    BINARY.get_or_init(|| {
        let scratch = Scratch::new();
        let source = scratch.0.join("driver.rs");
        fs::write(&source, include_str!("../fixtures/driver.rs")).unwrap();
        let output = scratch.0.join(if cfg!(windows) {
            "driver.exe"
        } else {
            "driver"
        });
        let result = Command::new(std::env::var_os("RUSTC").unwrap_or_else(|| "rustc".into()))
            .args(["--edition=2024", "-O"])
            .arg(&source)
            .arg("-o")
            .arg(&output)
            .output()
            .unwrap();
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        fs::read(output).unwrap()
    })
}
pub const ID: &str = "org.example.desktop";
pub struct Fixture {
    pub scratch: Scratch,
    pub source: PathBuf,
    pub paths: PortablePaths,
}
impl Fixture {
    pub fn new() -> Self {
        Self::with_probe_timeout(5)
    }

    pub fn with_probe_timeout(probe_timeout_seconds: u64) -> Self {
        let scratch = Scratch::new();
        let source = scratch.0.join("package");
        fs::create_dir(&source).unwrap();
        let executable = if cfg!(windows) {
            "driver.exe"
        } else {
            "driver"
        };
        let file = source.join(executable);
        fs::write(&file, driver_binary()).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&file, fs::Permissions::from_mode(0o755)).unwrap();
        }
        let manifest = json!({"apiVersion":2,"id":ID,"name":"Test driver","version":"1.0.0","platforms":[std::env::consts::OS],"sessionEnvironment":false,"capabilities":{"desktop":true,"perDisplay":true,"placements":["fill","fit","stretch","center","tile"]},"commands":{
            "probe":{"executable":executable,"arguments":["probe"],"timeoutSeconds":probe_timeout_seconds},
            "listDisplays":{"executable":executable,"arguments":["listDisplays"]},
            "setDesktop":{"executable":executable,"arguments":["setDesktop","{image}","{placement}","{display}"]},
            "currentDesktopWallpapers":{"executable":executable,"arguments":["currentDesktopWallpapers"]},
            "currentDesktopState":{"executable":executable,"arguments":["currentDesktopState"]},
            "restoreDesktopState":{"executable":executable,"arguments":["restoreDesktopState","{snapshot}"]}
        }});
        fs::write(
            source.join("driver.json"),
            serde_json::to_vec(&manifest).unwrap(),
        )
        .unwrap();
        fs::write(source.join("LICENSE"), "fixture").unwrap();
        let paths = PortablePaths::from_root(scratch.0.join("profile"));
        paths.ensure_layout().unwrap();
        Self {
            scratch,
            source,
            paths,
        }
    }
    pub fn client(&self) -> DriverClient {
        DriverClient::with_catalog(&self.paths, None).unwrap()
    }
    pub fn install(&self) -> String {
        self.client().install(&self.source).unwrap();
        self.client().installed().unwrap()[0]
            .fingerprint
            .clone()
            .unwrap()
    }
    pub fn enable(&self) {
        let hash = self.install();
        self.client().authorize(ID, &hash).unwrap();
        self.client().select(ID).unwrap();
    }
    pub fn data(&self) -> PathBuf {
        self.paths.root.join("driver-data").join(ID)
    }
    pub fn mode(&self, mode: &str) {
        fs::create_dir_all(self.data()).unwrap();
        fs::write(self.data().join("mode"), mode).unwrap();
    }
    pub fn image(&self) -> PathBuf {
        let path = self
            .scratch
            .0
            .join("wall {display} {placement} ' $%` image.png");
        // A real, decodable 1x1 PNG for the CLI's ordinary image scanner.
        fs::write(
            &path,
            [
                137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0,
                1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 11, 73, 68, 65, 84, 120, 156, 99, 248,
                15, 4, 0, 9, 251, 3, 253, 251, 94, 107, 43, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
                96, 130,
            ],
        )
        .unwrap();
        path
    }
}
