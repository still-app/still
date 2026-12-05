//! Driver discovery is separate from model compatibility. Vulkan ordinals are
//! never assumed to match NCNN's private device order.
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, ffi::CStr, ptr};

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

/// Minimal runtime-loaded Vulkan 1.1 surface (`vulkan-1.dll` / `libvulkan.so.1` / `libvulkan.dylib`),
/// avoiding ~65 MB of static `ash` bindings for device inventory alone.
mod vk_loader {
    use std::ffi::{c_char, c_void};
    use std::ptr;

    pub const API_VERSION_1_0: u32 = 1 << 22;
    pub const API_VERSION_1_1: u32 = (1 << 22) | (1 << 12);
    pub const STRUCTURE_TYPE_APPLICATION_INFO: i32 = 0;
    pub const STRUCTURE_TYPE_INSTANCE_CREATE_INFO: i32 = 1;
    pub const STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2: i32 = 1_000_059_001;
    pub const STRUCTURE_TYPE_PHYSICAL_DEVICE_ID_PROPERTIES: i32 = 1_000_071_004;
    pub const PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: i32 = 1;
    pub const PHYSICAL_DEVICE_TYPE_DISCRETE_GPU: i32 = 2;
    pub const PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU: i32 = 3;
    pub const MEMORY_HEAP_DEVICE_LOCAL_BIT: u32 = 1;

    pub type VkInstance = *mut c_void;
    pub type VkPhysicalDevice = *mut c_void;
    pub type VkResult = i32;

    #[repr(C)]
    pub struct VkApplicationInfo {
        pub s_type: i32,
        pub p_next: *const c_void,
        pub p_application_name: *const c_char,
        pub application_version: u32,
        pub p_engine_name: *const c_char,
        pub engine_version: u32,
        pub api_version: u32,
    }

    #[repr(C)]
    pub struct VkInstanceCreateInfo {
        pub s_type: i32,
        pub p_next: *const c_void,
        pub flags: u32,
        pub p_application_info: *const VkApplicationInfo,
        pub enabled_layer_count: u32,
        pub pp_enabled_layer_names: *const *const c_char,
        pub enabled_extension_count: u32,
        pub pp_enabled_extension_names: *const *const c_char,
    }

    #[repr(C)]
    pub struct VkPhysicalDeviceProperties {
        pub api_version: u32,
        pub driver_version: u32,
        pub vendor_id: u32,
        pub device_id: u32,
        pub device_type: i32,
        pub device_name: [c_char; 256],
        pub pipeline_cache_uuid: [u8; 16],
        // 8-byte aligned storage exceeding sizeof(VkPhysicalDeviceLimits + VkPhysicalDeviceSparseProperties).
        pub _limits_and_sparse: [u64; 96],
    }

    #[repr(C)]
    pub struct VkPhysicalDeviceProperties2 {
        pub s_type: i32,
        pub p_next: *mut c_void,
        pub properties: VkPhysicalDeviceProperties,
    }

