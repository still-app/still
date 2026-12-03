#![allow(non_snake_case, clippy::upper_case_acronyms)]

use std::ffi::c_void;
use std::fs::OpenOptions;
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::MetadataExt;
use std::os::windows::io::AsRawHandle;
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

use wallpaper_core::PortablePaths;
use wallpaper_storage::RuleEvent;

use crate::service::DaemonService;

type Handle = *mut c_void;
type Hwnd = Handle;
type Hinstance = Handle;
type Hicon = Handle;
type Hmenu = Handle;

const WM_NULL: u32 = 0x0000;
const WM_DESTROY: u32 = 0x0002;
const WM_CLOSE: u32 = 0x0010;
const WM_ENDSESSION: u32 = 0x0016;
const WM_QUERYENDSESSION: u32 = 0x0011;
const WM_COMMAND: u32 = 0x0111;
const WM_TIMER: u32 = 0x0113;
const WM_LBUTTONUP: u32 = 0x0202;
const WM_LBUTTONDBLCLK: u32 = 0x0203;
const WM_RBUTTONUP: u32 = 0x0205;
const WM_DISPLAYCHANGE: u32 = 0x007E;
const WM_POWERBROADCAST: u32 = 0x0218;
const PBT_APMRESUMESUSPEND: usize = 0x0007;
const PBT_APMRESUMEAUTOMATIC: usize = 0x0012;

const WM_TRAY_MESSAGE: u32 = 0x8001;
const WM_DAEMON_WORK_DONE: u32 = 0x8002;

const CMD_TRAY_SHOW: usize = 41001;
const CMD_TRAY_QUIT: usize = 41002;
const CMD_TRAY_NEXT: usize = 41003;
const CMD_TRAY_TOGGLE_PLAYBACK: usize = 41004;
const CMD_TRAY_FAVORITE: usize = 41005;

const TIMER_ROTATION_CHECK: usize = 0x5354_4431;

const NIM_ADD: u32 = 0x0000_0000;
const NIM_MODIFY: u32 = 0x0000_0001;
const NIM_DELETE: u32 = 0x0000_0002;
const NIF_MESSAGE: u32 = 0x0000_0001;
const NIF_ICON: u32 = 0x0000_0002;
const NIF_TIP: u32 = 0x0000_0004;

const MF_STRING: u32 = 0x0000_0000;
const MF_SEPARATOR: u32 = 0x0000_0800;
const TPM_RIGHTBUTTON: u32 = 0x0002;

const WS_OVERLAPPEDWINDOW: u32 = 0x00CF_0000;
const CW_USEDEFAULT: i32 = 0x8000_0000u32 as i32;
const WAIT_OBJECT_0: u32 = 0;
const WAIT_ABANDONED: u32 = 0x0000_0080;
const FILE_ID_INFO_CLASS: i32 = 18;
const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
const IDI_APPLICATION: *const u16 = 32512 as *const u16;
const GWLP_USERDATA: i32 = -21;

#[repr(C)]
struct Guid {
    data1: u32,
    data2: u16,
    data3: u16,
    data4: [u8; 8],
}

#[repr(C)]
struct Point {
    x: i32,
    y: i32,
}

#[repr(C)]
struct Msg {
    hwnd: Hwnd,
    message: u32,
    w_param: usize,
    l_param: isize,
    time: u32,
    pt: Point,
}

type WndProc =
    unsafe extern "system" fn(hwnd: Hwnd, msg: u32, w_param: usize, l_param: isize) -> isize;

#[repr(C)]
struct WndClassExW {
    cb_size: u32,
    style: u32,
    lpfn_wnd_proc: WndProc,
    cb_cls_extra: i32,
    cb_wnd_extra: i32,
    h_instance: Hinstance,
    h_icon: Hicon,
    h_cursor: Handle,
    hbr_background: Handle,
    lpsz_menu_name: *const u16,
    lpsz_class_name: *const u16,
    h_icon_sm: Hicon,
}

