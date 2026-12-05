use super::*;

fn device(name: &str, fingerprint: &str) -> Device {
    Device {
        name: name.into(),
        fingerprint: fingerprint.into(),
        kind: "discrete_gpu".into(),
        vendor_id: 1,
        device_id: 2,
        driver_version: 3,
        device_uuid: "uuid".into(),
        driver_uuid: "driver".into(),
        memory_bytes: 1024,
    }
}

#[test]
fn native_ordinals_are_mapped_by_identity_not_assumed_to_match_loader_order() {
    let hardware = vec![device("Integrated", "i"), device("Discrete", "d")];
    let names = runtime_names(
        "[0 Discrete]  queueC=1[1]\n[1 Integrated] queueC=0[1]\n[0 Discrete] bugsbn1=0\n",
    );
    assert_eq!(map_runtime(0, &names, &hardware).unwrap().fingerprint, "d");
    assert_eq!(map_runtime(1, &names, &hardware).unwrap().fingerprint, "i");
    assert!(map_runtime(2, &names, &hardware).is_err());
}

#[test]
fn identical_names_with_different_hardware_or_drivers_are_not_guessed() {
    let names = runtime_names("[0 Same GPU] queueC=0[1]\n");
    assert!(
        map_runtime(
            0,
            &names,
            &[device("Same GPU", "one"), device("Same GPU", "two")]
        )
        .is_err()
    );
    assert!(
        map_runtime(
            0,
            &names,
            &[device("Same GPU", "one"), device("Same GPU", "one")]
        )
        .is_ok()
    );
    assert!(map_runtime(0, &names, &[device("Different GPU", "one")]).is_err());
}

#[test]
fn driver_replacement_and_inventory_reordering_invalidate_a_saved_binding() {
    let first = device("One", "one");
    let second = device("Two", "two");
    assert_ne!(
        inventory_fingerprint(&[first.clone(), second.clone()]),
        inventory_fingerprint(&[second.clone(), first.clone()])
    );
    let mut changed = first.clone();
    changed.driver_uuid = "new-driver".into();
    assert_ne!(
        inventory_fingerprint(&[first]),
        inventory_fingerprint(&[changed])
    );
}

#[test]
fn runtime_inventory_parser_is_bounded_and_only_accepts_device_headers() {
    let fake = (0..100)
        .map(|id| format!("[{id} GPU] queueC=0[1]\n"))
        .collect::<String>();
    assert_eq!(runtime_names(&fake).len(), 32);
    assert!(runtime_names("[-1 CPU] queueC=0[1]\n[1 GPU] arbitrary log\n").is_empty());
    assert!(super::super::native_process::require_inventory_protocol(&"0".repeat(64)).is_err());
}

#[test]
fn saved_neural_device_selection_invalidates_probe_but_image_preferences_do_not() {
    use super::super::{Configuration, Execution, fingerprint};
    let mut config: Configuration = serde_json::from_value(serde_json::json!({
        "execution":"import", "model":"imported-model"
    }))
    .unwrap();
    assert!(matches!(config.execution, Execution::Import));
    assert_eq!(config.vulkan_device, None);
    assert!(config.vulkan_fingerprint.is_empty());
    let automatic = fingerprint(&config).unwrap();
    config.detail_strength = 0.75;
    config.prompt = "preserve original textures".into();
    assert_eq!(automatic, fingerprint(&config).unwrap());
    config.vulkan_fingerprint = "a".repeat(64);
    let selected = fingerprint(&config).unwrap();
    assert_ne!(automatic, selected);
    config.vulkan_fingerprint = "b".repeat(64);
    assert_ne!(selected, fingerprint(&config).unwrap());
}

#[test]
fn actual_forward_output_is_rejected_if_the_bound_runtime_device_changes() {
    use super::super::{local_devices, native_process::Outcome};
    let binding = Binding {
        runtime_id: 2,
        device: device("Selected GPU", "selected"),
        inventory_fingerprint: "inventory".into(),
        runtime_sha256: "runtime".into(),
    };
    let mut output = Outcome {
        success: true,
        diagnostics: "[2 Selected GPU] queueC=0[1]\n".into(),
        elapsed_ms: 1,
        observed_peak_process_memory_bytes: None,
    };
    assert!(local_devices::verify_run(&output, &binding).is_ok());
    output.diagnostics = "[2 Another GPU] queueC=0[1]\n".into();
    assert!(local_devices::verify_run(&output, &binding).is_err());
    output.diagnostics = "[0 Selected GPU] queueC=0[1]\n".into();
    assert!(local_devices::verify_run(&output, &binding).is_err());
}

