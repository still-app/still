use super::*;
use image::{ImageBuffer, Rgba};

fn super_resolution_package() -> std::path::PathBuf {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let dist = root.join("../../dist/plugins/org.wallpaper.processor.super-resolution");
    if dist.is_dir() {
        dist
    } else {
        root.join("../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.super-resolution")
    }
}

#[test]
fn adequate_original_skips_model_and_network_and_disabled_plugin_cannot_reuse_cached_work() {
    let root = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let package = super_resolution_package();
    wallpaper_plugin_registry::install_package(&package, &paths.plugins, &paths.temporary).unwrap();
    let id = "org.wallpaper.processor.super-resolution";
    let database = open_database(root.path().into()).unwrap();
    database
        .set_setting(
            "image_processing.preferences",
            &json!({"activated":[id],"disabled":[]}).to_string(),
        )
        .unwrap();
    // There is deliberately no installed runtime and no API server.
    let original =
        DynamicImage::ImageRgba8(ImageBuffer::from_pixel(120, 80, Rgba([11, 22, 33, 255])));
    let input = root.path().join("source.png");
    original.save(&input).unwrap();
    let before = fs::read(&input).unwrap();
    let output = enhance(root.path(), id, "upscale-blur", &input, 60, 40).unwrap();
    assert_eq!(output.metadata["enhanced"], false);
    assert_eq!(
        read_image(&output.path).unwrap().to_rgba8(),
        original.to_rgba8()
    );
    assert!(!root.path().join("runtimes").exists());
    assert_eq!(before, fs::read(&input).unwrap());
    database
        .set_setting(
            "image_processing.preferences",
            &json!({"activated":[id],"disabled":[id]}).to_string(),
        )
        .unwrap();
    assert!(
        enhance(root.path(), id, "upscale-blur", &input, 60, 40)
            .err()
            .unwrap()
            .contains("disabled")
    );
}
#[test]
fn conservative_default_keeps_existing_texture_and_does_not_add_grain_to_smooth_images() {
    let source = DynamicImage::ImageRgba8(ImageBuffer::from_fn(16, 16, |x, y| {
        let value = if (x + y) % 2 == 0 { 100 } else { 156 };
        Rgba([value, value, value, 255])
    }));
    let smooth =
        DynamicImage::ImageRgba8(ImageBuffer::from_pixel(16, 16, Rgba([128, 128, 128, 255])));
    let retained = retain_texture(
        &source,
        smooth.clone(),
        Configuration::default().detail_strength,
    )
    .to_rgba8();
    assert!(retained.get_pixel(0, 0)[0] < 110 && retained.get_pixel(1, 0)[0] > 145);
    let unchanged = retain_texture(
        &smooth,
        smooth.clone(),
        Configuration::default().detail_strength,
    )
    .to_rgba8();
    assert!(
        unchanged
            .pixels()
            .all(|pixel| pixel.0 == [128, 128, 128, 255])
    );
}

