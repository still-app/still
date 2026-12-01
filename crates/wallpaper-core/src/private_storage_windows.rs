//! Windows privacy uses an exact NOFOLLOW handle. Never change an object's
//! owner, or a caller-selected parent directory's access policy.
use std::{ffi::c_void, io, os::windows::ffi::OsStrExt, path::Path, ptr};

pub type Handle = *mut c_void;
#[repr(C)]
pub struct SecurityAttributes {
    length: u32,
    descriptor: *mut c_void,
    inherit: i32,
}
#[repr(C)]
#[derive(Default)]
struct FileInformation {
    attributes: u32,
    creation: [u32; 2],
    access: [u32; 2],
    write: [u32; 2],
    volume: u32,
    size_high: u32,
    size_low: u32,
    links: u32,
    index_high: u32,
    index_low: u32,
}
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetCurrentProcess() -> Handle;
    fn CloseHandle(handle: Handle) -> i32;
    fn LocalFree(memory: Handle) -> Handle;
    fn CreateDirectoryW(name: *const u16, attributes: *const SecurityAttributes) -> i32;
    fn CreateFileW(
        name: *const u16,
        access: u32,
        share: u32,
        attributes: *const SecurityAttributes,
        disposition: u32,
        flags: u32,
        template: Handle,
    ) -> Handle;
    fn GetFileInformationByHandle(handle: Handle, info: *mut FileInformation) -> i32;
}
#[link(name = "advapi32")]
unsafe extern "system" {
    fn OpenProcessToken(process: Handle, access: u32, token: *mut Handle) -> i32;
    fn GetTokenInformation(
        token: Handle,
        class: u32,
        information: Handle,
        length: u32,
        needed: *mut u32,
    ) -> i32;
    fn ConvertSidToStringSidW(sid: Handle, output: *mut *mut u16) -> i32;
    fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
        text: *const u16,
        revision: u32,
        descriptor: *mut Handle,
        size: *mut u32,
    ) -> i32;
    fn GetSecurityDescriptorDacl(
        descriptor: Handle,
        present: *mut i32,
        acl: *mut Handle,
        defaulted: *mut i32,
    ) -> i32;
    fn GetSecurityInfo(
        handle: Handle,
        kind: u32,
        information: u32,
        owner: *mut Handle,
        group: *mut Handle,
        dacl: *mut Handle,
        sacl: *mut Handle,
        descriptor: *mut Handle,
    ) -> u32;
    fn SetSecurityInfo(
        handle: Handle,
        kind: u32,
        information: u32,
        owner: Handle,
        group: Handle,
        dacl: Handle,
        sacl: Handle,
    ) -> u32;
}

struct OwnedHandle(Handle);
impl Drop for OwnedHandle {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}
struct LocalMemory(Handle);
impl Drop for LocalMemory {
    fn drop(&mut self) {
        unsafe {
            LocalFree(self.0);
        }
    }
}
fn checked(ok: i32) -> io::Result<()> {
    if ok == 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}
fn wide(path: &Path) -> io::Result<Vec<u16>> {
    let mut value: Vec<u16> = path.as_os_str().encode_wide().collect();
    if value.contains(&0) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "NUL in private path",
        ));
    }
    value.push(0);
    Ok(value)
}
unsafe fn sid_string(sid: Handle) -> io::Result<String> {
    let mut output = ptr::null_mut();
    checked(unsafe { ConvertSidToStringSidW(sid, &mut output) })?;
    let _memory = LocalMemory(output.cast());
    let mut length = 0;
    while unsafe { *output.add(length) } != 0 {
        length += 1;
    }
    Ok(String::from_utf16_lossy(unsafe {
        std::slice::from_raw_parts(output, length)
    }))
}
fn current_user() -> io::Result<String> {
    let mut token = ptr::null_mut();
    checked(unsafe { OpenProcessToken(GetCurrentProcess(), 8, &mut token) })?;
    let token = OwnedHandle(token);
    let mut needed = 0;
    unsafe {
        GetTokenInformation(token.0, 1, ptr::null_mut(), 0, &mut needed);
    }
    // TOKEN_USER starts with an aligned SID_AND_ATTRIBUTES structure.
    let mut buffer = vec![0usize; (needed as usize).div_ceil(size_of::<usize>())];
    checked(unsafe {
        GetTokenInformation(token.0, 1, buffer.as_mut_ptr().cast(), needed, &mut needed)
    })?;
    unsafe { sid_string(*(buffer.as_ptr().cast::<Handle>())) }
}