fn super_resolution_package() -> std::path::PathBuf {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    let dist = root.join("../../dist/plugins/org.wallpaper.processor.super-resolution");
    if dist.is_dir() {
        dist
    } else {
        root.join("../../apps/wallpaper-flutter/assets/bundled-plugins/org.wallpaper.processor.super-resolution")
    }
}

#[test]
fn devices_command_always_succeeds_and_reports_hardware_and_auto_fallback() {
    use super::super::{
        AcceleratorPreference, Command, Configuration, Execution, enhance, execute, open_database,
    };
    use image::{DynamicImage, ImageBuffer, Rgba};

    let root = tempfile::tempdir().unwrap();
    let paths = wallpaper_core::PortablePaths::from_root(root.path());
    paths.ensure_layout().unwrap();
    let package = super_resolution_package();
    wallpaper_plugin_registry::install_package(&package, &paths.plugins, &paths.temporary).unwrap();
    let id = "org.wallpaper.processor.super-resolution";

    let detected = execute(root.path().into(), id.into(), Command::Devices).unwrap();
    assert_eq!(detected["tested"], false);
    assert!(
        detected["hardware"]["cpu"]["logical_cores"]
            .as_u64()
            .unwrap_or(0)
            >= 1
    );
    assert!(detected["recommended"]["backend"].is_string());
    assert!(detected["devices"].is_array());

    let inspected = execute(root.path().into(), id.into(), Command::Inspect).unwrap();
    assert!(inspected["hardware"]["cpu"]["brand"].is_string());
    assert!(inspected["active_backend"].is_string());
    assert!(inspected["active_accelerator"].is_string());

    // Download mode with Auto accelerator and no explicit GPU falls back cleanly to CPU spatial.
    let db = open_database(root.path().into()).unwrap();
    db.set_setting(
        "image_processing.preferences",
        &serde_json::json!({"activated": [id], "disabled": []}).to_string(),
    )
    .unwrap();
    let config = Configuration {
        execution: Execution::Download,
        accelerator: AcceleratorPreference::Auto,
        model: "realesrgan-x4plus".into(),
        ..Default::default()
    };
    execute(
        root.path().into(),
        id.into(),
        Command::Configure {
            config,
            secret: None,
        },
    )
    .unwrap();
    let input = root.path().join("small.png");
    DynamicImage::ImageRgba8(ImageBuffer::from_pixel(32, 32, Rgba([40, 80, 120, 255])))
        .save(&input)
        .unwrap();
    let result = enhance(root.path(), id, "upscale-blur", &input, 128, 128).unwrap();
    assert_eq!(result.metadata["active_backend"], "cpu_spatial");
    assert_eq!(result.metadata["active_accelerator"], "cpu");
    assert!(result.metadata["fallback_reason"].is_string());
}

#[test]
fn hardware_parsers_detect_windows_linux_macos_accelerators() {
    use super::super::hardware::*;
    let hw = detect();
    assert!(!hw.cpu.brand.is_empty());
    assert!(hw.cpu.logical_cores >= 1);
    assert!(hw.has_kind(AcceleratorKind::Cpu));

    let pnp = vec![
        r"PCI\VEN_8086&DEV_7D1D&SUBSYS_12345678\3&11583659&0&58".into(),
        r"PCI\VEN_1022&DEV_17F0&SUBSYS_00000000\4&1".into(),
        r"ACPI\QCOM0C0A\0".into(),
        r"USB\VID_18D1&PID_9302\0001".into(),
        r"PCI\VEN_1AC1&DEV_089A&SUBSYS_089A1AC1\4&2".into(),
        r"PCI\VEN_9999&DEV_0001\0".into(),
    ];
    let compute = vec![r"ACPI\QCOM0C0A\0".into(), r"PCI\VEN_9999&DEV_0001\0".into()];
    let (npus, tpus) = parse_windows_pnp_accelerators(&pnp, &compute);
    assert_eq!(npus.len(), 4);
    assert_eq!(tpus.len(), 2);
    assert!(npus.iter().any(|d| d.name.contains("Intel AI Boost")));
    assert!(npus.iter().any(|d| d.name.contains("AMD Ryzen AI")));
    assert!(npus.iter().any(|d| d.name.contains("Qualcomm Hexagon")));
    assert!(tpus.iter().any(|d| d.id.contains("coral_usb")));
    assert!(tpus.iter().any(|d| d.id.contains("coral_pci")));

    assert_eq!(
        parse_linux_cpuinfo("processor\t: 0\nmodel name\t: AMD Ryzen 9 7950X\n").as_deref(),
        Some("AMD Ryzen 9 7950X")
    );
    let gpu = parse_drm_vendor_device("card0", "0x1002\n", "0x744c\n", true).unwrap();
    assert_eq!(
        (
            gpu.vendor.as_str(),
            gpu.driver_or_api.as_str(),
            gpu.discrete
        ),
        ("AMD", "drm_rocm", true)
    );
    let npu = parse_linux_accel_entry("accel0", "DRIVER=intel_vpu\n").unwrap();
    assert_eq!(
        (npu.vendor.as_str(), npu.kind),
        ("Intel", AcceleratorKind::Npu)
    );
    assert!(parse_usb_tpu_ids("1a6e\n", "089a\n").is_some());
    assert!(parse_pci_tpu_ids("0x1ae0\n", "0x0001\n").is_some());
    assert!(parse_usb_tpu_ids("046d", "c52b").is_none());

    let sp = "Graphics/Displays:\n  Apple M3 Max:\n    Chipset Model: Apple M3 Max\n    Vendor: Apple (0x106b)\n    Metal Support: Metal 3\n";
    let gpus = parse_macos_displays(sp);
    assert_eq!(gpus.len(), 1);
    assert_eq!(gpus[0].driver_or_api, "metal");
    assert_eq!(
        parse_macos_ane(true, "").unwrap().name,
        "Apple Neural Engine"
    );
    assert_eq!(
        parse_macos_usb_tpu("\"idVendor\" = 0x18d1\n\"idProduct\" = 0x9302").len(),
        1
    );
}

