//! Executable Wasm packages for native source admission tests. No dist files,
//! network connection or separately installed provider credentials are required.
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use wallpaper_core::PortablePaths;
use wallpaper_plugin_sdk::{
    ConfigSchema, ConfigUiSchema, PluginDescription, PluginManifest, SourceCapabilities,
};

use super::{Command, execute};

pub(super) fn package(
    root: &Path,
    id: &str,
    version: &str,
    local_folders: bool,
    schema_version: u32,
    reject_migration: bool,
) -> PathBuf {
    let package = root.join(format!("package-{version}-{schema_version}"));
    fs::create_dir(&package).unwrap();
    let description = PluginDescription {
        manifest: PluginManifest::new(
            id,
            "Fixture",
            version,
            "Fixture publisher",
            "Source fixture",
            ["127.0.0.1"],
        ),
        config_schema: ConfigSchema {
            version: schema_version,
            fields: vec![],
        },
        content_schema: ConfigSchema::default(),
        config_ui_schema: ConfigUiSchema::default(),
        content_ui_schema: ConfigUiSchema::default(),
        capabilities: SourceCapabilities {
            list: !local_folders,
            local_folders,
            ..SourceCapabilities::default()
        },
        authorization: None,
        setup_guide: None,
        image_processor: None,
        content_policy: None,
        text_processor: None,
        ui: None,
        widget: None,
    };
    let responses = [
        json!({"ok":true,"value":description}),
        json!({"ok":true,"value":null}),
        json!({"ok":true,"value":{
            "method":"GET", "url":"https://127.0.0.1/fixture", "headers":{}, "max_response_bytes":1024,
        }}),
        if reject_migration {
            json!({"ok":false,"error":"fixture migration rejected"})
        } else {
            json!({"ok":true,"value":{}})
        },
    ];
    let mut segments = String::new();
    let mut packed = vec![];
    for (index, response) in responses.iter().enumerate() {
        let bytes = serde_json::to_vec(response).unwrap();
        assert!(bytes.len() < 1800);
        let offset = index * 2000;
        let escaped = bytes
            .iter()
            .map(|byte| format!("\\{byte:02x}"))
            .collect::<String>();
        segments.push_str(&format!("(data (i32.const {offset}) \"{escaped}\")\n"));
        packed.push(((offset as u64) << 32) | bytes.len() as u64);
    }
    // PluginCommand is a compact tagged JSON object; its first command letter
    // is at byte 12. All test commands still pass through the actual Wasm ABI.
    let module = wat::parse_str(format!(
        r#"(module
        (memory (export "memory") 2)
        {segments}
        (func (export "wallpaper_plugin_alloc") (param i32) (result i32) i32.const 10000)
        (func (export "wallpaper_plugin_free") (param i32 i32))
        (func (export "wallpaper_plugin_run") (param $ptr i32) (param i32) (result i64)
          local.get $ptr i32.load8_u offset=12 i32.const 100 i32.eq
          if (result i64) i64.const {describe}
          else local.get $ptr i32.load8_u offset=12 i32.const 118 i32.eq
            if (result i64) i64.const {validate}
            else local.get $ptr i32.load8_u offset=12 i32.const 109 i32.eq
              if (result i64) i64.const {migrate}
              else i64.const {request} end
            end
          end))"#,
        describe = packed[0],
        validate = packed[1],
        request = packed[2],
        migrate = packed[3],
    ))
    .unwrap();
    fs::write(package.join("plugin.wasm"), &module).unwrap();
    image::DynamicImage::new_rgba8(64, 64)
        .save(package.join("logo.png"))
        .unwrap();
    let logo = fs::read(package.join("logo.png")).unwrap();
    fs::write(
        package.join("plugin.toml"),
        format!(
            r#"id = "{id}"
name = "Fixture"
version = "{version}"
api_version = "1.4.0"
config_schema_version = {schema_version}
module = "plugin.wasm"
module_sha256 = "{:x}"
logo = "logo.png"
logo_sha256 = "{:x}"
"#,
            Sha256::digest(&module),
            Sha256::digest(&logo)
        ),
    )
    .unwrap();
    package
}

pub(super) fn command(root: &Path, command: Value) -> Result<Value, String> {
    execute(
        root.to_path_buf(),
        serde_json::from_value::<Command>(command).unwrap(),
    )
}

pub(super) fn install(root: &Path, package: &Path) {
    command(root, json!({"command":"install_plugin","package":package})).unwrap();
}

pub(super) fn instance(root: &Path, plugin_id: &str) -> (String, Option<String>) {
    let value = command(
        root,
        json!({"command":"create_instance","plugin_id":plugin_id,"name":"Saved source"}),
    )
    .unwrap();
    let id = value.as_str().unwrap().to_owned();
    let listed = command(root, json!({"command":"list_instances"})).unwrap();
    let row = listed
        .as_array()
        .unwrap()
        .iter()
        .find(|row| row["instance"]["id"] == id)
        .unwrap();
    (
        id,
        row["contents"]
            .as_array()
            .unwrap()
            .first()
            .map(|row| row["id"].as_str().unwrap().to_owned()),
    )
}

pub(super) fn paths(root: &Path) -> PortablePaths {
    PortablePaths::open_root(root.to_path_buf()).unwrap()
}