    #[repr(C)]
    pub struct VkPhysicalDeviceIDProperties {
        pub s_type: i32,
        pub p_next: *mut c_void,
        pub device_uuid: [u8; 16],
        pub driver_uuid: [u8; 16],
        pub device_luid: [u8; 8],
        pub device_node_mask: u32,
        pub device_luid_valid: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub struct VkMemoryType {
        pub property_flags: u32,
        pub heap_index: u32,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub struct VkMemoryHeap {
        pub size: u64,
        pub flags: u32,
    }

    #[repr(C)]
    pub struct VkPhysicalDeviceMemoryProperties {
        pub memory_type_count: u32,
        pub memory_types: [VkMemoryType; 32],
        pub memory_heap_count: u32,
        pub memory_heaps: [VkMemoryHeap; 16],
    }

    pub type PfnGetInstanceProcAddr =
        unsafe extern "system" fn(VkInstance, *const c_char) -> *const c_void;
    pub type PfnEnumerateInstanceVersion = unsafe extern "system" fn(*mut u32) -> VkResult;
    pub type PfnCreateInstance = unsafe extern "system" fn(
        *const VkInstanceCreateInfo,
        *const c_void,
        *mut VkInstance,
    ) -> VkResult;
    pub type PfnDestroyInstance = unsafe extern "system" fn(VkInstance, *const c_void);
    pub type PfnEnumeratePhysicalDevices =
        unsafe extern "system" fn(VkInstance, *mut u32, *mut VkPhysicalDevice) -> VkResult;
    pub type PfnGetPhysicalDeviceProperties =
        unsafe extern "system" fn(VkPhysicalDevice, *mut VkPhysicalDeviceProperties);
    pub type PfnGetPhysicalDeviceProperties2 =
        unsafe extern "system" fn(VkPhysicalDevice, *mut VkPhysicalDeviceProperties2);
    pub type PfnGetPhysicalDeviceMemoryProperties =
        unsafe extern "system" fn(VkPhysicalDevice, *mut VkPhysicalDeviceMemoryProperties);

    pub struct VulkanLib {
        handle: *mut c_void,
        pub get_instance_proc_addr: PfnGetInstanceProcAddr,
    }

    impl VulkanLib {
        pub fn load() -> Result<Self, ()> {
            let candidates: &[&[u8]] = if cfg!(target_os = "windows") {
                &[b"vulkan-1.dll\0"]
            } else if cfg!(target_os = "macos") {
                &[
                    b"libvulkan.dylib\0",
                    b"libvulkan.1.dylib\0",
                    b"libMoltenVK.dylib\0",
                ]
            } else {
                &[b"libvulkan.so.1\0", b"libvulkan.so\0"]
            };
            for candidate in candidates {
                let handle = unsafe { open_lib(candidate.as_ptr().cast()) };
                if handle.is_null() {
                    continue;
                }
                let sym = unsafe { lookup_sym(handle, c"vkGetInstanceProcAddr".as_ptr()) };
                if !sym.is_null() {
                    let get_instance_proc_addr: PfnGetInstanceProcAddr =
                        unsafe { std::mem::transmute(sym) };
                    return Ok(Self {
                        handle,
                        get_instance_proc_addr,
                    });
                }
                unsafe { close_lib(handle) };
            }
            Err(())
        }

        pub unsafe fn proc_addr(&self, instance: VkInstance, name: &[u8]) -> Option<*const c_void> {
            let ptr = unsafe { (self.get_instance_proc_addr)(instance, name.as_ptr().cast()) };
            if ptr.is_null() { None } else { Some(ptr) }
        }
    }

    impl Drop for VulkanLib {
        fn drop(&mut self) {
            if !self.handle.is_null() {
                unsafe { close_lib(self.handle) };
                self.handle = ptr::null_mut();
            }
        }
    }

    pub struct VulkanInstance {
        pub handle: VkInstance,
        pub destroy: PfnDestroyInstance,
    }

    impl Drop for VulkanInstance {
        fn drop(&mut self) {
            if !self.handle.is_null() {
                unsafe { (self.destroy)(self.handle, ptr::null()) };
                self.handle = ptr::null_mut();
            }
        }
    }

    #[cfg(target_os = "windows")]
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LoadLibraryA(lp_lib_file_name: *const c_char) -> *mut c_void;
        fn GetProcAddress(h_module: *mut c_void, lp_proc_name: *const c_char) -> *mut c_void;
        fn FreeLibrary(h_lib_module: *mut c_void) -> i32;
    }

    #[cfg(target_os = "windows")]
    unsafe fn open_lib(name: *const c_char) -> *mut c_void {
        unsafe { LoadLibraryA(name) }
    }

    #[cfg(target_os = "windows")]
    unsafe fn lookup_sym(handle: *mut c_void, name: *const c_char) -> *mut c_void {
        unsafe { GetProcAddress(handle, name) }
    }

