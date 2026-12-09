use std::{
    fs,
    path::{Path, PathBuf},
    sync::Arc,
};

use sha2::{Digest, Sha256};
use wallpaper_plugin_sdk::{
    ConfigSchema, ConfigUiSchema, PluginCommand, PluginDescription, PluginManifest,
    PluginWireResponse, SourceCapabilities,
};

use crate::package::{logo_data_url, parse_package_manifest, safe_module_path};
use crate::validation::validate_minimum_client;
use crate::wasm::WasmSourcePlugin;
use crate::{
    PluginRegistry, RegistryError, install_package, install_package_with_config, uninstall_package,
    uninstall_package_with_cleanup,
};

#[test]
fn empty_portable_directory_has_no_implicit_sources() {
    let root = tempfile::tempdir().unwrap();
    let registry = PluginRegistry::discover(root.path()).unwrap();
    assert!(registry.descriptors().is_empty());
    assert!(registry.find("org.wallpaper.source.unsplash").is_none());
    assert!(registry.issues().is_empty());
}

#[test]
fn package_cannot_escape_its_directory() {
    let root = tempfile::tempdir().unwrap();
    assert!(safe_module_path(root.path(), "../plugin.wasm").is_err());
    assert!(safe_module_path(root.path(), "/plugin.wasm").is_err());
    assert!(safe_module_path(root.path(), "plugin.wasm").is_ok());
}

#[test]
fn package_format_has_no_generation_name() {
    let outdated = parse_package_manifest(
        r#"schema_version = 1
id = "org.example.source.outdated"
name = "Outdated"
version = "1.0.0"
api_version = "1.4.0"
config_schema_version = 1
module = "plugin.wasm"
logo = "logo.png"
module_sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
logo_sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
"#,
    )
    .unwrap_err();
    assert!(outdated.to_string().contains("schema_version"));

    assert!(
        parse_package_manifest(
            r#"
id = "org.example.source.current"
name = "Current"
version = "1.0.0"
api_version = "1.4.0"
config_schema_version = 1
module = "plugin.wasm"
"#,
        )
        .is_err()
    );
}

#[test]
fn non_png_logo_is_rejected() {
    let error = logo_data_url(Path::new("logo.jpg"), b"not a PNG").unwrap_err();
    assert!(error.to_string().contains("64x64 PNG"));
}

#[test]
fn wasm_imports_are_rejected() {
    let module: Arc<[u8]> =
        wat::parse_str(r#"(module (import "wasi_snapshot_preview1" "fd_write" (func)))"#)
            .unwrap()
            .into();
    let error =
        WasmSourcePlugin::invoke_module::<PluginDescription>(&module, PluginCommand::Describe)
            .unwrap_err();
    assert!(error.to_string().contains("imports are forbidden"));
}

#[test]
fn wasm_execution_is_bounded() {
    let module = wat::parse_str(
        r#"(module
            (memory (export "memory") 1)
            (func (export "wallpaper_plugin_alloc") (param i32) (result i32) i32.const 0)
            (func (export "wallpaper_plugin_free") (param i32 i32))
            (func (export "wallpaper_plugin_run") (param i32 i32) (result i64)
                (loop br 0) i64.const 0))"#,
    )
    .unwrap();
    let error =
        WasmSourcePlugin::invoke_module::<PluginDescription>(&module, PluginCommand::Describe)
            .unwrap_err();
    assert!(error.to_string().contains("fuel"));
}