#[repr(C)]
struct NotifyIconDataW {
    cb_size: u32,
    h_wnd: Hwnd,
    u_id: u32,
    u_flags: u32,
    u_callback_message: u32,
    h_icon: Hicon,
    sz_tip: [u16; 128],
    dw_state: u32,
    dw_state_mask: u32,
    sz_info: [u16; 256],
    u_timeout_or_version: u32,
    sz_info_title: [u16; 64],
    dw_info_flags: u32,
    guid_item: Guid,
    h_balloon_icon: Hicon,
}

#[repr(C)]
#[derive(Default)]
struct ByHandleFileInformation {
    dw_file_attributes: u32,
    ft_creation_time: [u32; 2],
    ft_last_access_time: [u32; 2],
    ft_last_write_time: [u32; 2],
    dw_volume_serial_number: u32,
    n_file_size_high: u32,
    n_file_size_low: u32,
    n_number_of_links: u32,
    n_file_index_high: u32,
    n_file_index_low: u32,
}

#[repr(C)]
#[derive(Default)]
struct FileIdInfo {
    volume_serial_number: u64,
    file_id: [u8; 16],
}

#[repr(C)]
#[derive(Default)]
struct StartupInfoW {
    cb: u32,
    lp_reserved: *mut u16,
    lp_desktop: *mut u16,
    lp_title: *mut u16,
    dw_x: u32,
    dw_y: u32,
    dw_x_size: u32,
    dw_y_size: u32,
    dw_x_count_chars: u32,
    dw_y_count_chars: u32,
    dw_fill_attribute: u32,
    dw_flags: u32,
    w_show_window: u16,
    cb_reserved2: u16,
    lp_reserved2: *mut u8,
    h_std_input: Handle,
    h_std_output: Handle,
    h_std_error: Handle,
}

#[repr(C)]
#[derive(Default)]
struct ProcessInformation {
    h_process: Handle,
    h_thread: Handle,
    dw_process_id: u32,
    dw_thread_id: u32,
}

#[cfg(target_pointer_width = "64")]
const _: () = {
    assert!(std::mem::size_of::<NotifyIconDataW>() == 976);
    assert!(std::mem::size_of::<FileIdInfo>() == 24);
    assert!(std::mem::size_of::<ByHandleFileInformation>() == 52);
    assert!(std::mem::size_of::<StartupInfoW>() == 104);
    assert!(std::mem::size_of::<ProcessInformation>() == 24);
};

#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetCurrentProcess() -> Handle;
    fn GetModuleHandleW(lp_module_name: *const u16) -> Hinstance;
    fn CloseHandle(h_object: Handle) -> i32;
    fn CreateMutexW(
        lp_mutex_attributes: Handle,
        b_initial_owner: i32,
        lp_name: *const u16,
    ) -> Handle;
    fn ReleaseMutex(h_mutex: Handle) -> i32;
    fn WaitForSingleObject(h_handle: Handle, dw_milliseconds: u32) -> u32;
    fn GetFileInformationByHandle(
        h_file: Handle,
        lp_file_information: *mut ByHandleFileInformation,
    ) -> i32;
    fn GetFileInformationByHandleEx(
        h_file: Handle,
        file_information_class: i32,
        lp_file_information: *mut c_void,
        dw_buffer_size: u32,
    ) -> i32;
    fn CreateProcessW(
        lp_application_name: *const u16,
        lp_command_line: *mut u16,
        lp_process_attributes: Handle,
        lp_thread_attributes: Handle,
        b_inherit_handles: i32,
        dw_creation_flags: u32,
        lp_environment: Handle,
        lp_current_directory: *const u16,
        lp_startup_info: *const StartupInfoW,
        lp_process_information: *mut ProcessInformation,
    ) -> i32;
    fn SetProcessWorkingSetSize(
        h_process: Handle,
        dw_minimum_working_set_size: usize,
        dw_maximum_working_set_size: usize,
    ) -> i32;
    fn GetUserDefaultUILanguage() -> u16;
}