    #[cfg(target_os = "windows")]
    unsafe fn close_lib(handle: *mut c_void) {
        unsafe {
            let _ = FreeLibrary(handle);
        }
    }

    #[cfg(unix)]
    unsafe fn open_lib(name: *const c_char) -> *mut c_void {
        unsafe { libc::dlopen(name, libc::RTLD_NOW | libc::RTLD_LOCAL) }
    }

    #[cfg(unix)]
    unsafe fn lookup_sym(handle: *mut c_void, name: *const c_char) -> *mut c_void {
        unsafe { libc::dlsym(handle, name) }
    }

    #[cfg(unix)]
    unsafe fn close_lib(handle: *mut c_void) {
        unsafe {
            let _ = libc::dlclose(handle);
        }
    }
}

pub fn enumerate() -> Result<Vec<Device>, String> {
    // Load the OS Vulkan loader on demand; no SDK, linked Vulkan dependency,
    // logical device, queue, command buffer or model allocation is required.
    let lib = vk_loader::VulkanLib::load()
        .map_err(|_| "No usable system Vulkan loader; neural GPU enhancement is unavailable")?;
    let version = match unsafe { lib.proc_addr(ptr::null_mut(), b"vkEnumerateInstanceVersion\0") } {
        Some(ptr) => {
            let enumerate_version: vk_loader::PfnEnumerateInstanceVersion =
                unsafe { std::mem::transmute(ptr) };
            let mut v = 0u32;
            let res = unsafe { enumerate_version(&mut v) };
            if res < 0 {
                return Err(format!("Could not query Vulkan loader: VkResult({res})"));
            }
            v
        }
        None => vk_loader::API_VERSION_1_0,
    };
    if version < vk_loader::API_VERSION_1_1 {
        return Err(
            "Vulkan 1.1 is required to bind a tested device to its hardware/driver identity".into(),
        );
    }
    let create_ptr =
        unsafe { lib.proc_addr(ptr::null_mut(), b"vkCreateInstance\0") }.ok_or_else(|| {
            "Could not create a Vulkan discovery instance: missing vkCreateInstance".to_owned()
        })?;
    let create_instance: vk_loader::PfnCreateInstance = unsafe { std::mem::transmute(create_ptr) };

    let app = vk_loader::VkApplicationInfo {
        s_type: vk_loader::STRUCTURE_TYPE_APPLICATION_INFO,
        p_next: ptr::null(),
        p_application_name: ptr::null(),
        application_version: 0,
        p_engine_name: ptr::null(),
        engine_version: 0,
        api_version: vk_loader::API_VERSION_1_1,
    };
    let create = vk_loader::VkInstanceCreateInfo {
        s_type: vk_loader::STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        p_next: ptr::null(),
        flags: 0,
        p_application_info: &app,
        enabled_layer_count: 0,
        pp_enabled_layer_names: ptr::null(),
        enabled_extension_count: 0,
        pp_enabled_extension_names: ptr::null(),
    };
    let mut raw_instance: vk_loader::VkInstance = ptr::null_mut();
    let res = unsafe { create_instance(&create, ptr::null(), &mut raw_instance) };
    if res < 0 || raw_instance.is_null() {
        return Err(format!(
            "Could not create a Vulkan discovery instance: VkResult({res})"
        ));
    }
    let destroy_ptr = unsafe { lib.proc_addr(raw_instance, b"vkDestroyInstance\0") }
        .ok_or_else(|| "Could not resolve vkDestroyInstance".to_owned())?;
    let instance = vk_loader::VulkanInstance {
        handle: raw_instance,
        destroy: unsafe {
            std::mem::transmute::<*const std::ffi::c_void, vk_loader::PfnDestroyInstance>(
                destroy_ptr,
            )
        },
    };

    let enumerate_pd: vk_loader::PfnEnumeratePhysicalDevices = unsafe {
        std::mem::transmute(
            lib.proc_addr(instance.handle, b"vkEnumeratePhysicalDevices\0")
                .ok_or_else(|| "Could not resolve vkEnumeratePhysicalDevices".to_owned())?,
        )
    };
    let get_props: vk_loader::PfnGetPhysicalDeviceProperties = unsafe {
        std::mem::transmute(
            lib.proc_addr(instance.handle, b"vkGetPhysicalDeviceProperties\0")
                .ok_or_else(|| "Could not resolve vkGetPhysicalDeviceProperties".to_owned())?,
        )
    };
    let get_props2: vk_loader::PfnGetPhysicalDeviceProperties2 = unsafe {
        std::mem::transmute(
            lib.proc_addr(instance.handle, b"vkGetPhysicalDeviceProperties2\0")
                .ok_or_else(|| "Could not resolve vkGetPhysicalDeviceProperties2".to_owned())?,
        )
    };
    let get_mem_props: vk_loader::PfnGetPhysicalDeviceMemoryProperties = unsafe {
        std::mem::transmute(
            lib.proc_addr(instance.handle, b"vkGetPhysicalDeviceMemoryProperties\0")
                .ok_or_else(|| {
                    "Could not resolve vkGetPhysicalDeviceMemoryProperties".to_owned()
                })?,
        )
    };

    let mut count = 0u32;
    let res = unsafe { enumerate_pd(instance.handle, &mut count, ptr::null_mut()) };
    if res < 0 {
        return Err(format!(
            "Could not enumerate Vulkan devices: VkResult({res})"
        ));
    }
    if count > 32 {
        return Err("Vulkan device inventory exceeds the supported discovery bound".into());
    }
    let mut handles = vec![ptr::null_mut(); count as usize];
    if count > 0 {
        let res = unsafe { enumerate_pd(instance.handle, &mut count, handles.as_mut_ptr()) };
        if res < 0 {
            return Err(format!(
                "Could not enumerate Vulkan devices: VkResult({res})"
            ));
        }
        handles.truncate(count as usize);
    }

    let mut devices = Vec::new();
    for handle in handles {
        let mut basic: vk_loader::VkPhysicalDeviceProperties = unsafe { std::mem::zeroed() };
        unsafe { get_props(handle, &mut basic) };
        // CPU/software Vulkan implementations are not advertised as GPU or as
        // a neural CPU backend. Older drivers lack the identity query we need.
        let kind = match basic.device_type {
            vk_loader::PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => "discrete_gpu",
            vk_loader::PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => "integrated_gpu",
            vk_loader::PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => "virtual_gpu",
            _ => continue,
        };
        if basic.api_version < vk_loader::API_VERSION_1_1 {
            continue;
        }
        let mut identity: vk_loader::VkPhysicalDeviceIDProperties = unsafe { std::mem::zeroed() };
        identity.s_type = vk_loader::STRUCTURE_TYPE_PHYSICAL_DEVICE_ID_PROPERTIES;
        let mut properties: vk_loader::VkPhysicalDeviceProperties2 = unsafe { std::mem::zeroed() };
        properties.s_type = vk_loader::STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
        properties.p_next = (&raw mut identity).cast();
        unsafe { get_props2(handle, &mut properties) };
        if identity.device_uuid == [0; 16] || identity.driver_uuid == [0; 16] {
            continue;
        }
        let mut memory: vk_loader::VkPhysicalDeviceMemoryProperties = unsafe { std::mem::zeroed() };
        unsafe { get_mem_props(handle, &mut memory) };
        let heap_count = (memory.memory_heap_count as usize).min(memory.memory_heaps.len());
        let memory_bytes = memory.memory_heaps[..heap_count]
            .iter()
            .filter(|heap| (heap.flags & vk_loader::MEMORY_HEAP_DEVICE_LOCAL_BIT) != 0)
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