fn test_package(root: &Path, directory: &str, id: &str) -> PathBuf {
    let package = root.join(directory);
    fs::create_dir(&package).unwrap();
    let description = PluginDescription {
        widget: None,
        ui: None,
        text_processor: None,
        setup_guide: None,
        content_policy: None,
        image_processor: None,
        manifest: PluginManifest::new(
            id,
            "Test",
            "1.0.0",
            "Community",
            "Test source",
            ["example.com"],
        ),
        config_schema: ConfigSchema {
            version: 1,
            fields: Vec::new(),
        },
        config_ui_schema: ConfigUiSchema::default(),
        content_schema: ConfigSchema::default(),
        content_ui_schema: ConfigUiSchema::default(),
        authorization: None,
        capabilities: SourceCapabilities {
            list: true,
            ..SourceCapabilities::default()
        },
    };
    let response = serde_json::to_vec(&PluginWireResponse {
        ok: true,
        value: Some(serde_json::to_value(description).unwrap()),
        error: None,
    })
    .unwrap();
    let data = response
        .iter()
        .map(|byte| format!("\\{byte:02x}"))
        .collect::<String>();
    let wasm = wat::parse_str(format!(
        r#"(module
            (memory (export "memory") 1)
            (data (i32.const 0) "{data}")
            (func (export "wallpaper_plugin_alloc") (param i32) (result i32)
                i32.const 4096)
            (func (export "wallpaper_plugin_run") (param i32 i32) (result i64)
                i64.const {})
            (func (export "wallpaper_plugin_free") (param i32 i32)))"#,
        response.len()
    ))
    .unwrap();
    fs::write(package.join("plugin.wasm"), wasm).unwrap();
    let logo = include_bytes!("../tests/fixtures/logo.png");
    fs::write(package.join("logo.png"), logo).unwrap();
    let module_sha256 = format!(
        "{:x}",
        Sha256::digest(fs::read(package.join("plugin.wasm")).unwrap())
    );
    let logo_sha256 = format!("{:x}", Sha256::digest(logo));
    fs::write(
        package.join("plugin.toml"),
        format!(
            r#"id = "{id}"
name = "Test"
version = "1.0.0"
api_version = "1.4.0"
config_schema_version = 1
module = "plugin.wasm"
module_sha256 = "{module_sha256}"
logo = "logo.png"
logo_sha256 = "{logo_sha256}"
"#
        ),
    )
    .unwrap();

    package
}

fn replace_test_module(package: &Path, bytes: &[u8]) {
    let manifest = package.join("plugin.toml");
    let original = fs::read(package.join("plugin.wasm")).unwrap();
    let text = fs::read_to_string(&manifest).unwrap().replace(
        &format!("{:x}", Sha256::digest(&original)),
        &format!("{:x}", Sha256::digest(bytes)),
    );
    fs::write(package.join("plugin.wasm"), bytes).unwrap();
    fs::write(manifest, text).unwrap();
}

#[test]
fn selected_discovery_uses_manifest_identity_and_never_executes_unrelated_modules() {
    let root = tempfile::tempdir().unwrap();
    let id = "org.example.target";
    test_package(root.path(), "arbitrary folder name", id);
    let invalid = test_package(root.path(), "broken-wasm", "org.example.invalid");
    replace_test_module(&invalid, b"not a wasm module");
    let looping = test_package(root.path(), "looping-describe", "org.example.loop");
    let module = wat::parse_str(
        r#"(module
            (memory (export "memory") 1)
            (func (export "wallpaper_plugin_alloc") (param i32) (result i32) i32.const 0)
            (func (export "wallpaper_plugin_free") (param i32 i32))
            (func (export "wallpaper_plugin_run") (param i32 i32) (result i64)
                (loop br 0) i64.const 0))"#,
    )
    .unwrap();
    replace_test_module(&looping, &module);
    let selected = PluginRegistry::discover_selected(root.path(), id).unwrap();
    assert!(selected.find(id).is_some());
    assert_eq!(selected.descriptors().len(), 1);
    assert!(selected.issues().is_empty());
    // Full discovery sees both failures, proving these fixtures would have
    // been compiled/executed by the previous render path.
    assert_eq!(
        PluginRegistry::discover(root.path())
            .unwrap()
            .issues()
            .len(),
        2
    );
}

