//! Native in-process Windows desktop wallpaper backend via COM `IDesktopWallpaper`.
//! Replaces out-of-process helper spawning when the default Windows driver is active.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::c_void;
use std::fs;
use std::path::Path;
use std::ptr;

use serde_json::{Value, json};
use wallpaper_core::Placement;

use crate::client::DesktopSnapshot;
use crate::manifest::{DisplayInfo, DriverCapabilities, regular};
use crate::{Result, invalid};

pub const NATIVE_WINDOWS_IDENTITY: &str = "native:windows-idesktopwallpaper";

const COINIT_APARTMENTTHREADED: u32 = 0x2;
const CLSCTX_LOCAL_SERVER: u32 = 0x4;
const S_OK: i32 = 0;
const S_FALSE: i32 = 1;
const RPC_E_CHANGED_MODE: i32 = 0x8001_0106u32 as i32;

const DWPOS_CENTER: i32 = 0;
const DWPOS_TILE: i32 = 1;
const DWPOS_STRETCH: i32 = 2;
const DWPOS_FIT: i32 = 3;
const DWPOS_FILL: i32 = 4;
const DWPOS_SPAN: i32 = 5;

const DSS_ENABLED: u32 = 0x1;
const DSS_SLIDESHOW: u32 = 0x2;

const MONITOR_DEFAULTTONULL: u32 = 0;
const MONITORINFOF_PRIMARY: u32 = 0x1;
const MDT_EFFECTIVE_DPI: i32 = 0;

const QDC_ONLY_ACTIVE_PATHS: u32 = 0x0000_0002;
const DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME: i32 = 1;
const DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME: i32 = 2;

#[repr(C)]
#[derive(Clone, Copy)]
struct Guid {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [u8; 8],
}

const CLSID_DESKTOP_WALLPAPER: Guid = Guid {
    data1: 0xC2CF_3110,
    data2: 0x460E,
    data3: 0x4FC1,
    data4: [0xB9, 0xD0, 0x8A, 0x1C, 0x0C, 0x9C, 0xC4, 0xBD],
};

const IID_IDESKTOP_WALLPAPER: Guid = Guid {
    data1: 0xB92B_56A9,
    data2: 0x8B55,
    data3: 0x4E14,
    data4: [0x9A, 0x89, 0x01, 0x99, 0xBB, 0xB6, 0xF9, 0x3B],
};

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct Rect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

#[repr(C)]
struct MonitorInfoExW {
    cb_size: u32,
    rc_monitor: Rect,
    rc_work: Rect,
    dw_flags: u32,
    sz_device: [u16; 32],
}

impl Default for MonitorInfoExW {
    fn default() -> Self {
        Self {
            cb_size: std::mem::size_of::<Self>() as u32,
            rc_monitor: Rect::default(),
            rc_work: Rect::default(),
            dw_flags: 0,
            sz_device: [0; 32],
        }
    }
}