#[link(name = "user32")]
unsafe extern "system" {
    fn RegisterClassExW(lpwcx: *const WndClassExW) -> u16;
    fn CreateWindowExW(
        dw_ex_style: u32,
        lp_class_name: *const u16,
        lp_window_name: *const u16,
        dw_style: u32,
        x: i32,
        y: i32,
        n_width: i32,
        n_height: i32,
        h_wnd_parent: Hwnd,
        h_menu: Hmenu,
        h_instance: Hinstance,
        lp_param: Handle,
    ) -> Hwnd;
    fn DestroyWindow(h_wnd: Hwnd) -> i32;
    fn DefWindowProcW(h_wnd: Hwnd, msg: u32, w_param: usize, l_param: isize) -> isize;
    fn GetMessageW(
        lp_msg: *mut Msg,
        h_wnd: Hwnd,
        w_msg_filter_min: u32,
        w_msg_filter_max: u32,
    ) -> i32;
    fn TranslateMessage(lp_msg: *const Msg) -> i32;
    fn DispatchMessageW(lp_msg: *const Msg) -> isize;
    fn PostQuitMessage(n_exit_code: i32);
    fn PostMessageW(h_wnd: Hwnd, msg: u32, w_param: usize, l_param: isize) -> i32;
    fn SetTimer(h_wnd: Hwnd, n_id_event: usize, u_elapse: u32, lp_timer_func: Handle) -> usize;
    fn KillTimer(h_wnd: Hwnd, u_id_event: usize) -> i32;
    fn RegisterWindowMessageW(lp_string: *const u16) -> u32;
    fn LoadIconW(h_instance: Hinstance, lp_icon_name: *const u16) -> Hicon;
    fn DestroyIcon(h_icon: Hicon) -> i32;
    fn CreatePopupMenu() -> Hmenu;
    fn AppendMenuW(
        h_menu: Hmenu,
        u_flags: u32,
        u_id_new_item: usize,
        lp_new_item: *const u16,
    ) -> i32;
    fn DestroyMenu(h_menu: Hmenu) -> i32;
    fn TrackPopupMenu(
        h_menu: Hmenu,
        u_flags: u32,
        x: i32,
        y: i32,
        n_reserved: i32,
        h_wnd: Hwnd,
        prc_rect: Handle,
    ) -> i32;
    fn GetCursorPos(lp_point: *mut Point) -> i32;
    fn SetForegroundWindow(h_wnd: Hwnd) -> i32;
    fn AllowSetForegroundWindow(dw_process_id: u32) -> i32;
    fn SetPropW(h_wnd: Hwnd, lp_string: *const u16, h_data: Handle) -> i32;
    fn RemovePropW(h_wnd: Hwnd, lp_string: *const u16) -> Handle;
    fn SetWindowLongPtrW(h_wnd: Hwnd, n_index: i32, dw_new_long: isize) -> isize;
    fn GetWindowLongPtrW(h_wnd: Hwnd, n_index: i32) -> isize;
}

#[link(name = "shell32")]
unsafe extern "system" {
    fn Shell_NotifyIconW(dw_message: u32, lp_data: *const NotifyIconDataW) -> i32;
    fn ExtractIconExW(
        lpsz_file: *const u16,
        n_icon_index: i32,
        phicon_large: *mut Hicon,
        phicon_small: *mut Hicon,
        n_icons: u32,
    ) -> u32;
}

fn to_wide(value: &str) -> Vec<u16> {
    std::ffi::OsStr::new(value)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect()
}

fn to_wide_path(path: &Path) -> Vec<u16> {
    path.as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect()
}