#[test]
fn selected_discovery_rejects_bad_target_hashes_wasm_and_description() {
    let root = tempfile::tempdir().unwrap();
    let id = "org.example.target";
    let package = test_package(root.path(), "target", id);
    fs::write(package.join("logo.png"), b"tampered").unwrap();
    assert!(
        PluginRegistry::discover_selected(root.path(), id)
            .err()
            .unwrap()
            .to_string()
            .contains("SHA-256")
    );
    fs::write(
        package.join("logo.png"),
        include_bytes!("../tests/fixtures/logo.png"),
    )
    .unwrap();
    let valid_module = fs::read(package.join("plugin.wasm")).unwrap();
    fs::write(package.join("plugin.wasm"), b"tampered").unwrap();
    assert!(
        PluginRegistry::discover_selected(root.path(), id)
            .err()
            .unwrap()
            .to_string()
            .contains("SHA-256")
    );
    fs::write(package.join("plugin.wasm"), valid_module).unwrap();
    replace_test_module(&package, b"invalid wasm with matching hash");
    assert!(matches!(
        PluginRegistry::discover_selected(root.path(), id),
        Err(RegistryError::Wasm(_))
    ));
    fs::remove_dir_all(&package).unwrap();
    let package = test_package(root.path(), "target", id);
    let manifest = package.join("plugin.toml");
    fs::write(
        &manifest,
        fs::read_to_string(&manifest)
            .unwrap()
            .replace("name = \"Test\"", "name = \"Disagrees with Describe\""),
    )
    .unwrap();
    assert!(PluginRegistry::discover_selected(root.path(), id).is_err());
}

#[test]
fn selected_discovery_never_selects_between_duplicate_claims_even_if_one_is_broken() {
    let root = tempfile::tempdir().unwrap();
    let id = "org.example.target";
    test_package(root.path(), "first", id);
    let duplicate = test_package(root.path(), "second", id);
    replace_test_module(&duplicate, b"broken duplicate");
    let error = PluginRegistry::discover_selected(root.path(), id)
        .err()
        .unwrap();
    assert!(error.to_string().contains("duplicate plugin id"));
}

#[test]
fn selected_discovery_distinguishes_missing_identity_from_incomplete_matching_manifest() {
    let root = tempfile::tempdir().unwrap();
    let bad = root.path().join("unreadable identity");
    fs::create_dir(&bad).unwrap();
    fs::write(bad.join("plugin.toml"), "this is not TOML").unwrap();
    let registry = PluginRegistry::discover_selected(root.path(), "missing").unwrap();
    assert!(registry.find("missing").is_none());
    assert!(registry.descriptors().is_empty());
    assert_eq!(registry.issues().len(), 1);
    fs::write(bad.join("plugin.toml"), "id = \"target\"\n").unwrap();
    assert!(PluginRegistry::discover_selected(root.path(), "target").is_err());
}

#[test]
fn discovers_and_executes_an_isolated_package() {
    let root = tempfile::tempdir().unwrap();
    let package = test_package(
        root.path(),
        "org.example.source.test",
        "org.example.source.test",
    );
    let registry = PluginRegistry::discover(root.path()).unwrap();
    assert!(registry.issues().is_empty(), "{:?}", registry.issues());
    let descriptors = registry.descriptors();
    assert_eq!(descriptors.len(), 1);
    assert_eq!(descriptors[0].manifest.id, "org.example.source.test");
    assert!(
        descriptors[0]
            .logo_data_url
            .starts_with("data:image/png;base64,")
    );
    assert!(registry.find("org.example.source.test").is_some());

    let portable = tempfile::tempdir().unwrap();
    let plugins = portable.path().join("plugins");
    let temporary = portable.path().join("temp");
    fs::write(package.join("README.md"), "original package").unwrap();
    install_package(&package, &plugins, &temporary).unwrap();
    fs::write(package.join("README.md"), "replacement package").unwrap();
    let failed = install_package_with_config(&package, &plugins, &temporary, |_| {
        Err("stored configuration cannot migrate".into())
    });
    assert!(matches!(failed, Err(RegistryError::Configuration(_))));
    let installed = plugins.join("org.example.source.test");
    assert_eq!(
        fs::read_to_string(installed.join("README.md")).unwrap(),
        "original package"
    );
    assert!(
        PluginRegistry::discover(&plugins)
            .unwrap()
            .issues()
            .is_empty()
    );
    assert!(
        install_package_with_config(&package, &plugins, &temporary, |_| Ok(()))
            .unwrap()
            .updated
    );
    assert_eq!(
        fs::read_to_string(installed.join("README.md")).unwrap(),
        "replacement package"
    );
}