#[repr(C)]
#[derive(Default, Clone, Copy, PartialEq, Eq)]
struct Luid {
    low_part: u32,
    high_part: i32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct DisplayConfigDeviceInfoHeader {
    info_type: i32,
    size: u32,
    adapter_id: Luid,
    id: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct DisplayConfigPathSourceInfo {
    adapter_id: Luid,
    id: u32,
    mode_info_idx: u32,
    status_flags: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct DisplayConfigPathTargetInfo {
    adapter_id: Luid,
    id: u32,
    mode_info_idx: u32,
    output_technology: u32,
    rotation: u32,
    scaling: u32,
    refresh_rate_num: u32,
    refresh_rate_den: u32,
    scan_line_ordering: u32,
    target_available: i32,
    status_flags: u32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct DisplayConfigPathInfo {
    source_info: DisplayConfigPathSourceInfo,
    target_info: DisplayConfigPathTargetInfo,
    flags: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct DisplayConfigModeInfo {
    info_type: u32,
    id: u32,
    adapter_id: Luid,
    payload: [u8; 48],
}

impl Default for DisplayConfigModeInfo {
    fn default() -> Self {
        Self {
            info_type: 0,
            id: 0,
            adapter_id: Luid::default(),
            payload: [0; 48],
        }
    }
}

#[repr(C)]
#[derive(Default)]
struct DisplayConfigSourceDeviceName {
    header: DisplayConfigDeviceInfoHeader,
    view_gdi_device_name: [u16; 32],
}

#[repr(C)]
struct DisplayConfigTargetDeviceName {
    header: DisplayConfigDeviceInfoHeader,
    flags: u32,
    output_technology: u32,
    edid_manufacture_id: u16,
    edid_product_code_id: u16,
    connector_instance: u32,
    monitor_friendly_device_name: [u16; 64],
    monitor_device_path: [u16; 128],
}

impl Default for DisplayConfigTargetDeviceName {
    fn default() -> Self {
        Self {
            header: DisplayConfigDeviceInfoHeader::default(),
            flags: 0,
            output_technology: 0,
            edid_manufacture_id: 0,
            edid_product_code_id: 0,
            connector_instance: 0,
            monitor_friendly_device_name: [0; 64],
            monitor_device_path: [0; 128],
        }
    }
}

#[repr(C)]
struct IDesktopWallpaper {
    vtbl: *const IDesktopWallpaperVtbl,
}

#[repr(C)]
struct IDesktopWallpaperVtbl {
    query_interface: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        riid: *const Guid,
        ppv: *mut *mut c_void,
    ) -> i32,
    add_ref: unsafe extern "system" fn(this: *mut IDesktopWallpaper) -> u32,
    release: unsafe extern "system" fn(this: *mut IDesktopWallpaper) -> u32,
    set_wallpaper: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        monitor_id: *const u16,
        wallpaper: *const u16,
    ) -> i32,
    get_wallpaper: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        monitor_id: *const u16,
        wallpaper: *mut *mut u16,
    ) -> i32,
    get_monitor_device_path_at: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        monitor_index: u32,
        monitor_id: *mut *mut u16,
    ) -> i32,
    get_monitor_device_path_count:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, count: *mut u32) -> i32,
    get_monitor_rect: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        monitor_id: *const u16,
        display_rect: *mut Rect,
    ) -> i32,
    set_background_color:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, color: u32) -> i32,
    get_background_color:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, color: *mut u32) -> i32,
    set_position: unsafe extern "system" fn(this: *mut IDesktopWallpaper, position: i32) -> i32,
    get_position:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, position: *mut i32) -> i32,
    set_slideshow:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, items: *mut c_void) -> i32,
    get_slideshow:
        unsafe extern "system" fn(this: *mut IDesktopWallpaper, items: *mut *mut c_void) -> i32,
    set_slideshow_options: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        options: u32,
        slideshow_tick: u32,
    ) -> i32,
    get_slideshow_options: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        options: *mut u32,
        slideshow_tick: *mut u32,
    ) -> i32,
    advance_slideshow: unsafe extern "system" fn(
        this: *mut IDesktopWallpaper,
        monitor_id: *const u16,
        direction: i32,
    ) -> i32,
    get_status: unsafe extern "system" fn(this: *mut IDesktopWallpaper, state: *mut u32) -> i32,
    enable: unsafe extern "system" fn(this: *mut IDesktopWallpaper, enable: i32) -> i32,
}

const _: () = {
    assert!(std::mem::size_of::<MonitorInfoExW>() == 104);
    assert!(std::mem::size_of::<DisplayConfigPathInfo>() == 72);
    assert!(std::mem::size_of::<DisplayConfigModeInfo>() == 64);
    assert!(std::mem::size_of::<DisplayConfigSourceDeviceName>() == 84);
    assert!(std::mem::size_of::<DisplayConfigTargetDeviceName>() == 420);
};

#[link(name = "ole32")]
unsafe extern "system" {
    fn CoInitializeEx(pv_reserved: *mut c_void, dw_co_init: u32) -> i32;
    fn CoUninitialize();
    fn CoCreateInstance(
        rclsid: *const Guid,
        p_unk_outer: *mut c_void,
        dw_cls_context: u32,
        riid: *const Guid,
        ppv: *mut *mut c_void,
    ) -> i32;
    fn CoTaskMemFree(pv: *mut c_void);
}