fn quote_windows_arg(arg: &Path) -> String {
    let text = arg.to_string_lossy();
    let mut quoted = String::from("\"");
    let mut backslashes = 0usize;
    for ch in text.chars() {
        if ch == '\\' {
            backslashes += 1;
            continue;
        }
        for _ in 0..(backslashes * if ch == '"' { 2 } else { 1 }) {
            quoted.push('\\');
        }
        if ch == '"' {
            quoted.push('\\');
        }
        quoted.push(ch);
        backslashes = 0;
    }
    for _ in 0..(backslashes * 2) {
        quoted.push('\\');
    }
    quoted.push('"');
    quoted
}

fn trim_working_set() {
    unsafe {
        let _ = SetProcessWorkingSetSize(GetCurrentProcess(), usize::MAX, usize::MAX);
    }
}

fn system_uses_chinese() -> bool {
    unsafe { (GetUserDefaultUILanguage() & 0x03FF) == 0x0004 }
}

/// Computes the exact same physical directory identity suffix as `RootInstance::PhysicalRootSuffix`
/// in `apps/wallpaper-flutter/windows/runner/root_instance.h`, prefixed with `Still.Daemon.`.
fn physical_daemon_identity(root: &Path) -> Option<String> {
    use std::os::windows::fs::OpenOptionsExt;

    let file = OpenOptions::new()
        .read(true)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
        .open(root)
        .ok()?;
    let metadata = file.metadata().ok()?;
    if !metadata.is_dir() || (metadata.file_attributes() & 0x400) != 0 {
        return None;
    }
    let raw = file.as_raw_handle();
    let mut full_id = FileIdInfo::default();
    let got_full = unsafe {
        GetFileInformationByHandleEx(
            raw,
            FILE_ID_INFO_CLASS,
            (&mut full_id as *mut FileIdInfo).cast::<c_void>(),
            std::mem::size_of::<FileIdInfo>() as u32,
        ) != 0
    };
    if got_full {
        let mut out = format!("Still.Daemon.v2.{}", full_id.volume_serial_number);
        for byte in full_id.file_id {
            out.push('.');
            out.push_str(&byte.to_string());
        }
        return Some(out);
    }

    let mut info = ByHandleFileInformation::default();
    if unsafe { GetFileInformationByHandle(raw, &mut info) } == 0 {
        return None;
    }
    Some(format!(
        "Still.Daemon.{}.{}.{}",
        info.dw_volume_serial_number, info.n_file_index_high, info.n_file_index_low
    ))
}

fn sibling_desktop_exe() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let candidate = exe.parent()?.join("still_desktop.exe");
    candidate.is_file().then_some(candidate)
}

fn launch_desktop_ui(root: &Path) {
    let Some(desktop) = sibling_desktop_exe() else {
        return;
    };
    let mut command = format!(
        "{} --portable-root {}",
        quote_windows_arg(&desktop),
        quote_windows_arg(root)
    );
    let mut cmd_wide = to_wide(&command);
    let app_wide = to_wide_path(&desktop);
    let si = StartupInfoW {
        cb: std::mem::size_of::<StartupInfoW>() as u32,
        ..StartupInfoW::default()
    };
    let mut pi = ProcessInformation::default();
    let launched = unsafe {
        CreateProcessW(
            app_wide.as_ptr(),
            cmd_wide.as_mut_ptr(),
            ptr::null_mut(),
            ptr::null_mut(),
            0,
            0,
            ptr::null_mut(),
            ptr::null(),
            &si,
            &mut pi,
        )
    };
    if launched != 0 {
        unsafe {
            if pi.dw_process_id != 0 {
                let _ = AllowSetForegroundWindow(pi.dw_process_id);
            }
            if !pi.h_thread.is_null() {
                CloseHandle(pi.h_thread);
            }
            if !pi.h_process.is_null() {
                CloseHandle(pi.h_process);
            }
        }
    }
    command.clear();
}