#[test]
fn rejects_packages_requiring_a_newer_client_even_with_a_supported_api() {
    assert!(validate_minimum_client("0.0.0").is_ok());
    assert!(validate_minimum_client(env!("CARGO_PKG_VERSION")).is_ok());
    for version in ["9.0.0", "0.1", "01.0.0", "0.0.0-beta", "x.y.z"] {
        assert!(validate_minimum_client(version).is_err(), "{version}");
    }
}

#[test]
fn package_i18n_description_and_builtin_round_trip_into_descriptor() {
    let root = tempfile::tempdir().unwrap();
    let package = root.path().join("org.example.source.localized");
    fs::create_dir(&package).unwrap();
    let description = PluginDescription {
        widget: None,
        ui: None,
        text_processor: None,
        setup_guide: None,
        content_policy: None,
        image_processor: None,
        manifest: PluginManifest::new(
            "org.example.source.localized",
            "Localized",
            "1.0.0",
            "Community",
            "",
            ["example.com"],
        ),
        config_schema: ConfigSchema {
            version: 1,
            fields: Vec::new(),
        },
        config_ui_schema: ConfigUiSchema::default(),
        content_schema: ConfigSchema::default(),
        content_ui_schema: ConfigUiSchema::default(),
        authorization: None,
        capabilities: SourceCapabilities {
            list: true,
            ..SourceCapabilities::default()
        },
    };
    let response = serde_json::to_vec(&PluginWireResponse {
        ok: true,
        value: Some(serde_json::to_value(description).unwrap()),
        error: None,
    })
    .unwrap();
    let data = response
        .iter()
        .map(|byte| format!("\\{byte:02x}"))
        .collect::<String>();
    let wasm = wat::parse_str(format!(
        r#"(module
            (memory (export "memory") 1)
            (data (i32.const 0) "{data}")
            (func (export "wallpaper_plugin_alloc") (param i32) (result i32)
                i32.const 4096)
            (func (export "wallpaper_plugin_run") (param i32 i32) (result i64)
                i64.const {})
            (func (export "wallpaper_plugin_free") (param i32 i32)))"#,
        response.len()
    ))
    .unwrap();
    fs::write(package.join("plugin.wasm"), &wasm).unwrap();
    let logo = include_bytes!("../tests/fixtures/logo.png");
    fs::write(package.join("logo.png"), logo).unwrap();
    let module_sha256 = format!("{:x}", Sha256::digest(&wasm));
    let logo_sha256 = format!("{:x}", Sha256::digest(logo));
    let toml_source = format!(
        r#"id = "org.example.source.localized"
name = "Localized"
description = "Fallback English package description."
version = "1.0.0"
api_version = "1.4.0"
config_schema_version = 1
builtin = true
module = "plugin.wasm"
module_sha256 = "{module_sha256}"
logo = "logo.png"
logo_sha256 = "{logo_sha256}"

[i18n.en]
name = "Localized Source"
description = "English localized description."

[i18n.zh]
name = "本地化图源"
description = "中文图源说明。"
"#
    );
    let parsed = parse_package_manifest(&toml_source).unwrap();
    assert!(parsed.builtin);
    assert_eq!(
        parsed.description.as_deref(),
        Some("Fallback English package description.")
    );
    assert_eq!(
        parsed.i18n.get("zh").and_then(|v| v.name.as_deref()),
        Some("本地化图源")
    );
    fs::write(package.join("plugin.toml"), &toml_source).unwrap();

    let registry = PluginRegistry::discover(root.path()).unwrap();
    assert!(registry.issues().is_empty(), "{:?}", registry.issues());
    let descriptor = registry.descriptors().pop().unwrap();
    assert!(descriptor.manifest.builtin);
    assert_eq!(
        descriptor.manifest.description,
        "Fallback English package description."
    );
    assert_eq!(
        descriptor.manifest.name_i18n.get("en").map(String::as_str),
        Some("Localized Source")
    );
    assert_eq!(
        descriptor.manifest.name_i18n.get("zh").map(String::as_str),
        Some("本地化图源")
    );
    assert_eq!(
        descriptor
            .manifest
            .description_i18n
            .get("en")
            .map(String::as_str),
        Some("English localized description.")
    );
    assert_eq!(
        descriptor
            .manifest
            .description_i18n
            .get("zh")
            .map(String::as_str),
        Some("中文图源说明。")
    );

    let i18n_dir = package.join("i18n");
    fs::create_dir(&i18n_dir).unwrap();
    fs::write(
        i18n_dir.join("fr.json"),
        r#"{
  "name": "Source localisée",
  "description": "Description française depuis i18n/fr.json.",
  "fields": {
    "quality": {
      "label": "Qualité",
      "description": "Qualité d'image préférée",
      "options": { "uhd": "Ultra HD" }
    }
  },
  "strings": { "empty": "Aucune image" }
}"#,
    )
    .unwrap();
    fs::write(
        i18n_dir.join("ar.json"),
        r#"{"name": "مصدر مترجم", "description": "وصف عربي.", "fields": {}, "strings": {}}"#,
    )
    .unwrap();

    let portable = tempfile::tempdir().unwrap();
    let plugins_dir = portable.path().join("plugins");
    let temp_dir = portable.path().join("temp");
    let installed = install_package(&package, &plugins_dir, &temp_dir).unwrap();
    assert_eq!(
        installed
            .descriptor
            .manifest
            .name_i18n
            .get("fr")
            .map(String::as_str),
        Some("Source localisée")
    );
    assert_eq!(
        installed
            .descriptor
            .manifest
            .name_i18n
            .get("ar")
            .map(String::as_str),
        Some("مصدر مترجم")
    );
    let fr_bundle = installed.descriptor.i18n.get("fr").unwrap();
    assert_eq!(
        fr_bundle
            .fields
            .get("quality")
            .and_then(|f| f.label.as_deref()),
        Some("Qualité")
    );
    assert_eq!(
        fr_bundle
            .fields
            .get("quality")
            .and_then(|f| f.options.get("uhd"))
            .map(String::as_str),
        Some("Ultra HD")
    );
    assert_eq!(
        fr_bundle.strings.get("empty").map(String::as_str),
        Some("Aucune image")
    );
    assert!(
        plugins_dir
            .join("org.example.source.localized/i18n/fr.json")
            .is_file()
    );
    let reloaded = PluginRegistry::discover(&plugins_dir).unwrap();
    assert!(reloaded.issues().is_empty(), "{:?}", reloaded.issues());
    assert!(reloaded.descriptors()[0].i18n.contains_key("fr"));

    fs::write(i18n_dir.join("bad name.json"), "{}").unwrap();
    assert!(install_package(&package, &plugins_dir, &temp_dir).is_err());
}

