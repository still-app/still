//! Driver discovery is separate from model compatibility. Vulkan ordinals are
//! never assumed to match NCNN's private device order.
use ash::{Entry, vk};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, ffi::CStr};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Device {
    pub fingerprint: String,
    pub name: String,
    pub kind: String,
    pub vendor_id: u32,
    pub device_id: u32,
    pub driver_version: u32,
    pub device_uuid: String,
    pub driver_uuid: String,
    pub memory_bytes: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Binding {
    pub runtime_id: u32,
    pub device: Device,
    pub inventory_fingerprint: String,
    pub runtime_sha256: String,
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

pub fn inventory_fingerprint(devices: &[Device]) -> String {
    format!("{:x}", Sha256::digest(serde_json::to_vec(devices).unwrap()))
}

pub fn enumerate() -> Result<Vec<Device>, String> {
    // Load the OS Vulkan loader on demand; no SDK, linked Vulkan dependency,
    // logical device, queue, command buffer or model allocation is required.
    let entry = unsafe { Entry::load() }
        .map_err(|_| "No usable system Vulkan loader; neural GPU enhancement is unavailable")?;
    let version = unsafe { entry.try_enumerate_instance_version() }
        .map_err(|error| format!("Could not query Vulkan loader: {error}"))?
        .unwrap_or(vk::API_VERSION_1_0);
    if version < vk::API_VERSION_1_1 {
        return Err(
            "Vulkan 1.1 is required to bind a tested device to its hardware/driver identity".into(),
        );
    }
    let app = vk::ApplicationInfo::default().api_version(vk::API_VERSION_1_1);
    let create = vk::InstanceCreateInfo::default().application_info(&app);
    let instance = unsafe { entry.create_instance(&create, None) }
        .map_err(|error| format!("Could not create a Vulkan discovery instance: {error}"))?;
    struct Instance(ash::Instance);
    impl Drop for Instance {
        fn drop(&mut self) {
            unsafe { self.0.destroy_instance(None) };
        }
    }
    let instance = Instance(instance);
    let handles = unsafe { instance.0.enumerate_physical_devices() }
        .map_err(|error| format!("Could not enumerate Vulkan devices: {error}"))?;
    if handles.len() > 32 {
        return Err("Vulkan device inventory exceeds the supported discovery bound".into());
    }
    let mut devices = Vec::new();
    for handle in handles {
        let basic = unsafe { instance.0.get_physical_device_properties(handle) };
        // CPU/software Vulkan implementations are not advertised as GPU or as
        // a neural CPU backend. Older drivers lack the identity query we need.
        let kind = match basic.device_type {
            vk::PhysicalDeviceType::DISCRETE_GPU => "discrete_gpu",
            vk::PhysicalDeviceType::INTEGRATED_GPU => "integrated_gpu",
            vk::PhysicalDeviceType::VIRTUAL_GPU => "virtual_gpu",
            _ => continue,
        };
        if basic.api_version < vk::API_VERSION_1_1 {
            continue;
        }
        let mut identity = vk::PhysicalDeviceIDProperties::default();
        let mut properties = vk::PhysicalDeviceProperties2::default().push_next(&mut identity);
        unsafe {
            instance
                .0
                .get_physical_device_properties2(handle, &mut properties)
        };
        if identity.device_uuid == [0; 16] || identity.driver_uuid == [0; 16] {
            continue;
        }
        let memory = unsafe { instance.0.get_physical_device_memory_properties(handle) };
        let memory_bytes = memory.memory_heaps[..memory.memory_heap_count as usize]
            .iter()
            .filter(|heap| heap.flags.contains(vk::MemoryHeapFlags::DEVICE_LOCAL))
            .map(|heap| heap.size)
            .sum();
        let name = unsafe { CStr::from_ptr(basic.device_name.as_ptr()) }
            .to_string_lossy()
            .into_owned();
        let mut device = Device {
            fingerprint: String::new(),
            name,
            kind: kind.into(),
            vendor_id: basic.vendor_id,
            device_id: basic.device_id,
            driver_version: basic.driver_version,
            device_uuid: hex(&identity.device_uuid),
            driver_uuid: hex(&identity.driver_uuid),
            memory_bytes,
        };
        device.fingerprint = format!("{:x}", Sha256::digest(serde_json::to_vec(&device).unwrap()));
        devices.push(device);
    }
    if devices.is_empty() {
        return Err("No hardware Vulkan GPU with a usable device/driver identity was found".into());
    }
    Ok(devices)
}

pub fn runtime_names(diagnostic: &str) -> BTreeMap<u32, String> {
    let mut devices = BTreeMap::new();
    for line in diagnostic.lines() {
        let Some((identity, rest)) = line.strip_prefix('[').and_then(|v| v.split_once(']')) else {
            continue;
        };
        if !rest.trim_start().starts_with("queueC=") {
            continue;
        }
        let Some((id, name)) = identity.split_once(' ') else {
            continue;
        };
        if let Ok(id) = id.parse::<u32>()
            && devices.len() < 32
        {
            devices.insert(id, name.to_string());
        }
    }
    devices
}

pub fn map_runtime(
    id: u32,
    names: &BTreeMap<u32, String>,
    devices: &[Device],
) -> Result<Device, String> {
    let name = names
        .get(&id)
        .ok_or("The runtime did not identify the selected Vulkan device")?;
    let matches: Vec<_> = devices
        .iter()
        .filter(|device| &device.name == name)
        .collect();
    let first = matches
        .first()
        .ok_or("The runtime GPU has no matching system Vulkan identity")?;
    if matches
        .iter()
        .any(|device| device.fingerprint != first.fingerprint)
    {
        return Err(format!(
            "The runtime cannot distinguish multiple devices named {name}; selection cannot be bound safely"
        ));
    }
    Ok((*first).clone())
}

#[cfg(test)]
#[path = "devices_tests.rs"]
mod tests;

/// Pure OS hardware output parsers shared by `hardware.rs` and unit tests.
pub mod parsers {
    use super::super::hardware::{AcceleratorDevice, AcceleratorKind};
    use std::collections::BTreeSet;

    pub fn vendor_name_from_pci_id(vendor_id: u32) -> &'static str {
        match vendor_id {
            0x10de => "NVIDIA",
            0x1002 => "AMD",
            0x8086 => "Intel",
            0x106b => "Apple",
            0x5143 => "Qualcomm",
            0x13b5 => "ARM",
            0x1ae0 | 0x1ac1 => "Google",
            _ => "Unknown",
        }
    }

    #[allow(dead_code)]
    pub fn parse_linux_cpuinfo(content: &str) -> Option<String> {
        for prefix in ["model name", "Model", "Hardware"] {
            for line in content.lines() {
                if let Some((k, v)) = line.split_once(':')
                    && k.trim().eq_ignore_ascii_case(prefix)
                    && !v.trim().is_empty()
                {
                    return Some(v.trim().to_string());
                }
            }
        }
        None
    }

    #[allow(dead_code)]
    pub fn parse_drm_vendor_device(
        card: &str,
        vendor_hex: &str,
        device_hex: &str,
        has_kfd: bool,
    ) -> Option<AcceleratorDevice> {
        let vid = u32::from_str_radix(vendor_hex.trim().trim_start_matches("0x"), 16).ok()?;
        let did = u32::from_str_radix(device_hex.trim().trim_start_matches("0x"), 16).ok()?;
        let vendor = vendor_name_from_pci_id(vid);
        let api = if vid == 0x1002 && has_kfd {
            "drm_rocm"
        } else {
            "drm"
        };
        Some(
            AcceleratorDevice::new(
                format!("gpu:drm:{card}:{vid:04x}:{did:04x}"),
                AcceleratorKind::Gpu,
                format!("{vendor} GPU [{vid:04x}:{did:04x}]"),
                vendor,
                api,
            )
            .discrete(matches!(vid, 0x10de | 0x1002)),
        )
    }

    #[allow(dead_code)]
    pub fn parse_linux_accel_entry(name: &str, uevent: &str) -> Option<AcceleratorDevice> {
        let lower = uevent.to_ascii_lowercase();
        let (label, vendor, driver) = if lower.contains("intel_vpu") {
            ("Intel AI Boost NPU", "Intel", "intel_vpu")
        } else if lower.contains("amdxdna") {
            ("AMD XDNA Ryzen AI NPU", "AMD", "amdxdna")
        } else if lower.contains("qaic") {
            ("Qualcomm Cloud AI Accelerator", "Qualcomm", "qaic")
        } else if lower.contains("habanalabs") {
            ("Intel Gaudi AI Accelerator", "Intel", "habanalabs")
        } else if !uevent.trim().is_empty() {
            ("Linux Compute Accelerator", "Unknown", "accel")
        } else {
            return None;
        };
        Some(AcceleratorDevice::new(
            format!("npu:{driver}:{name}"),
            AcceleratorKind::Npu,
            format!("{label} ({name})"),
            vendor,
            driver,
        ))
    }

    #[allow(dead_code)]
    pub fn parse_usb_tpu_ids(vid: &str, pid: &str) -> Option<AcceleratorDevice> {
        let v = vid.trim().trim_start_matches("0x").to_ascii_lowercase();
        let p = pid.trim().trim_start_matches("0x").to_ascii_lowercase();
        matches!(
            (v.as_str(), p.as_str()),
            ("1a6e", "089a") | ("18d1", "9302")
        )
        .then(|| {
            AcceleratorDevice::new(
                format!("tpu:coral_usb:{v}:{p}"),
                AcceleratorKind::Tpu,
                "Google Coral USB Accelerator",
                "Google",
                "edgetpu",
            )
            .discrete(true)
        })
    }

    #[allow(dead_code)]
    pub fn parse_pci_tpu_ids(vendor: &str, device: &str) -> Option<AcceleratorDevice> {
        let v = vendor.trim().trim_start_matches("0x").to_ascii_lowercase();
        let d = device.trim().trim_start_matches("0x").to_ascii_lowercase();
        (v == "1ae0" || (v == "1ac1" && d == "089a")).then(|| {
            AcceleratorDevice::new(
                format!("tpu:coral_pci:{v}:{d}"),
                AcceleratorKind::Tpu,
                "Google Coral Edge TPU (PCIe/M.2)",
                "Google",
                "edgetpu",
            )
            .discrete(true)
        })
    }

    #[allow(dead_code)]
    pub fn parse_windows_pnp_accelerators(
        all_pnp_ids: &[String],
        compute_class_ids: &[String],
    ) -> (Vec<AcceleratorDevice>, Vec<AcceleratorDevice>) {
        type Rule = (
            &'static [&'static str],
            AcceleratorKind,
            &'static str,
            &'static str,
            &'static str,
            &'static str,
            bool,
        );
        const RULES: &[Rule] = &[
            (
                &[
                    "VEN_8086&DEV_7D1D",
                    "VEN_8086&DEV_643E",
                    "VEN_8086&DEV_AD1D",
                    "VEN_8086&DEV_B03E",
                ],
                AcceleratorKind::Npu,
                "npu:intel_vpu",
                "Intel AI Boost NPU",
                "Intel",
                "openvino_npu",
                false,
            ),
            (
                &[
                    "VEN_1022&DEV_1502",
                    "VEN_1022&DEV_17F0",
                    "VEN_1022&DEV_17F1",
                ],
                AcceleratorKind::Npu,
                "npu:amdxdna",
                "AMD Ryzen AI XDNA NPU",
                "AMD",
                "amdxdna",
                false,
            ),
            (
                &["VID_1A6E&PID_089A", "VID_18D1&PID_9302"],
                AcceleratorKind::Tpu,
                "tpu:coral_usb",
                "Google Coral USB Accelerator",
                "Google",
                "edgetpu",
                true,
            ),
            (
                &["VEN_1AC1&DEV_089A", "VEN_1AE0&DEV_"],
                AcceleratorKind::Tpu,
                "tpu:coral_pci",
                "Google Coral Edge TPU (PCIe/M.2)",
                "Google",
                "edgetpu",
                true,
            ),
        ];
        let (mut npus, mut tpus) = (Vec::new(), Vec::new());
        let compute: BTreeSet<String> = compute_class_ids
            .iter()
            .map(|s| s.to_ascii_uppercase())
            .collect();
        for raw in all_pnp_ids {
            let up = raw.to_ascii_uppercase();
            let sid = sanitize_id(&up);
            if let Some(&(_, kind, pfx, name, vendor, api, discrete)) =
                RULES.iter().find(|r| r.0.iter().any(|p| up.contains(p)))
            {
                let dev = AcceleratorDevice::new(format!("{pfx}:{sid}"), kind, name, vendor, api)
                    .discrete(discrete);
                if kind == AcceleratorKind::Tpu {
                    tpus.push(dev);
                } else {
                    npus.push(dev);
                }
            } else if (up.contains("QCOM") || up.contains("VEN_5143&DEV_"))
                && (up.contains("NSP")
                    || up.contains("HEXAGON")
                    || up.contains("NPU")
                    || compute.contains(&up))
            {
                npus.push(AcceleratorDevice::new(
                    format!("npu:hexagon:{sid}"),
                    AcceleratorKind::Npu,
                    "Qualcomm Hexagon NPU",
                    "Qualcomm",
                    "qnn_hexagon",
                ));
            } else if compute.contains(&up) {
                let label = up.split('\\').take(2).collect::<Vec<_>>().join("\\");
                npus.push(AcceleratorDevice::new(
                    format!("npu:win_compute:{sid}"),
                    AcceleratorKind::Npu,
                    format!("Compute Accelerator ({})", &label[..label.len().min(40)]),
                    "Unknown",
                    "directml_npu",
                ));
            }
        }
        (npus, tpus)
    }

    #[allow(dead_code)]
    pub fn parse_macos_displays(profiler_output: &str) -> Vec<AcceleratorDevice> {
        let mut gpus = Vec::new();
        let (mut name, mut vendor, mut metal) = (None::<String>, String::from("Apple"), false);
        let flush = |gpus: &mut Vec<AcceleratorDevice>,
                     n: &mut Option<String>,
                     v: &mut String,
                     m: &mut bool| {
            if let Some(chip) = n.take()
                && *m
            {
                let lower = chip.to_ascii_lowercase();
                let discrete = !lower.contains("apple m") && !lower.contains("intel");
                gpus.push(
                    AcceleratorDevice::new(
                        format!("gpu:metal:{}", sanitize_id(&chip)),
                        AcceleratorKind::Gpu,
                        chip,
                        v.clone(),
                        "metal",
                    )
                    .discrete(discrete),
                );
            }
            *v = "Apple".into();
            *m = false;
        };
        for line in profiler_output.lines() {
            let t = line.trim();
            if let Some(v) = t.strip_prefix("Chipset Model:") {
                flush(&mut gpus, &mut name, &mut vendor, &mut metal);
                name = Some(v.trim().to_string());
            } else if let Some(v) = t.strip_prefix("Vendor:") {
                vendor = v.trim().to_string();
            } else if let Some(v) = t.strip_prefix("Metal Support:") {
                metal = v.to_ascii_lowercase().contains("metal");
            }
        }
        flush(&mut gpus, &mut name, &mut vendor, &mut metal);
        gpus
    }

    #[allow(dead_code)]
    pub fn parse_macos_ane(is_arm64: bool, ioreg_output: &str) -> Option<AcceleratorDevice> {
        (is_arm64 || ioreg_output.contains("AppleH11ANEInterface")).then(|| {
            AcceleratorDevice::new(
                "npu:apple_ane".into(),
                AcceleratorKind::Npu,
                "Apple Neural Engine",
                "Apple",
                "coreml_ane",
            )
        })
    }

    #[allow(dead_code)]
    pub fn parse_macos_usb_tpu(ioreg_output: &str) -> Vec<AcceleratorDevice> {
        let l = ioreg_output.to_ascii_lowercase();
        if (l.contains("0x1a6e") && l.contains("0x089a"))
            || (l.contains("0x18d1") && l.contains("0x9302"))
            || (l.contains("6766") && l.contains("2202"))
            || (l.contains("6353") && l.contains("37634"))
        {
            vec![
                AcceleratorDevice::new(
                    "tpu:coral_usb:macos".into(),
                    AcceleratorKind::Tpu,
                    "Google Coral USB Accelerator",
                    "Google",
                    "edgetpu",
                )
                .discrete(true),
            ]
        } else {
            Vec::new()
        }
    }

    fn sanitize_id(input: &str) -> String {
        input
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
            .take(32)
            .collect::<String>()
            .to_ascii_lowercase()
    }
}