struct DaemonState {
    service: Arc<DaemonService>,
    worker_busy: Arc<AtomicBool>,
    chinese: bool,
    hwnd: Hwnd,
    hicon: Hicon,
    owns_icon: bool,
    tray_added: bool,
    taskbar_created_msg: u32,
    identity: String,
    tooltip: String,
    mutex: Handle,
}

impl DaemonState {
    fn load_icon(&mut self) {
        self.destroy_icon();
        if let Some(desktop) = sibling_desktop_exe() {
            let wide = to_wide_path(&desktop);
            let mut small: Hicon = ptr::null_mut();
            let count = unsafe { ExtractIconExW(wide.as_ptr(), 0, ptr::null_mut(), &mut small, 1) };
            if count > 0 && !small.is_null() {
                self.hicon = small;
                self.owns_icon = true;
                return;
            }
        }
        self.hicon = unsafe { LoadIconW(ptr::null_mut(), IDI_APPLICATION) };
        self.owns_icon = false;
    }

    fn destroy_icon(&mut self) {
        if self.owns_icon && !self.hicon.is_null() {
            unsafe {
                DestroyIcon(self.hicon);
            }
        }
        self.hicon = ptr::null_mut();
        self.owns_icon = false;
    }

    fn make_notify_data(&self, flags: u32) -> NotifyIconDataW {
        let mut data = NotifyIconDataW {
            cb_size: std::mem::size_of::<NotifyIconDataW>() as u32,
            h_wnd: self.hwnd,
            u_id: 1,
            u_flags: flags,
            u_callback_message: WM_TRAY_MESSAGE,
            h_icon: self.hicon,
            sz_tip: [0; 128],
            dw_state: 0,
            dw_state_mask: 0,
            sz_info: [0; 256],
            u_timeout_or_version: 0,
            sz_info_title: [0; 64],
            dw_info_flags: 0,
            guid_item: Guid {
                data1: 0,
                data2: 0,
                data3: 0,
                data4: [0; 8],
            },
            h_balloon_icon: ptr::null_mut(),
        };
        let tip: Vec<u16> = self.tooltip.encode_utf16().take(127).collect();
        data.sz_tip[..tip.len()].copy_from_slice(&tip);
        data
    }

    fn add_tray_icon(&mut self) {
        if self.hicon.is_null() {
            self.load_icon();
        }
        let data = self.make_notify_data(NIF_MESSAGE | NIF_ICON | NIF_TIP);
        self.tray_added = unsafe { Shell_NotifyIconW(NIM_ADD, &data) != 0 };
    }

    fn remove_tray_icon(&mut self) {
        if self.tray_added {
            let data = self.make_notify_data(0);
            unsafe {
                Shell_NotifyIconW(NIM_DELETE, &data);
            }
            self.tray_added = false;
        }
    }

    fn update_tooltip(&mut self, enabled: bool, title: Option<&str>) {
        let mut parts = vec!["Still"];
        if let Some(title) = title.map(str::trim).filter(|t| !t.is_empty()) {
            parts.push(title);
        }
        if enabled {
            parts.push("▶");
        }
        let next = parts.join(" · ");
        if next == self.tooltip {
            return;
        }
        self.tooltip = next;
        if self.tray_added {
            let data = self.make_notify_data(NIF_TIP);
            unsafe {
                Shell_NotifyIconW(NIM_MODIFY, &data);
            }
        }
    }

    fn arm_timer(&self, seconds: u64) {
        if self.hwnd.is_null() {
            return;
        }
        let ms = (seconds.clamp(1, 3600) * 1000).min(u32::MAX as u64) as u32;
        unsafe {
            SetTimer(self.hwnd, TIMER_ROTATION_CHECK, ms, ptr::null_mut());
        }
    }