#[test]
fn uninstall_removes_optional_package_and_rolls_back_on_cleanup_error() {
    let root = tempfile::tempdir().unwrap();
    let plugins_dir = root.path().join("plugins");
    let temp_dir = root.path().join("tmp");
    let package = test_package(root.path(), "src-opt", "org.example.source.removable");
    install_package(&package, &plugins_dir, &temp_dir).unwrap();
    assert!(plugins_dir.join("org.example.source.removable").is_dir());

    // Failed cleanup restores the package directory intact.
    let err = uninstall_package_with_cleanup(
        "org.example.source.removable",
        &plugins_dir,
        &temp_dir,
        |_| Err("simulated db failure".into()),
    )
    .unwrap_err();
    assert!(err.to_string().contains("simulated db failure"));
    assert!(plugins_dir.join("org.example.source.removable").is_dir());

    // Successful uninstall removes the package directory completely.
    let removed =
        uninstall_package("org.example.source.removable", &plugins_dir, &temp_dir).unwrap();
    assert_eq!(
        removed.descriptor.manifest.id,
        "org.example.source.removable"
    );
    assert!(!plugins_dir.join("org.example.source.removable").exists());

    // Repeating uninstall or using path traversal fails cleanly.
    assert!(uninstall_package("org.example.source.removable", &plugins_dir, &temp_dir).is_err());
    assert!(uninstall_package("../escape", &plugins_dir, &temp_dir).is_err());
}