#[link(name = "user32")]
unsafe extern "system" {
    fn GetDisplayConfigBufferSizes(
        flags: u32,
        num_path_array_elements: *mut u32,
        num_mode_info_array_elements: *mut u32,
    ) -> i32;
    fn QueryDisplayConfig(
        flags: u32,
        num_path_array_elements: *mut u32,
        path_array: *mut DisplayConfigPathInfo,
        num_mode_info_array_elements: *mut u32,
        mode_info_array: *mut DisplayConfigModeInfo,
        current_topology_id: *mut u32,
    ) -> i32;
    fn DisplayConfigGetDeviceInfo(request_packet: *mut c_void) -> i32;
    fn MonitorFromRect(lprc: *const Rect, dw_flags: u32) -> *mut c_void;
    fn GetMonitorInfoW(h_monitor: *mut c_void, lpmi: *mut c_void) -> i32;
}

#[link(name = "shcore")]
unsafe extern "system" {
    fn GetDpiForMonitor(
        h_monitor: *mut c_void,
        dpi_type: i32,
        dpi_x: *mut u32,
        dpi_y: *mut u32,
    ) -> i32;
}

#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetProcAddress(h_module: *mut c_void, lp_proc_name: *const u8) -> *mut c_void;
    fn GetModuleHandleW(lp_module_name: *const u16) -> *mut c_void;
    fn LoadLibraryW(lp_lib_file_name: *const u16) -> *mut c_void;
}

struct CoTaskStr(*mut u16);

impl CoTaskStr {
    fn empty() -> Self {
        Self(ptr::null_mut())
    }

    fn as_ptr(&self) -> *const u16 {
        self.0
    }

    fn to_utf8(&self) -> String {
        if self.0.is_null() {
            return String::new();
        }
        let mut len = 0usize;
        unsafe {
            while *self.0.add(len) != 0 {
                len += 1;
            }
            let slice = std::slice::from_raw_parts(self.0, len);
            String::from_utf16_lossy(slice)
        }
    }
}

impl Drop for CoTaskStr {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe {
                CoTaskMemFree(self.0.cast());
            }
            self.0 = ptr::null_mut();
        }
    }
}

struct DesktopCom {
    should_uninit: bool,
    wallpaper: *mut IDesktopWallpaper,
}

impl DesktopCom {
    fn open() -> std::result::Result<Self, String> {
        let init = unsafe { CoInitializeEx(ptr::null_mut(), COINIT_APARTMENTTHREADED) };
        let should_uninit = init == S_OK || init == S_FALSE;
        if init < 0 && init != RPC_E_CHANGED_MODE {
            return Err(format!("CoInitializeEx failed: 0x{:08x}", init as u32));
        }
        let mut obj: *mut c_void = ptr::null_mut();
        let hr = unsafe {
            CoCreateInstance(
                &CLSID_DESKTOP_WALLPAPER,
                ptr::null_mut(),
                CLSCTX_LOCAL_SERVER,
                &IID_IDESKTOP_WALLPAPER,
                &mut obj,
            )
        };
        if hr < 0 || obj.is_null() {
            if should_uninit {
                unsafe {
                    CoUninitialize();
                }
            }
            return Err(format!(
                "CoCreateInstance(IDesktopWallpaper) failed: 0x{:08x}",
                hr as u32
            ));
        }
        Ok(Self {
            should_uninit,
            wallpaper: obj.cast::<IDesktopWallpaper>(),
        })
    }

    fn vtbl(&self) -> &IDesktopWallpaperVtbl {
        unsafe { &*(*self.wallpaper).vtbl }
    }

    fn monitor_count(&self) -> Result<u32> {
        let mut count = 0u32;
        let hr = unsafe { (self.vtbl().get_monitor_device_path_count)(self.wallpaper, &mut count) };
        if hr < 0 {
            return Err(invalid("Could not enumerate displays"));
        }
        Ok(count)
    }

    fn monitor_path_at(&self, index: u32) -> Option<CoTaskStr> {
        let mut path = CoTaskStr::empty();
        let hr =
            unsafe { (self.vtbl().get_monitor_device_path_at)(self.wallpaper, index, &mut path.0) };
        if hr < 0 || path.0.is_null() {
            None
        } else {
            Some(path)
        }
    }