    fn dispatch_work<F>(&self, work: F)
    where
        F: FnOnce(&DaemonService) -> Option<(u64, bool, Option<String>)> + Send + 'static,
    {
        if self
            .worker_busy
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return;
        }
        let service = Arc::clone(&self.service);
        let busy = Arc::clone(&self.worker_busy);
        let hwnd_raw = self.hwnd as usize;
        std::thread::spawn(move || {
            let result = work(&service);
            busy.store(false, Ordering::Release);
            let boxed = result.map(Box::new);
            let ptr_val = boxed.map(Box::into_raw).unwrap_or(ptr::null_mut()) as isize;
            let posted = unsafe { PostMessageW(hwnd_raw as Hwnd, WM_DAEMON_WORK_DONE, 0, ptr_val) };
            if posted == 0 && ptr_val != 0 {
                // Reclaim payload if window already destroyed before PostMessageW.
                drop(unsafe { Box::from_raw(ptr_val as *mut (u64, bool, Option<String>)) });
            }
            trim_working_set();
        });
    }
}

unsafe extern "system" fn daemon_wnd_proc(
    hwnd: Hwnd,
    msg: u32,
    w_param: usize,
    l_param: isize,
) -> isize {
    let ptr = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) } as *mut DaemonState;
    if ptr.is_null() {
        return unsafe { DefWindowProcW(hwnd, msg, w_param, l_param) };
    }
    let state = unsafe { &mut *ptr };

    if state.taskbar_created_msg != 0 && msg == state.taskbar_created_msg {
        state.tray_added = false;
        state.add_tray_icon();
        return 0;
    }

    match msg {
        WM_DAEMON_WORK_DONE => {
            if l_param != 0 {
                let outcome = unsafe { Box::from_raw(l_param as *mut (u64, bool, Option<String>)) };
                state.arm_timer(outcome.0);
                state.update_tooltip(outcome.1, outcome.2.as_deref());
            }
            trim_working_set();
            0
        }
        WM_TIMER if w_param == TIMER_ROTATION_CHECK => {
            unsafe {
                KillTimer(hwnd, TIMER_ROTATION_CHECK);
            }
            state.dispatch_work(|service| match service.run_event(RuleEvent::Timer, false) {
                Ok(out) => Some((out.next_check_seconds, out.enabled, out.current_title)),
                Err(_) => Some((60, false, None)),
            });
            0
        }
        WM_POWERBROADCAST
            if w_param == PBT_APMRESUMEAUTOMATIC || w_param == PBT_APMRESUMESUSPEND =>
        {
            state.dispatch_work(|service| match service.run_event(RuleEvent::Wake, false) {
                Ok(out) => Some((out.next_check_seconds, out.enabled, out.current_title)),
                Err(_) => Some((60, false, None)),
            });
            1
        }
        WM_DISPLAYCHANGE => {
            state.dispatch_work(|service| {
                match service.run_event(RuleEvent::DisplayConnected, false) {
                    Ok(out) => Some((out.next_check_seconds, out.enabled, out.current_title)),
                    Err(_) => None,
                }
            });
            0
        }
        WM_TRAY_MESSAGE => {
            let event = l_param as u32;
            if event == WM_LBUTTONUP || event == WM_LBUTTONDBLCLK {
                launch_desktop_ui(&state.service.paths().root);
            } else if event == WM_RBUTTONUP {
                let mut cursor = Point { x: 0, y: 0 };
                unsafe {
                    GetCursorPos(&mut cursor);
                    let menu = CreatePopupMenu();
                    if !menu.is_null() {
                        let open_label = to_wide(if state.chinese {
                            "打开 Still"
                        } else {
                            "Open Still"
                        });
                        let next_label = to_wide(if state.chinese {
                            "下一张壁纸"
                        } else {
                            "Next Wallpaper"
                        });
                        let toggle_label = to_wide(if state.chinese {
                            "播放 / 暂停轮换"
                        } else {
                            "Play / Pause Rotation"
                        });
                        let fav_label = to_wide(if state.chinese {
                            "收藏当前壁纸"
                        } else {
                            "Favorite Current"
                        });
                        let quit_label = to_wide(if state.chinese {
                            "退出 Still"
                        } else {
                            "Quit Still"
                        });

                        AppendMenuW(menu, MF_STRING, CMD_TRAY_SHOW, open_label.as_ptr());
                        AppendMenuW(menu, MF_SEPARATOR, 0, ptr::null());
                        AppendMenuW(menu, MF_STRING, CMD_TRAY_NEXT, next_label.as_ptr());
                        AppendMenuW(
                            menu,
                            MF_STRING,
                            CMD_TRAY_TOGGLE_PLAYBACK,
                            toggle_label.as_ptr(),
                        );
                        AppendMenuW(menu, MF_STRING, CMD_TRAY_FAVORITE, fav_label.as_ptr());
                        AppendMenuW(menu, MF_SEPARATOR, 0, ptr::null());
                        AppendMenuW(menu, MF_STRING, CMD_TRAY_QUIT, quit_label.as_ptr());

                        SetForegroundWindow(hwnd);
                        TrackPopupMenu(
                            menu,
                            TPM_RIGHTBUTTON,
                            cursor.x,
                            cursor.y,
                            0,
                            hwnd,
                            ptr::null_mut(),
                        );
                        PostMessageW(hwnd, WM_NULL, 0, 0);
                        DestroyMenu(menu);
                    }
                }
            }
            0
        }
        WM_COMMAND => {
            match w_param & 0xFFFF {
                CMD_TRAY_SHOW => launch_desktop_ui(&state.service.paths().root),
                CMD_TRAY_NEXT => {
                    state.dispatch_work(|service| {
                        service
                            .run_event(RuleEvent::Manual, true)
                            .ok()
                            .map(|out| (out.next_check_seconds, out.enabled, out.current_title))
                    });
                }
                CMD_TRAY_TOGGLE_PLAYBACK => {
                    state.dispatch_work(|service| {
                        let (enabled, title) = service.toggle_playback().ok()?;
                        if enabled {
                            if let Ok(out) = service.run_event(RuleEvent::Timer, false) {
                                return Some((
                                    out.next_check_seconds,
                                    out.enabled,
                                    out.current_title,
                                ));
                            }
                        }
                        Some((3600, enabled, title))
                    });
                }
                CMD_TRAY_FAVORITE => {
                    state.dispatch_work(|service| {
                        let _ = service.toggle_favorite_current();
                        None
                    });
                }
                CMD_TRAY_QUIT => unsafe {
                    PostMessageW(hwnd, WM_CLOSE, 0, 0);
                },
                _ => {}
            }
            0
        }
        WM_QUERYENDSESSION => 1,
        WM_ENDSESSION => {
            if w_param != 0 {
                state.remove_tray_icon();
                unsafe {
                    DestroyWindow(hwnd);
                }
            }
            0
        }
        WM_CLOSE => {
            state.remove_tray_icon();
            unsafe {
                DestroyWindow(hwnd);
            }
            0
        }
        WM_DESTROY => {
            unsafe {
                KillTimer(hwnd, TIMER_ROTATION_CHECK);
            }
            let id_wide = to_wide(&state.identity);
            unsafe {
                RemovePropW(hwnd, id_wide.as_ptr());
            }
            state.remove_tray_icon();
            state.destroy_icon();
            if !state.mutex.is_null() {
                unsafe {
                    ReleaseMutex(state.mutex);
                    CloseHandle(state.mutex);
                }
                state.mutex = ptr::null_mut();
            }
            unsafe {
                PostQuitMessage(0);
            }
            0
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, w_param, l_param) },
    }
}