#[test]
fn uninstall_rejects_builtin_package() {
    let root = tempfile::tempdir().unwrap();
    let plugins_dir = root.path().join("plugins");
    let temp_dir = root.path().join("tmp");
    let package = test_package(root.path(), "src-builtin", "org.example.source.builtin");
    let manifest_path = package.join("plugin.toml");
    let mut manifest = fs::read_to_string(&manifest_path).unwrap();
    manifest.push_str("\nbuiltin = true\n");
    fs::write(&manifest_path, manifest).unwrap();

    install_package(&package, &plugins_dir, &temp_dir).unwrap();
    let err = uninstall_package("org.example.source.builtin", &plugins_dir, &temp_dir).unwrap_err();
    assert!(err.to_string().contains("built-in"));
    assert!(plugins_dir.join("org.example.source.builtin").is_dir());
}

#[test]
fn repeated_discover_uses_cached_module_without_losing_validation_or_isolation() {
    let root = tempfile::tempdir().unwrap();
    let plugins_dir = root.path().join("plugins");
    let temp_dir = root.path().join("tmp");
    let package = test_package(root.path(), "cached-src", "org.example.source.cached");
    install_package(&package, &plugins_dir, &temp_dir).unwrap();

    let first = PluginRegistry::discover(&plugins_dir).unwrap();
    let second = PluginRegistry::discover(&plugins_dir).unwrap();
    assert_eq!(first.descriptors(), second.descriptors());

    let plugin_a = first.find("org.example.source.cached").unwrap();
    let plugin_b = second.find("org.example.source.cached").unwrap();
    assert_eq!(plugin_a.manifest().id, "org.example.source.cached");
    assert_eq!(plugin_a.module_fingerprint(), plugin_b.module_fingerprint());
    assert!(plugin_a.module_fingerprint().is_some());

    // Tampering plugin.toml id while reusing the exact cached Wasm bytes must still be rejected.
    let mismatch_dir = root.path().join("mismatch-pkg");
    fs::create_dir(&mismatch_dir).unwrap();
    fs::copy(
        plugins_dir.join("org.example.source.cached/plugin.wasm"),
        mismatch_dir.join("plugin.wasm"),
    )
    .unwrap();
    fs::copy(
        plugins_dir.join("org.example.source.cached/logo.png"),
        mismatch_dir.join("logo.png"),
    )
    .unwrap();
    let tampered_toml =
        fs::read_to_string(plugins_dir.join("org.example.source.cached/plugin.toml"))
            .unwrap()
            .replace("org.example.source.cached", "org.example.source.spoofed");
    fs::write(mismatch_dir.join("plugin.toml"), tampered_toml).unwrap();
    assert!(WasmSourcePlugin::load(&mismatch_dir).is_err());
}

