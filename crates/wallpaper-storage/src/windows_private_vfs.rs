//! The bundled SQLite Windows VFS otherwise creates WAL/SHM/temp files with
//! NULL SECURITY_ATTRIBUTES, inheriting a possibly shared portable-root ACL.
//! Install its documented syscall override once, before opening connections.
//! This is the sole Windows SQLite-file permission owner: never reopen sidecar
//! paths outside SQLite, which can be concurrently deleting their last inode.
use std::{ffi::c_void, io, sync::OnceLock};

use rusqlite::ffi;
use wallpaper_core::private_storage::windows::{
    Handle, SecurityAttributes, protect_handle, with_private_security_attributes,
};

type CreateFile = unsafe extern "system" fn(
    *const u16,
    u32,
    u32,
    *const SecurityAttributes,
    u32,
    u32,
    Handle,
) -> Handle;
static ORIGINAL: OnceLock<CreateFile> = OnceLock::new();
static INSTALLED: OnceLock<Result<(), String>> = OnceLock::new();
const PRIVATE_ACCESS: u32 = 0x60080; // READ_CONTROL | WRITE_DAC | FILE_READ_ATTRIBUTES
const OPEN_REPARSE_POINT: u32 = 0x00200000;

#[link(name = "kernel32")]
unsafe extern "system" {
    fn CloseHandle(handle: Handle) -> i32;
    fn SetLastError(error: u32);
}

unsafe extern "system" fn private_create_file(
    name: *const u16,
    access: u32,
    share: u32,
    _attributes: *const SecurityAttributes,
    disposition: u32,
    flags: u32,
    template: Handle,
) -> Handle {
    // SQLite is C: no unwind may cross this callback boundary.
    let result = std::panic::catch_unwind(|| {
        with_private_security_attributes(false, |attributes| {
            let original = ORIGINAL
                .get()
                .ok_or_else(|| io::Error::other("Private SQLite VFS is not initialized"))?;
            let handle = unsafe {
                original(
                    name,
                    access | PRIVATE_ACCESS,
                    share,
                    attributes,
                    disposition,
                    flags | OPEN_REPARSE_POINT,
                    template,
                )
            };
            if handle as isize == -1 {
                return Err(io::Error::last_os_error());
            }
            // Creation starts with a private descriptor; this also repairs a
            // legacy file on its real handle, including read-only journal
            // probes. No data is read/written before type, link count, owner
            // and DACL validation. SQLite retains this same handle afterwards.
            if let Err(error) = unsafe { protect_handle(handle, false) } {
                unsafe {
                    CloseHandle(handle);
                }
                return Err(error);
            }
            Ok(handle)
        })
    });
    match result {
        Ok(Ok(handle)) => handle,
        error => {
            let code = match error {
                Ok(Err(error)) => error.raw_os_error().unwrap_or(5),
                _ => 5,
            };
            unsafe {
                SetLastError(code as u32);
            }
            -1isize as *mut c_void
        }
    }
}

pub(super) fn install() -> Result<(), super::StorageError> {
    INSTALLED
        .get_or_init(|| unsafe {
            if ffi::sqlite3_initialize() != ffi::SQLITE_OK {
                return Err("SQLite initialization failed".into());
            }
            let vfs = ffi::sqlite3_vfs_find(c"win32".as_ptr());
            if vfs.is_null() || (*vfs).iVersion < 3 {
                return Err("Bundled Windows SQLite VFS syscall API is unavailable".into());
            }
            let get = (*vfs)
                .xGetSystemCall
                .ok_or("SQLite VFS has no syscall getter")?;
            let set = (*vfs)
                .xSetSystemCall
                .ok_or("SQLite VFS has no syscall setter")?;
            let original =
                get(vfs, c"CreateFileW".as_ptr()).ok_or("SQLite VFS has no CreateFileW syscall")?;
            // The syscall API erases signatures; CreateFileW uses WINAPI/system ABI,
            // not SQLite's C ABI (these differ on 32-bit Windows).
            let original = std::mem::transmute::<unsafe extern "C" fn(), CreateFile>(original);
            ORIGINAL
                .set(original)
                .map_err(|_| "SQLite private syscall initialized twice")?;
            let callback =
                std::mem::transmute::<CreateFile, unsafe extern "C" fn()>(private_create_file);
            if set(vfs, c"CreateFileW".as_ptr(), Some(callback)) != ffi::SQLITE_OK {
                return Err("Could not install private Windows SQLite creation policy".into());
            }
            // Do not restore the old callback: connections and WAL mappings may
            // outlive any one request or bridge worker thread.
            Ok(())
        })
        .as_ref()
        .map(|_| ())
        .map_err(|error| {
            super::StorageError::Database(rusqlite::Error::ToSqlConversionFailure(Box::new(
                io::Error::other(error.clone()),
            )))
        })
}