pub fn run(paths: PortablePaths, chinese_override: Option<bool>) -> Result<(), String> {
    paths.ensure_layout().map_err(|error| error.to_string())?;
    let Some(identity) = physical_daemon_identity(&paths.root) else {
        return Err("Could not compute physical identity for Still data root".into());
    };

    let mutex_name = to_wide(&format!("Global\\{identity}"));
    let mutex = unsafe { CreateMutexW(ptr::null_mut(), 0, mutex_name.as_ptr()) };
    if mutex.is_null() {
        return Err("Could not create single-instance daemon mutex".into());
    }
    let locked = unsafe { WaitForSingleObject(mutex, 0) };
    if locked != WAIT_OBJECT_0 && locked != WAIT_ABANDONED {
        unsafe {
            CloseHandle(mutex);
        }
        return Ok(());
    }

    static CLASS_REGISTERED: OnceLock<Result<(), String>> = OnceLock::new();
    let class_name = to_wide("StillDaemonWindowClass");
    let hinstance = unsafe { GetModuleHandleW(ptr::null()) };
    let register_result = CLASS_REGISTERED.get_or_init(|| {
        let wc = WndClassExW {
            cb_size: std::mem::size_of::<WndClassExW>() as u32,
            style: 0,
            lpfn_wnd_proc: daemon_wnd_proc,
            cb_cls_extra: 0,
            cb_wnd_extra: 0,
            h_instance: hinstance,
            h_icon: ptr::null_mut(),
            h_cursor: ptr::null_mut(),
            hbr_background: ptr::null_mut(),
            lpsz_menu_name: ptr::null(),
            lpsz_class_name: class_name.as_ptr(),
            h_icon_sm: ptr::null_mut(),
        };
        if unsafe { RegisterClassExW(&wc) } == 0 {
            Err("Could not register Still daemon window class".into())
        } else {
            Ok(())
        }
    });
    if let Err(err) = register_result {
        unsafe {
            ReleaseMutex(mutex);
            CloseHandle(mutex);
        }
        return Err(err.clone());
    }

    let title = to_wide("Still Daemon");
    let hwnd = unsafe {
        CreateWindowExW(
            0,
            class_name.as_ptr(),
            title.as_ptr(),
            WS_OVERLAPPEDWINDOW,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            ptr::null_mut(),
            ptr::null_mut(),
            hinstance,
            ptr::null_mut(),
        )
    };
    if hwnd.is_null() {
        unsafe {
            ReleaseMutex(mutex);
            CloseHandle(mutex);
        }
        return Err("Could not create Still daemon window".into());
    }

    let id_wide = to_wide(&identity);
    unsafe {
        SetPropW(hwnd, id_wide.as_ptr(), 1usize as Handle);
    }

    let taskbar_msg = unsafe { RegisterWindowMessageW(to_wide("TaskbarCreated").as_ptr()) };
    let service = Arc::new(DaemonService::new(paths));
    let (enabled, initial_title) = service.status_summary();

    let mut state = Box::new(DaemonState {
        service,
        worker_busy: Arc::new(AtomicBool::new(false)),
        chinese: chinese_override.unwrap_or_else(system_uses_chinese),
        hwnd,
        hicon: ptr::null_mut(),
        owns_icon: false,
        tray_added: false,
        taskbar_created_msg: taskbar_msg,
        identity,
        tooltip: String::new(),
        mutex,
    });
    state.update_tooltip(enabled, initial_title.as_deref());
    state.add_tray_icon();

    let state_ptr: *mut DaemonState = &mut *state;
    unsafe {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, state_ptr as isize);
    }

    // Run initial timer check asynchronously on a worker thread so message loop stays responsive.
    state.dispatch_work(|service| match service.run_event(RuleEvent::Timer, false) {
        Ok(out) => Some((out.next_check_seconds, out.enabled, out.current_title)),
        Err(_) => Some((60, false, None)),
    });
    trim_working_set();

    let mut msg = Msg {
        hwnd: ptr::null_mut(),
        message: 0,
        w_param: 0,
        l_param: 0,
        time: 0,
        pt: Point { x: 0, y: 0 },
    };
    while unsafe { GetMessageW(&mut msg, ptr::null_mut(), 0, 0) } > 0 {
        unsafe {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }

    unsafe {
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
    }
    drop(state);
    Ok(())
}