#[test]
fn disk_descriptor_cache_skips_cold_compilation_until_invoked_and_preserves_verification() {
    use sha2::{Digest, Sha256};

    let root = tempfile::tempdir().unwrap();
    let plugins_dir = root.path().join("plugins");
    let temp_dir = root.path().join("tmp");
    let package = test_package(
        root.path(),
        "disk-cached-src",
        "org.example.source.diskcached",
    );
    install_package(&package, &plugins_dir, &temp_dir).unwrap();

    // Cold miss compiles Wasm, describes, and writes the disk descriptor cache.
    let first = PluginRegistry::discover(&plugins_dir).unwrap();
    assert!(
        crate::wasm::DiskDescriptorCache::cache_path(&plugins_dir).is_file(),
        "discovery should write disk descriptor cache"
    );

    let wasm_path = plugins_dir.join("org.example.source.diskcached/plugin.wasm");
    let wasm_digest: [u8; 32] = Sha256::digest(fs::read(&wasm_path).unwrap()).into();
    assert!(crate::wasm::is_module_cached_for_digest(&wasm_digest));

    // Evict in-memory caches for this module digest to simulate a cold launch.
    crate::wasm::evict_wasm_caches_for_digest(&wasm_digest);
    crate::package::clear_logo_cache();
    crate::package::clear_i18n_cache();
    assert!(!crate::wasm::is_module_cached_for_digest(&wasm_digest));

    // Cold discovery now hits the disk descriptor cache without compiling Wasm.
    let second = PluginRegistry::discover(&plugins_dir).unwrap();
    assert_eq!(first.descriptors(), second.descriptors());
    assert!(
        !crate::wasm::is_module_cached_for_digest(&wasm_digest),
        "disk cache hit must not compile Wasm during discovery"
    );

    // Invoking a runtime plugin method compiles Wasm lazily on demand.
    let plugin = second.find("org.example.source.diskcached").unwrap();
    let _ = plugin.validate_config(&std::collections::BTreeMap::new());
    assert!(
        crate::wasm::is_module_cached_for_digest(&wasm_digest),
        "first plugin invocation must compile and cache the Wasm module"
    );

    // Modifying plugin.wasm bytes must fail SHA-256 verification during discovery
    // even when a valid disk cache exists.
    crate::wasm::evict_wasm_caches_for_digest(&wasm_digest);
    let mut modified_bytes = fs::read(&wasm_path).unwrap();
    let last = modified_bytes.len() - 1;
    modified_bytes[last] ^= 0xff;
    fs::write(&wasm_path, &modified_bytes).unwrap();
    let failed = PluginRegistry::discover(&plugins_dir).unwrap();
    assert!(failed.find("org.example.source.diskcached").is_none());
    assert!(!failed.issues().is_empty());

    // Tampering plugin.toml ID must still be rejected by validate_description.
    let restored = test_package(
        root.path(),
        "disk-cached-restore",
        "org.example.source.diskcached",
    );
    let installed_dir = plugins_dir.join("org.example.source.diskcached");
    fs::copy(
        restored.join("plugin.wasm"),
        installed_dir.join("plugin.wasm"),
    )
    .unwrap();
    let tampered_toml = fs::read_to_string(installed_dir.join("plugin.toml"))
        .unwrap()
        .replace(
            "org.example.source.diskcached",
            "org.example.source.spoofed",
        );
    fs::write(installed_dir.join("plugin.toml"), tampered_toml).unwrap();
    assert!(WasmSourcePlugin::load(&installed_dir).is_err());
}

#[test]
fn updating_plugin_installed_in_non_matching_directory_replaces_without_duplicate_ids() {
    let root = tempfile::tempdir().unwrap();
    let plugins_dir = root.path().join("plugins");
    let temp_dir = root.path().join("tmp");
    let v1_pkg = test_package(root.path(), "legacy-src", "org.example.source.renamed");
    fs::create_dir_all(&plugins_dir).unwrap();
    // Simulate a legacy installation placed under a non-ID folder name.
    let legacy_dir = plugins_dir.join("legacy-custom-folder");
    fs::create_dir_all(&legacy_dir).unwrap();
    for entry in fs::read_dir(&v1_pkg).unwrap() {
        let entry = entry.unwrap();
        fs::copy(entry.path(), legacy_dir.join(entry.file_name())).unwrap();
    }

    let v2_pkg = test_package(root.path(), "v2-src", "org.example.source.renamed");
    let result = install_package(&v2_pkg, &plugins_dir, &temp_dir).unwrap();
    assert!(result.updated);
    assert!(!legacy_dir.exists());
    assert!(plugins_dir.join("org.example.source.renamed").is_dir());

    let registry = PluginRegistry::discover(&plugins_dir).unwrap();
    assert!(registry.issues().is_empty());
    assert!(registry.find("org.example.source.renamed").is_some());
}