#[test]
fn local_algorithms_do_not_claim_generative_outpaint_or_implicit_activation() {
    let root = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let package = super_resolution_package();
    wallpaper_plugin_registry::install_package(&package, &paths.plugins, &paths.temporary).unwrap();
    let id = "org.wallpaper.processor.super-resolution";
    let database = open_database(root.path().into()).unwrap();
    let inspected = execute(root.path().into(), id.into(), Command::Inspect).unwrap();
    assert_eq!(inspected["builtin_ready"], true);
    assert_eq!(inspected["inference_kind"], "spatial_algorithm");
    assert_eq!(inspected["outpaint_available"], false);
    let available = inspected["available_options"].as_array().unwrap();
    assert!(!available.iter().any(|v| v == "upscale-outpaint"));
    assert!(available.iter().any(|v| v == "upscale-blur"));
    // Reject inactive work before even trying to read the original file.
    let input = root.path().join("not-opened.png");
    assert!(
        enhance(root.path(), id, "upscale-blur", &input, 320, 180)
            .err()
            .unwrap()
            .contains("disabled")
    );
    assert!(!root.path().join("runtimes").exists());
    assert!(!paths.layout.cache.join("enhanced").exists());
    database
        .set_setting(
            "image_processing.preferences",
            &json!({"activated":[id],"disabled":[]}).to_string(),
        )
        .unwrap();
    for execution in [Execution::Builtin, Execution::Download, Execution::Import] {
        let config = Configuration {
            execution,
            model: "existing-user-model".into(),
            ..Configuration::default()
        };
        database
            .set_setting(&config_key(id), &serde_json::to_string(&config).unwrap())
            .unwrap();
        assert!(
            enhance(root.path(), id, "upscale-outpaint", &input, 320, 180)
                .err()
                .unwrap()
                .contains("generative outpainting")
        );
        assert_eq!(
            configuration(root.path(), id).unwrap().model,
            "existing-user-model"
        );
    }
    let config = Configuration::default();
    database
        .set_setting(&config_key(id), &serde_json::to_string(&config).unwrap())
        .unwrap();
    let probed = execute(root.path().into(), id.into(), Command::Probe).unwrap();
    assert_eq!(probed["outpaint_available"], false);
    assert_eq!(probed["backend"], "cpu_spatial");
    let portrait =
        DynamicImage::ImageRgba8(ImageBuffer::from_pixel(80, 120, Rgba([30, 70, 160, 255])));
    portrait.save(&input).unwrap();
    let before = fs::read(&input).unwrap();
    let out = enhance(root.path(), id, "upscale-blur", &input, 320, 180).unwrap();
    assert_eq!(out.metadata["enhanced"], true);
    assert_eq!(out.metadata["outpainted"], false);
    assert_eq!(before, fs::read(&input).unwrap());
    let cached_modified = fs::metadata(&out.path).unwrap().modified().unwrap();
    let hit = enhance(root.path(), id, "upscale-blur", &input, 320, 180).unwrap();
    assert_eq!(hit.path, out.path);
    assert_eq!(
        fs::metadata(&hit.path).unwrap().modified().unwrap(),
        cached_modified
    );
}

#[test]
fn outpaint_requires_explicit_api_opt_in() {
    let mut config = Configuration::default();
    assert!(require_mode(&config, EnhancementMode::Upscale).is_ok());
    assert!(require_mode(&config, EnhancementMode::Outpaint).is_err());
    config.execution = Execution::Api;
    assert!(require_mode(&config, EnhancementMode::Outpaint).is_err());
    config.outpaint = true;
    assert!(require_mode(&config, EnhancementMode::Outpaint).is_ok());
}

#[test]
fn api_outpaint_visibility_requires_explicit_configuration_and_matching_capability_probe() {
    let root = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let package = super_resolution_package();
    wallpaper_plugin_registry::install_package(&package, &paths.plugins, &paths.temporary).unwrap();
    let id = "org.wallpaper.processor.super-resolution";
    let database = open_database(root.path().into()).unwrap();
    let mut config = Configuration {
        execution: Execution::Api,
        endpoint: "http://127.0.0.1:1".into(),
        upscaler: "RealESRGAN".into(),
        inpaint_model: "inpaint model".into(),
        outpaint: true,
        ..Configuration::default()
    };
    for (selected, advertised, opted_in, expected) in [
        (false, true, true, false),
        (true, false, true, false),
        (true, true, false, false),
        (true, true, true, true),
    ] {
        config.outpaint = opted_in;
        database
            .set_setting(&config_key(id), &serde_json::to_string(&config).unwrap())
            .unwrap();
        save_probe_with_db(
            &database,
            id,
            &config,
            &json!({
                "selected_upscaler_available": selected, "outpaint_available": advertised,
            }),
        )
        .unwrap();
        let inspected = execute(root.path().into(), id.into(), Command::Inspect).unwrap();
        assert_eq!(inspected["outpaint_available"], expected);
        assert_eq!(
            inspected["available_options"]
                .as_array()
                .unwrap()
                .iter()
                .any(|v| v == "upscale-outpaint"),
            expected
        );
    }
    // Changing backend invalidates the probe fingerprint; no implicit neural fallback.
    config.execution = Execution::Import;
    database
        .set_setting(&config_key(id), &serde_json::to_string(&config).unwrap())
        .unwrap();
    let inspected = execute(root.path().into(), id.into(), Command::Inspect).unwrap();
    assert!(inspected["probe"].is_null());
    assert_eq!(inspected["outpaint_available"], false);
}