    fn monitor_rect(&self, monitor_id: *const u16) -> Option<Rect> {
        let mut rect = Rect::default();
        let hr = unsafe { (self.vtbl().get_monitor_rect)(self.wallpaper, monitor_id, &mut rect) };
        if hr < 0 || rect.right <= rect.left || rect.bottom <= rect.top {
            None
        } else {
            Some(rect)
        }
    }

    fn for_each_display(
        &self,
        mut callback: impl FnMut(&str, *const u16, Rect, usize) -> Result<()>,
    ) -> Result<()> {
        let count = self.monitor_count()?;
        let mut seen = BTreeSet::new();
        let mut visible = 0usize;
        for index in 0..count {
            let Some(path) = self.monitor_path_at(index) else {
                continue;
            };
            let utf8_path = path.to_utf8();
            if utf8_path.is_empty() {
                continue;
            }
            let Some(rect) = self.monitor_rect(path.as_ptr()) else {
                continue;
            };
            if !seen.insert(utf8_path.to_ascii_lowercase()) {
                continue;
            }
            visible += 1;
            callback(&utf8_path, path.as_ptr(), rect, visible)?;
        }
        Ok(())
    }

    fn get_wallpaper(&self, monitor_id: *const u16) -> Result<String> {
        let mut wallpaper = CoTaskStr::empty();
        let hr =
            unsafe { (self.vtbl().get_wallpaper)(self.wallpaper, monitor_id, &mut wallpaper.0) };
        if hr < 0 {
            return Err(invalid("Could not query display wallpaper"));
        }
        Ok(wallpaper.to_utf8())
    }

    fn set_wallpaper(&self, monitor_id: *const u16, image: *const u16) -> Result<()> {
        let hr = unsafe { (self.vtbl().set_wallpaper)(self.wallpaper, monitor_id, image) };
        if hr < 0 {
            return Err(invalid(format!(
                "IDesktopWallpaper::SetWallpaper failed: 0x{:08x}",
                hr as u32
            )));
        }
        Ok(())
    }

    fn position(&self) -> Result<i32> {
        let mut pos = 0i32;
        let hr = unsafe { (self.vtbl().get_position)(self.wallpaper, &mut pos) };
        if hr < 0 {
            return Err(invalid("Could not query desktop wallpaper position"));
        }
        Ok(pos)
    }

    fn set_position(&self, pos: i32) -> Result<()> {
        let hr = unsafe { (self.vtbl().set_position)(self.wallpaper, pos) };
        if hr < 0 {
            return Err(invalid(format!(
                "IDesktopWallpaper::SetPosition failed: 0x{:08x}",
                hr as u32
            )));
        }
        Ok(())
    }

    fn background_color(&self) -> Result<u32> {
        let mut color = 0u32;
        let hr = unsafe { (self.vtbl().get_background_color)(self.wallpaper, &mut color) };
        if hr < 0 {
            return Err(invalid("Could not query desktop background color"));
        }
        Ok(color)
    }

    fn set_background_color(&self, color: u32) -> Result<()> {
        let hr = unsafe { (self.vtbl().set_background_color)(self.wallpaper, color) };
        if hr < 0 {
            return Err(invalid("Could not restore desktop background color"));
        }
        Ok(())
    }

    fn status(&self) -> Result<u32> {
        let mut state = 0u32;
        let hr = unsafe { (self.vtbl().get_status)(self.wallpaper, &mut state) };
        if hr < 0 {
            return Err(invalid("Could not query desktop wallpaper status"));
        }
        Ok(state)
    }

    fn enable(&self, enabled: bool) -> Result<()> {
        let hr = unsafe { (self.vtbl().enable)(self.wallpaper, i32::from(enabled)) };
        if hr < 0 {
            return Err(invalid("Could not restore desktop visibility"));
        }
        Ok(())
    }
}

impl Drop for DesktopCom {
    fn drop(&mut self) {
        if !self.wallpaper.is_null() {
            unsafe {
                (self.vtbl().release)(self.wallpaper);
            }
            self.wallpaper = ptr::null_mut();
        }
        if self.should_uninit {
            unsafe {
                CoUninitialize();
            }
        }
    }
}