#[test]
#[ignore = "requires an explicitly supplied disposable profile and prepared neural model"]
fn live_vulkan_device_selection_and_neural_output() {
    use super::super::{self as enhancement, Command, configuration, execute, jobs, open_database};
    let root = std::path::PathBuf::from(
        std::env::var("STILL_ENHANCEMENT_LIVE_ROOT").expect("disposable live profile required"),
    );
    let id = "org.wallpaper.processor.super-resolution";
    let hardware = enumerate().unwrap();
    let detected = execute(root.clone(), id.into(), Command::Devices).unwrap();
    assert_eq!(detected["tested"], false);
    assert!(jobs::status(&root, id, false).is_null());
    let mut config = configuration(&root, id).unwrap();
    assert!(matches!(
        config.execution,
        enhancement::Execution::Import | enhancement::Execution::Download
    ));
    let database = open_database(root.clone()).unwrap();
    database
        .set_setting(
            "image_processing.preferences",
            &serde_json::json!({"activated":[id],"disabled":[]}).to_string(),
        )
        .unwrap();
    let input = root.join("device-test-input.png");
    image::ImageBuffer::from_fn(32, 32, |x, y| {
        image::Rgb([(x * 8) as u8, (y * 8) as u8, 128u8])
    })
    .save(&input)
    .unwrap();
    let mut report = Vec::new();
    for fingerprint in std::iter::once(String::new())
        .chain(hardware.iter().map(|device| device.fingerprint.clone()))
    {
        config.vulkan_device = None;
        config.vulkan_fingerprint = fingerprint.clone();
        execute(
            root.clone(),
            id.into(),
            Command::Configure {
                config: config.clone(),
                secret: None,
            },
        )
        .unwrap();
        let started = std::time::Instant::now();
        match execute(root.clone(), id.into(), Command::Probe) {
            Ok(probe) => {
                let result =
                    enhancement::enhance(&root, id, "upscale-blur", &input, 128, 128).unwrap();
                let output = image::open(&result.path).unwrap();
                assert_eq!((output.width(), output.height()), (128, 128));
                assert_eq!(
                    result.metadata["inference_device"]["device"]["fingerprint"],
                    probe["device_binding"]["device"]["fingerprint"]
                );
                if !fingerprint.is_empty() {
                    assert_eq!(
                        probe["device_binding"]["device"]["fingerprint"],
                        fingerprint
                    );
                }
                report.push(serde_json::json!({"selection":fingerprint,"probe":probe,"metadata":result.metadata,"output":result.path,"elapsed_ms":started.elapsed().as_millis()}));
            }
            Err(reason) => {
                assert!(
                    !fingerprint.is_empty(),
                    "automatic path must find a tested GPU: {reason}"
                );
                let inspected = execute(root.clone(), id.into(), Command::Inspect).unwrap();
                assert!(inspected["probe"].is_null());
                assert!(
                    inspected["available_options"]
                        .as_array()
                        .unwrap()
                        .is_empty()
                );
                report.push(serde_json::json!({"selection":fingerprint,"unsupported":reason}));
            }
        }
        assert!(jobs::status(&root, id, false).is_null());
    }
    std::fs::write(
        root.join("device-live-report.json"),
        serde_json::to_vec_pretty(&report).unwrap(),
    )
    .unwrap();
}
