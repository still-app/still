//! Cross-platform hardware discovery for CPU, GPU, NPU, and TPU accelerators.
//!
//! Discovery never fails when Vulkan, CUDA, DirectML, Metal, NPU, or TPU
//! drivers are absent. All OS-specific parsing lives in pure helpers so unit
//! tests verify Windows, Linux, and macOS paths on every host.

use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

pub use super::devices::parsers::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AcceleratorKind {
    Cpu,
    Gpu,
    Npu,
    Tpu,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CpuInfo {
    pub brand: String,
    pub arch: String,
    pub logical_cores: usize,
    pub simd: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AcceleratorDevice {
    pub id: String,
    pub kind: AcceleratorKind,
    pub name: String,
    pub vendor: String,
    pub driver_or_api: String,
    pub memory_bytes: Option<u64>,
    pub discrete: bool,
    pub fingerprint: Option<String>,
}

impl AcceleratorDevice {
    pub(super) fn new(
        id: String,
        kind: AcceleratorKind,
        name: impl Into<String>,
        vendor: impl Into<String>,
        driver_or_api: impl Into<String>,
    ) -> Self {
        Self {
            id,
            kind,
            name: name.into(),
            vendor: vendor.into(),
            driver_or_api: driver_or_api.into(),
            memory_bytes: None,
            discrete: false,
            fingerprint: None,
        }
    }

    pub(super) fn discrete(mut self, value: bool) -> Self {
        self.discrete = value;
        self
    }

    fn memory(mut self, bytes: Option<u64>) -> Self {
        self.memory_bytes = bytes;
        self
    }

    fn fingerprint(mut self, fp: Option<String>) -> Self {
        self.fingerprint = fp;
        self
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HardwareInventory {
    pub os: String,
    pub arch: String,
    pub cpu: CpuInfo,
    pub gpus: Vec<AcceleratorDevice>,
    pub npus: Vec<AcceleratorDevice>,
    pub tpus: Vec<AcceleratorDevice>,
    pub has_cuda: bool,
    pub has_vulkan: bool,
    pub has_metal: bool,
    pub has_directml: bool,
}

impl HardwareInventory {
    pub fn has_kind(&self, kind: AcceleratorKind) -> bool {
        match kind {
            AcceleratorKind::Cpu => true,
            AcceleratorKind::Gpu => !self.gpus.is_empty(),
            AcceleratorKind::Npu => !self.npus.is_empty(),
            AcceleratorKind::Tpu => !self.tpus.is_empty(),
        }
    }

    pub fn primary_name(&self, kind: AcceleratorKind) -> String {
        match kind {
            AcceleratorKind::Cpu => self.cpu.brand.clone(),
            AcceleratorKind::Gpu => self
                .gpus
                .iter()
                .find(|d| d.discrete)
                .or_else(|| self.gpus.first())
                .map(|d| d.name.clone())
                .unwrap_or_else(|| "None".into()),
            AcceleratorKind::Npu => self
                .npus
                .first()
                .map(|d| d.name.clone())
                .unwrap_or_else(|| "None".into()),
            AcceleratorKind::Tpu => self
                .tpus
                .first()
                .map(|d| d.name.clone())
                .unwrap_or_else(|| "None".into()),
        }
    }
}

/// Enumerate real host CPU, GPU, NPU, and TPU capabilities. Never fails.
pub fn detect() -> HardwareInventory {
    let cpu = detect_cpu();
    let (mut gpus, mut npus, mut tpus) = (Vec::new(), Vec::new(), Vec::new());
    let (mut has_vulkan, mut has_cuda, mut has_metal, mut has_directml) =
        (false, false, false, false);

    if let Ok(vk_devices) = super::devices::enumerate() {
        has_vulkan = !vk_devices.is_empty();
        for dev in vk_devices {
            let prefix = &dev.fingerprint[..dev.fingerprint.len().min(12)];
            gpus.push(
                AcceleratorDevice::new(
                    format!("gpu:vulkan:{prefix}"),
                    AcceleratorKind::Gpu,
                    dev.name,
                    vendor_name_from_pci_id(dev.vendor_id),
                    "vulkan",
                )
                .memory((dev.memory_bytes > 0).then_some(dev.memory_bytes))
                .discrete(dev.kind == "discrete_gpu")
                .fingerprint(Some(dev.fingerprint)),
            );
        }
    }

    #[cfg(windows)]
    detect_windows(
        &mut gpus,
        &mut npus,
        &mut tpus,
        &mut has_cuda,
        &mut has_directml,
    );
    #[cfg(target_os = "macos")]
    detect_macos(&mut gpus, &mut npus, &mut tpus, &mut has_metal);
    #[cfg(target_os = "linux")]
    detect_linux(&mut gpus, &mut npus, &mut tpus, &mut has_cuda);
    let _ = (&mut has_cuda, &mut has_metal, &mut has_directml);

    dedup_devices(&mut gpus);
    dedup_devices(&mut npus);
    dedup_devices(&mut tpus);

    HardwareInventory {
        os: std::env::consts::OS.into(),
        arch: std::env::consts::ARCH.into(),
        cpu,
        gpus,
        npus,
        tpus,
        has_cuda,
        has_vulkan,
        has_metal,
        has_directml,
    }
}

fn dedup_devices(devices: &mut Vec<AcceleratorDevice>) {
    let mut seen = BTreeSet::new();
    devices.retain(|d| seen.insert(d.name.trim().to_ascii_lowercase()));
}

fn detect_cpu() -> CpuInfo {
    let logical_cores = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(1);
    let mut simd = Vec::new();
    #[cfg(any(target_arch = "x86", target_arch = "x86_64"))]
    {
        for (ok, name) in [
            (std::is_x86_feature_detected!("avx512f"), "avx512f"),
            (std::is_x86_feature_detected!("avx2"), "avx2"),
            (std::is_x86_feature_detected!("fma"), "fma"),
            (std::is_x86_feature_detected!("sse4.2"), "sse4.2"),
        ] {
            if ok {
                simd.push(name.into());
            }
        }
    }
    #[cfg(target_arch = "aarch64")]
    {
        for (ok, name) in [
            (std::arch::is_aarch64_feature_detected!("neon"), "neon"),
            (
                std::arch::is_aarch64_feature_detected!("dotprod"),
                "dotprod",
            ),
            (std::arch::is_aarch64_feature_detected!("fp16"), "fp16"),
        ] {
            if ok {
                simd.push(name.into());
            }
        }
    }
    let brand = detect_cpu_brand()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| format!("{} CPU ({} cores)", std::env::consts::ARCH, logical_cores));
    CpuInfo {
        brand,
        arch: std::env::consts::ARCH.into(),
        logical_cores,
        simd,
    }
}

#[cfg(windows)]
fn detect_cpu_brand() -> Option<String> {
    use std::ffi::c_void;
    const HKEY_LOCAL_MACHINE: isize = 0x8000_0002u32 as isize;
    const RRF_RT_REG_SZ: u32 = 0x0000_0002;
    #[link(name = "advapi32")]
    unsafe extern "system" {
        fn RegGetValueW(
            hkey: isize,
            sub_key: *const u16,
            value: *const u16,
            flags: u32,
            pdw_type: *mut u32,
            pv_data: *mut c_void,
            pcb_data: *mut u32,
        ) -> i32;
    }
    let sub_key: Vec<u16> = "HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0\0"
        .encode_utf16()
        .collect();
    let value: Vec<u16> = "ProcessorNameString\0".encode_utf16().collect();
    let mut buf = [0u16; 256];
    let mut size = (buf.len() * 2) as u32;
    let status = unsafe {
        RegGetValueW(
            HKEY_LOCAL_MACHINE,
            sub_key.as_ptr(),
            value.as_ptr(),
            RRF_RT_REG_SZ,
            std::ptr::null_mut(),
            buf.as_mut_ptr().cast::<c_void>(),
            &mut size,
        )
    };
    if status != 0 || size < 2 {
        return None;
    }
    let len = ((size as usize) / 2).min(buf.len());
    let text = String::from_utf16_lossy(&buf[..len]);
    let trimmed = text.trim_end_matches('\0').trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

#[cfg(target_os = "linux")]
fn detect_cpu_brand() -> Option<String> {
    parse_linux_cpuinfo(&std::fs::read_to_string("/proc/cpuinfo").ok()?)
}

#[cfg(target_os = "macos")]
fn detect_cpu_brand() -> Option<String> {
    run_probe_cmd("sysctl", &["-n", "machdep.cpu.brand_string"])
        .filter(|s| !s.trim().is_empty())
        .or_else(|| run_probe_cmd("sysctl", &["-n", "hw.model"]))
        .map(|s| s.trim().to_string())
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
fn detect_cpu_brand() -> Option<String> {
    None
}

#[cfg(target_os = "macos")]
fn run_probe_cmd(program: &str, args: &[&str]) -> Option<String> {
    let out = std::process::Command::new(program)
        .args(args)
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

#[cfg(windows)]
mod win_ffi {
    use std::ffi::c_void;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        pub fn LoadLibraryW(name: *const u16) -> *mut c_void;
        pub fn GetProcAddress(module: *mut c_void, proc_name: *const i8) -> *mut c_void;
        pub fn FreeLibrary(module: *mut c_void) -> i32;
    }
    pub fn dll_loadable(name: &str) -> bool {
        let wide: Vec<u16> = name.encode_utf16().chain(std::iter::once(0)).collect();
        let handle = unsafe { LoadLibraryW(wide.as_ptr()) };
        if handle.is_null() {
            false
        } else {
            unsafe { FreeLibrary(handle) };
            true
        }
    }
}

#[cfg(windows)]
fn detect_windows(
    gpus: &mut Vec<AcceleratorDevice>,
    npus: &mut Vec<AcceleratorDevice>,
    tpus: &mut Vec<AcceleratorDevice>,
    has_cuda: &mut bool,
    has_directml: &mut bool,
) {
    *has_cuda = win_ffi::dll_loadable("nvcuda.dll");
    let dml = win_ffi::dll_loadable("DirectML.dll");
    gpus.extend(win_enumerate_dxgi_gpus());
    *has_directml = dml || !gpus.is_empty();

    let mut pnp_ids = win_pnp_device_ids(None, 0x0000_0100);
    let compute_ids =
        win_pnp_device_ids(Some("{F01A9D53-3FF6-48D2-9F97-C8A7004BE10C}"), 0x0000_0300);
    for id in &compute_ids {
        if !pnp_ids.contains(id) {
            pnp_ids.push(id.clone());
        }
    }
    let (found_npus, found_tpus) = parse_windows_pnp_accelerators(&pnp_ids, &compute_ids);
    npus.extend(found_npus);
    tpus.extend(found_tpus);
}

#[cfg(windows)]
fn win_enumerate_dxgi_gpus() -> Vec<AcceleratorDevice> {
    use std::ffi::c_void;
    #[repr(C)]
    struct Guid {
        d1: u32,
        d2: u16,
        d3: u16,
        d4: [u8; 8],
    }
    #[repr(C)]
    struct Luid {
        low: u32,
        high: i32,
    }
    #[repr(C)]
    struct Desc1 {
        description: [u16; 128],
        vendor_id: u32,
        device_id: u32,
        sub_sys_id: u32,
        revision: u32,
        dedicated_video_memory: usize,
        dedicated_system_memory: usize,
        shared_system_memory: usize,
        adapter_luid: Luid,
        flags: u32,
    }
    const IID_FACTORY1: Guid = Guid {
        d1: 0x770a_ae78,
        d2: 0xf26f,
        d3: 0x4dba,
        d4: [0xa8, 0x29, 0x25, 0x3c, 0x83, 0xd1, 0xb3, 0x87],
    };
    let mut out = Vec::new();
    let dll: Vec<u16> = "dxgi.dll\0".encode_utf16().collect();
    let module = unsafe { win_ffi::LoadLibraryW(dll.as_ptr()) };
    if module.is_null() {
        return out;
    }
    let proc = unsafe { win_ffi::GetProcAddress(module, c"CreateDXGIFactory1".as_ptr()) };
    if proc.is_null() {
        unsafe { win_ffi::FreeLibrary(module) };
        return out;
    }
    type CreateFn = unsafe extern "system" fn(*const Guid, *mut *mut c_void) -> i32;
    type EnumFn = unsafe extern "system" fn(*mut c_void, u32, *mut *mut c_void) -> i32;
    type DescFn = unsafe extern "system" fn(*mut c_void, *mut Desc1) -> i32;
    type ReleaseFn = unsafe extern "system" fn(*mut c_void) -> u32;
    let create: CreateFn = unsafe { std::mem::transmute::<*mut c_void, CreateFn>(proc) };
    let mut factory: *mut c_void = std::ptr::null_mut();
    if unsafe { create(&IID_FACTORY1, &mut factory) } < 0 || factory.is_null() {
        unsafe { win_ffi::FreeLibrary(module) };
        return out;
    }
    let vt = unsafe { *(factory as *const *const *const c_void) };
    let enum_adapters1: EnumFn =
        unsafe { std::mem::transmute::<*const c_void, EnumFn>(*vt.add(12)) };
    let release_f: ReleaseFn =
        unsafe { std::mem::transmute::<*const c_void, ReleaseFn>(*vt.add(2)) };
    for index in 0..16u32 {
        let mut adapter: *mut c_void = std::ptr::null_mut();
        if unsafe { enum_adapters1(factory, index, &mut adapter) } < 0 || adapter.is_null() {
            break;
        }
        let avt = unsafe { *(adapter as *const *const *const c_void) };
        let get_desc1: DescFn =
            unsafe { std::mem::transmute::<*const c_void, DescFn>(*avt.add(10)) };
        let release_a: ReleaseFn =
            unsafe { std::mem::transmute::<*const c_void, ReleaseFn>(*avt.add(2)) };
        let mut desc: Desc1 = unsafe { std::mem::zeroed() };
        if unsafe { get_desc1(adapter, &mut desc) } >= 0 && (desc.flags & 2) == 0 {
            let nul = desc.description.iter().position(|&c| c == 0).unwrap_or(128);
            let name = String::from_utf16_lossy(&desc.description[..nul])
                .trim()
                .to_string();
            if !name.is_empty() {
                let discrete = desc.dedicated_video_memory >= 512 * 1024 * 1024
                    && matches!(desc.vendor_id, 0x10de | 0x1002 | 0x8086);
                out.push(
                    AcceleratorDevice::new(
                        format!(
                            "gpu:dxgi:{:04x}:{:04x}:{index}",
                            desc.vendor_id, desc.device_id
                        ),
                        AcceleratorKind::Gpu,
                        name,
                        vendor_name_from_pci_id(desc.vendor_id),
                        "dxgi",
                    )
                    .memory(
                        (desc.dedicated_video_memory > 0)
                            .then_some(desc.dedicated_video_memory as u64),
                    )
                    .discrete(discrete),
                );
            }
        }
        unsafe { release_a(adapter) };
    }
    unsafe {
        release_f(factory);
        win_ffi::FreeLibrary(module);
    }
    out
}

#[cfg(windows)]
fn win_pnp_device_ids(filter: Option<&str>, flags: u32) -> Vec<String> {
    use std::ffi::c_void;
    let dll: Vec<u16> = "cfgmgr32.dll\0".encode_utf16().collect();
    let module = unsafe { win_ffi::LoadLibraryW(dll.as_ptr()) };
    if module.is_null() {
        return Vec::new();
    }
    let s_proc =
        unsafe { win_ffi::GetProcAddress(module, c"CM_Get_Device_ID_List_SizeW".as_ptr()) };
    let l_proc = unsafe { win_ffi::GetProcAddress(module, c"CM_Get_Device_ID_ListW".as_ptr()) };
    if s_proc.is_null() || l_proc.is_null() {
        unsafe { win_ffi::FreeLibrary(module) };
        return Vec::new();
    }
    type SizeFn = unsafe extern "system" fn(*mut u32, *const u16, u32) -> u32;
    type ListFn = unsafe extern "system" fn(*const u16, *mut u16, u32, u32) -> u32;
    let get_size: SizeFn = unsafe { std::mem::transmute::<*mut c_void, SizeFn>(s_proc) };
    let get_list: ListFn = unsafe { std::mem::transmute::<*mut c_void, ListFn>(l_proc) };
    let filter_w: Option<Vec<u16>> =
        filter.map(|f| f.encode_utf16().chain(std::iter::once(0)).collect());
    let fptr = filter_w.as_ref().map_or(std::ptr::null(), |v| v.as_ptr());
    let (mut len, mut ids) = (0u32, Vec::new());
    if unsafe { get_size(&mut len, fptr, flags) } == 0 && len > 1 && len <= 4_194_304 {
        let mut buf = vec![0u16; len as usize];
        if unsafe { get_list(fptr, buf.as_mut_ptr(), len, flags) } == 0 {
            for slice in buf.split(|&c| c == 0) {
                if slice.is_empty() {
                    break;
                }
                ids.push(String::from_utf16_lossy(slice));
            }
        }
    }
    unsafe { win_ffi::FreeLibrary(module) };
    ids
}

#[cfg(target_os = "macos")]
fn detect_macos(
    gpus: &mut Vec<AcceleratorDevice>,
    npus: &mut Vec<AcceleratorDevice>,
    tpus: &mut Vec<AcceleratorDevice>,
    has_metal: &mut bool,
) {
    if let Some(output) = run_probe_cmd("system_profiler", &["SPDisplaysDataType"]) {
        let parsed = parse_macos_displays(&output);
        if !parsed.is_empty() {
            *has_metal = true;
            gpus.extend(parsed);
        }
    }
    if std::env::consts::ARCH == "aarch64" {
        *has_metal = true;
    }
    let arm64 =
        run_probe_cmd("sysctl", &["-n", "hw.optional.arm64"]).is_some_and(|s| s.trim() == "1");
    let ane = run_probe_cmd("ioreg", &["-r", "-c", "AppleH11ANEInterface"]).unwrap_or_default();
    if let Some(dev) = parse_macos_ane(arm64, &ane) {
        npus.push(dev);
    }
    if let Some(usb) = run_probe_cmd("ioreg", &["-p", "IOUSB", "-l"]) {
        tpus.extend(parse_macos_usb_tpu(&usb));
    }
}

#[cfg(target_os = "linux")]
fn detect_linux(
    gpus: &mut Vec<AcceleratorDevice>,
    npus: &mut Vec<AcceleratorDevice>,
    tpus: &mut Vec<AcceleratorDevice>,
    has_cuda: &mut bool,
) {
    use std::path::Path;
    *has_cuda = Path::new("/dev/nvidia0").exists();
    let has_kfd = Path::new("/dev/kfd").exists();
    let mut seen_drm_slots = std::collections::BTreeSet::new();
    for entry in std::fs::read_dir("/sys/class/drm")
        .into_iter()
        .flatten()
        .flatten()
    {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with("card") && !name.contains('-') {
            let d = entry.path().join("device");
            let slot_key = std::fs::canonicalize(&d)
                .ok()
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|| name.clone());
            if !seen_drm_slots.insert(slot_key) {
                continue;
            }
            let v = std::fs::read_to_string(d.join("vendor")).unwrap_or_default();
            let p = std::fs::read_to_string(d.join("device")).unwrap_or_default();
            if let Some(gpu) = parse_drm_vendor_device(&name, &v, &p, has_kfd) {
                gpus.push(gpu);
            }
        }
    }
    for entry in std::fs::read_dir("/sys/class/accel")
        .into_iter()
        .flatten()
        .flatten()
    {
        let name = entry.file_name().to_string_lossy().into_owned();
        let uevent =
            std::fs::read_to_string(entry.path().join("device/uevent")).unwrap_or_default();
        if let Some(npu) = parse_linux_accel_entry(&name, &uevent) {
            npus.push(npu);
        }
    }
    const DEV_SPECS: &[(&str, AcceleratorKind, &str, &str, &str, bool)] = &[
        (
            "rknpu",
            AcceleratorKind::Npu,
            "Rockchip NPU",
            "Rockchip",
            "rknpu",
            false,
        ),
        (
            "hailo",
            AcceleratorKind::Npu,
            "Hailo AI Accelerator",
            "Hailo",
            "hailo",
            true,
        ),
        (
            "fastrpc-",
            AcceleratorKind::Npu,
            "Qualcomm Hexagon NPU",
            "Qualcomm",
            "hexagon_fastrpc",
            false,
        ),
        (
            "apex_",
            AcceleratorKind::Tpu,
            "Google Coral Edge TPU",
            "Google",
            "edgetpu",
            true,
        ),
    ];
    for entry in std::fs::read_dir("/dev").into_iter().flatten().flatten() {
        let n = entry.file_name().to_string_lossy().into_owned();
        for &(prefix, kind, label, vendor, api, discrete) in DEV_SPECS {
            if n.starts_with(prefix) {
                let dev = AcceleratorDevice::new(
                    format!("{api}:{n}"),
                    kind,
                    format!("{label} ({n})"),
                    vendor,
                    api,
                )
                .discrete(discrete);
                if kind == AcceleratorKind::Tpu {
                    tpus.push(dev);
                } else {
                    npus.push(dev);
                }
            }
        }
    }
    for entry in std::fs::read_dir("/sys/bus/usb/devices")
        .into_iter()
        .flatten()
        .flatten()
    {
        let vid = std::fs::read_to_string(entry.path().join("idVendor")).unwrap_or_default();
        let pid = std::fs::read_to_string(entry.path().join("idProduct")).unwrap_or_default();
        if let Some(tpu) = parse_usb_tpu_ids(&vid, &pid) {
            tpus.push(tpu);
        }
    }
    for entry in std::fs::read_dir("/sys/bus/pci/devices")
        .into_iter()
        .flatten()
        .flatten()
    {
        let v = std::fs::read_to_string(entry.path().join("vendor")).unwrap_or_default();
        let d = std::fs::read_to_string(entry.path().join("device")).unwrap_or_default();
        if let Some(tpu) = parse_pci_tpu_ids(&v, &d) {
            tpus.push(tpu);
        }
    }
}