/// Supplies a protected descriptor only for the duration of the callback.
/// New sensitive objects must receive it at creation, before any bytes exist.
pub fn with_private_security_attributes<T>(
    directory: bool,
    operation: impl FnOnce(*const SecurityAttributes) -> io::Result<T>,
) -> io::Result<T> {
    let user = current_user()?;
    let inherit = if directory { "OICI" } else { "" };
    let sddl = format!("D:P(A;{inherit};FA;;;{user})(A;{inherit};FA;;;SY)(A;{inherit};FA;;;BA)");
    let text: Vec<u16> = sddl.encode_utf16().chain(Some(0)).collect();
    let mut descriptor = ptr::null_mut();
    checked(unsafe {
        ConvertStringSecurityDescriptorToSecurityDescriptorW(
            text.as_ptr(),
            1,
            &mut descriptor,
            ptr::null_mut(),
        )
    })?;
    let descriptor = LocalMemory(descriptor);
    let attributes = SecurityAttributes {
        length: size_of::<SecurityAttributes>() as u32,
        descriptor: descriptor.0,
        inherit: 0,
    };
    operation(&attributes)
}

pub fn create_directory(path: &Path) -> io::Result<()> {
    let name = wide(path)?;
    with_private_security_attributes(true, |attributes| {
        if unsafe { CreateDirectoryW(name.as_ptr(), attributes) } == 0 {
            let error = io::Error::last_os_error();
            if error.raw_os_error() != Some(183) {
                return Err(error);
            }
        }
        protect_path(path, true)
    })
}

/// The caller owns this HANDLE; no close occurs here. The protection is applied
/// to the verified inode while the handle prevents delete/replace races.
///
/// # Safety
/// `handle` must be a live file handle with READ_CONTROL and WRITE_DAC rights.
pub unsafe fn protect_handle(handle: Handle, directory: bool) -> io::Result<()> {
    let mut info = FileInformation::default();
    checked(unsafe { GetFileInformationByHandle(handle, &mut info) })?;
    if info.attributes & 0x400 != 0
        || (info.attributes & 0x10 != 0) != directory
        || (!directory && info.links != 1)
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "Private storage rejects reparse points, hardlinks and unexpected file types",
        ));
    }
    let mut owner = ptr::null_mut();
    let mut descriptor = ptr::null_mut();
    let result = unsafe {
        GetSecurityInfo(
            handle,
            1,
            1,
            &mut owner,
            ptr::null_mut(),
            ptr::null_mut(),
            ptr::null_mut(),
            &mut descriptor,
        )
    };
    if result != 0 {
        return Err(io::Error::from_raw_os_error(result as i32));
    }
    let _descriptor = LocalMemory(descriptor);
    let owner = unsafe { sid_string(owner) }?;
    if owner != current_user()? && owner != "S-1-5-18" && owner != "S-1-5-32-544" {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Private storage has an unrelated owner; refusing to change ownership",
        ));
    }
    with_private_security_attributes(directory, |attributes| {
        let mut present = 0;
        let mut defaulted = 0;
        let mut acl = ptr::null_mut();
        checked(unsafe {
            GetSecurityDescriptorDacl(
                (*attributes).descriptor,
                &mut present,
                &mut acl,
                &mut defaulted,
            )
        })?;
        if present == 0 || acl.is_null() {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "Private storage requires a non-null DACL",
            ));
        }
        let result = unsafe {
            SetSecurityInfo(
                handle,
                1,
                0x80000004,
                ptr::null_mut(),
                ptr::null_mut(),
                acl,
                ptr::null_mut(),
            )
        };
        if result == 0 {
            Ok(())
        } else {
            Err(io::Error::from_raw_os_error(result as i32))
        }
    })
}
pub fn protect_path(path: &Path, directory: bool) -> io::Result<()> {
    let name = wide(path)?;
    let handle = unsafe {
        CreateFileW(
            name.as_ptr(),
            0x60080,
            3,
            ptr::null(),
            3,
            0x02200000,
            ptr::null_mut(),
        )
    };
    if handle as isize == -1 {
        return Err(io::Error::last_os_error());
    }
    let handle = OwnedHandle(handle);
    unsafe { protect_handle(handle.0, directory) }
}