fn wide_z(text: &str) -> Result<Vec<u16>> {
    if text.contains('\0') {
        return Err(invalid("Invalid embedded NUL in string"));
    }
    Ok(text.encode_utf16().chain(std::iter::once(0)).collect())
}

fn wide_buf_to_string(buf: &[u16]) -> String {
    let end = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
    String::from_utf16_lossy(&buf[..end])
}

fn placement_to_dwpos(placement: Placement) -> i32 {
    match placement {
        Placement::Center => DWPOS_CENTER,
        Placement::Tile => DWPOS_TILE,
        Placement::Stretch => DWPOS_STRETCH,
        Placement::Fit => DWPOS_FIT,
        Placement::Fill => DWPOS_FILL,
    }
}

fn normalize_windows_path(raw: &str) -> String {
    let mut trimmed = raw.strip_prefix(r"\\?\").unwrap_or(raw).to_owned();
    trimmed = trimmed.replace('/', "\\").to_lowercase();
    while trimmed.len() > 3 && trimmed.ends_with('\\') {
        trimmed.pop();
    }
    trimmed
}

fn canonical_desktop_path(image: &Path) -> Result<String> {
    regular(image)?;
    let canonical = fs::canonicalize(image)?;
    let raw = canonical
        .to_str()
        .ok_or_else(|| invalid("Image path must be UTF-8"))?;
    if let Some(unc) = raw.strip_prefix(r"\\?\UNC\") {
        Ok(format!(r"\\{unc}"))
    } else if let Some(drive) = raw.strip_prefix(r"\\?\") {
        Ok(drive.to_owned())
    } else {
        Ok(raw.to_owned())
    }
}

fn query_friendly_monitor_names() -> BTreeMap<[u16; 32], String> {
    let mut names = BTreeMap::new();
    let mut path_count = 0u32;
    let mut mode_count = 0u32;
    let status = unsafe {
        GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &mut path_count, &mut mode_count)
    };
    if status != 0 || path_count == 0 {
        return names;
    }
    let mut paths = vec![DisplayConfigPathInfo::default(); path_count as usize];
    let mut modes = vec![DisplayConfigModeInfo::default(); mode_count as usize];
    let status = unsafe {
        QueryDisplayConfig(
            QDC_ONLY_ACTIVE_PATHS,
            &mut path_count,
            paths.as_mut_ptr(),
            &mut mode_count,
            modes.as_mut_ptr(),
            ptr::null_mut(),
        )
    };
    if status != 0 {
        return names;
    }
    paths.truncate(path_count as usize);
    for path in paths {
        let mut source = DisplayConfigSourceDeviceName::default();
        source.header.info_type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
        source.header.size = std::mem::size_of::<DisplayConfigSourceDeviceName>() as u32;
        source.header.adapter_id = path.source_info.adapter_id;
        source.header.id = path.source_info.id;
        if unsafe {
            DisplayConfigGetDeviceInfo((&mut source as *mut DisplayConfigSourceDeviceName).cast())
        } != 0
        {
            continue;
        }
        let mut target = DisplayConfigTargetDeviceName::default();
        target.header.info_type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
        target.header.size = std::mem::size_of::<DisplayConfigTargetDeviceName>() as u32;
        target.header.adapter_id = path.target_info.adapter_id;
        target.header.id = path.target_info.id;
        if unsafe {
            DisplayConfigGetDeviceInfo((&mut target as *mut DisplayConfigTargetDeviceName).cast())
        } != 0
        {
            continue;
        }
        let friendly = wide_buf_to_string(&target.monitor_friendly_device_name);
        if friendly.is_empty() {
            continue;
        }
        let from_edid = (target.flags & 0x1) != 0;
        if from_edid || !names.contains_key(&source.view_gdi_device_name) {
            names.insert(source.view_gdi_device_name, friendly);
        }
    }
    names
}

/// Enable Per-Monitor V2 DPI awareness for standalone headless/daemon binaries.
pub fn enable_per_monitor_dpi_awareness() {
    let lib_name: Vec<u16> = "user32.dll\0".encode_utf16().collect();
    let user32 = unsafe {
        let existing = GetModuleHandleW(lib_name.as_ptr());
        if !existing.is_null() {
            existing
        } else {
            LoadLibraryW(lib_name.as_ptr())
        }
    };
    if user32.is_null() {
        return;
    }
    let name = c"SetProcessDpiAwarenessContext";
    let proc_addr = unsafe { GetProcAddress(user32, name.as_ptr().cast()) };
    if !proc_addr.is_null() {
        let func: unsafe extern "system" fn(*mut c_void) -> i32 =
            unsafe { std::mem::transmute(proc_addr) };
        let _ = unsafe { func((-4isize) as *mut c_void) };
    }
}

pub struct NativeWindowsDesktop;

impl NativeWindowsDesktop {
    pub fn capabilities() -> Result<DriverCapabilities> {
        let available = DesktopCom::open().is_ok();
        Ok(DriverCapabilities {
            adapter: "windows-idesktopwallpaper".to_owned(),
            desktop: available,
            lock_screen: false,
            per_display: available,
            placements: if available {
                vec![
                    Placement::Fill,
                    Placement::Fit,
                    Placement::Stretch,
                    Placement::Center,
                    Placement::Tile,
                ]
            } else {
                Vec::new()
            },
            limitation: Some(if available {
                "Windows has no supported unpackaged lock-screen API without user-facing authorization."
                    .to_owned()
            } else {
                "IDesktopWallpaper is unavailable in this session.".to_owned()
            }),
        })
    }

    pub fn list_displays() -> Result<Vec<DisplayInfo>> {
        let desktop = DesktopCom::open().map_err(invalid)?;
        let friendly_names = query_friendly_monitor_names();
        let mut displays = Vec::new();
        desktop.for_each_display(|path, _, rect, ordinal| {
            let monitor = unsafe { MonitorFromRect(&rect, MONITOR_DEFAULTTONULL) };
            let mut info = MonitorInfoExW::default();
            let has_info = !monitor.is_null()
                && unsafe { GetMonitorInfoW(monitor, (&mut info as *mut MonitorInfoExW).cast()) }
                    != 0;
            let name = if has_info {
                friendly_names
                    .get(&info.sz_device)
                    .filter(|value| !value.is_empty())
                    .cloned()
                    .unwrap_or_else(|| format!("Display {ordinal}"))
            } else {
                format!("Display {ordinal}")
            };
            let mut dpi_x = 96u32;
            let mut dpi_y = 96u32;
            if monitor.is_null()
                || unsafe { GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi_x, &mut dpi_y) }
                    < 0
                || dpi_x == 0
            {
                dpi_x = 96;
            }
            displays.push(DisplayInfo {
                id: path.to_owned(),
                name,
                width: Some((rect.right - rect.left) as u32),
                height: Some((rect.bottom - rect.top) as u32),
                scale: f64::from(dpi_x) / 96.0,
                is_primary: has_info && (info.dw_flags & MONITORINFOF_PRIMARY) != 0,
                legacy_ids: Vec::new(),
            });
            Ok(())
        })?;
        Ok(displays)
    }

    pub fn current_desktop_wallpapers() -> Result<BTreeMap<String, String>> {
        let desktop = DesktopCom::open().map_err(invalid)?;
        let mut values = BTreeMap::new();
        desktop.for_each_display(|path, raw_ptr, _, _| {
            if let Ok(image) = desktop.get_wallpaper(raw_ptr)
                && !image.is_empty()
            {
                values.insert(path.to_owned(), image);
            }
            Ok(())
        })?;
        Ok(values)
    }

    fn capture_state_with(desktop: &DesktopCom) -> Result<Value> {
        let placement = desktop.position()?;
        let color = desktop.background_color()?;
        let status = desktop.status()?;
        let mut displays = Vec::new();
        desktop.for_each_display(|path, raw_ptr, _, _| {
            let image = desktop.get_wallpaper(raw_ptr)?;
            displays.push(json!({
                "id": path,
                "imagePath": image,
                "options": {},
            }));
            Ok(())
        })?;
        Ok(json!({
            "schemaVersion": 1,
            "adapter": "windows-idesktopwallpaper",
            "restoration": if (status & DSS_SLIDESHOW) != 0 { "image_only" } else { "exact" },
            "scope": "all",
            "sharedOptions": {
                "position": placement,
                "backgroundColor": color,
                "enabled": (status & DSS_ENABLED) != 0,
            },
            "displays": displays,
        }))
    }

    pub fn capture_desktop_state() -> Result<Option<DesktopSnapshot>> {
        let desktop = DesktopCom::open().map_err(invalid)?;
        let state = Self::capture_state_with(&desktop)?;
        if state["restoration"] == "image_only" {
            return Ok(None);
        }
        Ok(Some(DesktopSnapshot {
            driver_identity: NATIVE_WINDOWS_IDENTITY.to_owned(),
            state,
        }))
    }

    fn states_equivalent(actual: &Value, expected: &Value) -> bool {
        if actual["schemaVersion"] != expected["schemaVersion"]
            || actual["adapter"] != expected["adapter"]
            || actual["restoration"] != expected["restoration"]
            || actual["scope"] != expected["scope"]
        {
            return false;
        }
        let actual_shared = &actual["sharedOptions"];
        let expected_shared = &expected["sharedOptions"];
        if actual_shared["enabled"] != expected_shared["enabled"]
            || actual_shared["position"] != expected_shared["position"]
            || actual_shared["backgroundColor"] != expected_shared["backgroundColor"]
        {
            return false;
        }
        let Some(actual_list) = actual["displays"].as_array() else {
            return false;
        };
        let Some(expected_list) = expected["displays"].as_array() else {
            return false;
        };
        if actual_list.len() != expected_list.len() {
            return false;
        }
        let mut actual_map = BTreeMap::new();
        for entry in actual_list {
            let Some(id) = entry["id"].as_str() else {
                return false;
            };
            let Some(image) = entry["imagePath"].as_str() else {
                return false;
            };
            actual_map.insert(id.to_lowercase(), image);
        }
        for entry in expected_list {
            let Some(id) = entry["id"].as_str() else {
                return false;
            };
            let Some(image) = entry["imagePath"].as_str() else {
                return false;
            };
            let Some(actual_image) = actual_map.get(&id.to_lowercase()) else {
                return false;
            };
            if normalize_windows_path(actual_image) != normalize_windows_path(image) {
                return false;
            }
        }
        true
    }

    pub fn restore_desktop_state(snapshot: &DesktopSnapshot) -> Result<()> {
        if snapshot.driver_identity != NATIVE_WINDOWS_IDENTITY {
            return Err(invalid("Snapshot belongs to another driver or version"));
        }
        let state = &snapshot.state;
        let Some(obj) = state.as_object() else {
            return Err(invalid("Unsupported desktop snapshot"));
        };
        if obj.len() != 6
            || state["schemaVersion"].as_i64() != Some(1)
            || state["adapter"].as_str() != Some("windows-idesktopwallpaper")
            || state["restoration"].as_str() != Some("exact")
            || state["scope"].as_str() != Some("all")
        {
            return Err(invalid("Unsupported desktop snapshot"));
        }
        let Some(shared) = state["sharedOptions"].as_object() else {
            return Err(invalid("Unsupported desktop snapshot"));
        };
        if shared.len() != 3 {
            return Err(invalid("Unknown desktop option"));
        }
        let enabled = shared
            .get("enabled")
            .and_then(Value::as_bool)
            .ok_or_else(|| invalid("Invalid desktop enabled option"))?;
        let placement = shared
            .get("position")
            .and_then(Value::as_i64)
            .ok_or_else(|| invalid("Invalid desktop position option"))?;
        let color = shared
            .get("backgroundColor")
            .and_then(Value::as_i64)
            .ok_or_else(|| invalid("Invalid desktop background color"))?;
        if !(i64::from(DWPOS_CENTER)..=i64::from(DWPOS_SPAN)).contains(&placement)
            || !(0..=0x00ff_ffff).contains(&color)
        {
            return Err(invalid("Invalid desktop appearance"));
        }

        let desktop = DesktopCom::open().map_err(invalid)?;
        let mut available = BTreeSet::new();
        desktop.for_each_display(|path, _, _, _| {
            available.insert(path.to_owned());
            Ok(())
        })?;
        let display_entries = state["displays"]
            .as_array()
            .ok_or_else(|| invalid("Snapshot displays are missing"))?;
        let mut images = Vec::with_capacity(display_entries.len());
        let mut seen = BTreeSet::new();
        for entry in display_entries {
            let Some(entry_obj) = entry.as_object() else {
                return Err(invalid("Invalid snapshot display entry"));
            };
            if entry_obj.len() != 3 || !entry["options"].as_object().is_some_and(|m| m.is_empty()) {
                return Err(invalid("Invalid or unavailable snapshot display"));
            }
            let id = entry["id"]
                .as_str()
                .ok_or_else(|| invalid("Missing display ID"))?;
            let image = entry["imagePath"]
                .as_str()
                .ok_or_else(|| invalid("Missing display imagePath"))?;
            if !available.contains(id) || !seen.insert(id.to_owned()) {
                return Err(invalid("Invalid or unavailable snapshot display"));
            }
            if !image.is_empty() {
                let p = Path::new(image);
                if !p.is_absolute() {
                    return Err(invalid("Snapshot wallpaper is unavailable"));
                }
                regular(p).map_err(|_| invalid("Snapshot wallpaper is unavailable"))?;
            }
            images.push((wide_z(id)?, wide_z(image)?));
        }
        if seen != available || seen.is_empty() {
            return Err(invalid(
                "Global appearance restore requires the complete display scope",
            ));
        }

        for (id_w, image_w) in &images {
            desktop.set_wallpaper(id_w.as_ptr(), image_w.as_ptr())?;
        }
        desktop.set_position(placement as i32)?;
        desktop.set_background_color(color as u32)?;
        desktop.enable(enabled)?;

        let actual = Self::capture_state_with(&desktop)?;
        if !Self::states_equivalent(&actual, state) {
            return Err(invalid("Restored desktop state did not match the snapshot"));
        }
        Ok(())
    }

    pub fn set_desktop(
        image: &Path,
        placement: Placement,
        display: Option<&str>,
    ) -> Result<Option<String>> {
        let canonical = canonical_desktop_path(image)?;
        let image_w = wide_z(&canonical)?;
        let target = display
            .map(str::trim)
            .filter(|id| !id.is_empty() && *id != "all")
            .map(str::to_owned);

        let desktop = DesktopCom::open().map_err(invalid)?;
        let mut available_ids = Vec::new();
        desktop.for_each_display(|path, _, _, _| {
            available_ids.push(path.to_owned());
            Ok(())
        })?;

        let resolved_target = match target {
            None => None,
            Some(requested) => {
                if !available_ids.iter().any(|id| id == &requested) {
                    return Err(invalid("The target display is no longer available"));
                }
                Some(requested)
            }
        };

        let target_w = resolved_target.as_deref().map(wide_z).transpose()?;
        desktop.set_position(placement_to_dwpos(placement))?;
        desktop.set_wallpaper(
            target_w.as_ref().map_or(ptr::null(), |buf| buf.as_ptr()),
            image_w.as_ptr(),
        )?;
        Ok(resolved_target)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn native_windows_desktop_reads_capabilities_displays_and_wallpapers() {
        let caps = NativeWindowsDesktop::capabilities().unwrap();
        assert_eq!(caps.adapter, "windows-idesktopwallpaper");
        if caps.desktop {
            assert!(caps.per_display);
            assert!(caps.placements.contains(&Placement::Fill));
            let displays = NativeWindowsDesktop::list_displays().unwrap();
            assert!(!displays.is_empty());
            assert!(displays.iter().all(|d| !d.id.is_empty()));
            let unique_ids: BTreeSet<String> =
                displays.iter().map(|d| d.id.to_ascii_lowercase()).collect();
            assert_eq!(unique_ids.len(), displays.len());
            let _wallpapers = NativeWindowsDesktop::current_desktop_wallpapers().unwrap();
            if let Some(snapshot) = NativeWindowsDesktop::capture_desktop_state().unwrap() {
                let entries = snapshot.state["displays"].as_array().unwrap();
                assert_eq!(entries.len(), displays.len());
                let snap_ids: BTreeSet<String> = entries
                    .iter()
                    .filter_map(|e| e["id"].as_str())
                    .filter(|id| !id.is_empty())
                    .map(|id| id.to_ascii_lowercase())
                    .collect();
                assert_eq!(snap_ids.len(), entries.len());
            }
        }
    }
}
