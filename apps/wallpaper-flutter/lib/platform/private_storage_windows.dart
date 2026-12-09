import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final class _SecurityAttributes extends Struct {
  @Uint32()
  external int length;
  external Pointer<Void> descriptor;
  @Int32()
  external int inherit;
}

/// All mutations use the verified leaf handle. Generic existing roots keep
/// their ACL; new private objects receive their DACL at creation.
final class WindowsPrivateStorage {
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _security = DynamicLibrary.open('advapi32.dll');
  static final _lastError = _kernel
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');
  static final _process = _kernel
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'GetCurrentProcess',
      );
  static final _close = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CloseHandle');
  static final _free = _kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  static final _openToken = _security
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Void>>),
        int Function(Pointer<Void>, int, Pointer<Pointer<Void>>)
      >('OpenProcessToken');
  static final _tokenInfo = _security
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Uint32,
          Pointer<Void>,
          Uint32,
          Pointer<Uint32>,
        ),
        int Function(Pointer<Void>, int, Pointer<Void>, int, Pointer<Uint32>)
      >('GetTokenInformation');
  static final _sidString = _security
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Pointer<Utf16>>),
        int Function(Pointer<Void>, Pointer<Pointer<Utf16>>)
      >('ConvertSidToStringSidW');
  static final _descriptor = _security
      .lookupFunction<
        Int32 Function(
          Pointer<Utf16>,
          Uint32,
          Pointer<Pointer<Void>>,
          Pointer<Uint32>,
        ),
        int Function(
          Pointer<Utf16>,
          int,
          Pointer<Pointer<Void>>,
          Pointer<Uint32>,
        )
      >('ConvertStringSecurityDescriptorToSecurityDescriptorW');
  static final _getDacl = _security
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Int32>,
          Pointer<Pointer<Void>>,
          Pointer<Int32>,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Int32>,
          Pointer<Pointer<Void>>,
          Pointer<Int32>,
        )
      >('GetSecurityDescriptorDacl');
  static final _getSecurity = _security
      .lookupFunction<
        Uint32 Function(
          Pointer<Void>,
          Uint32,
          Uint32,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
        ),
        int Function(
          Pointer<Void>,
          int,
          int,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
          Pointer<Pointer<Void>>,
        )
      >('GetSecurityInfo');
  static final _setSecurity = _security
      .lookupFunction<
        Uint32 Function(
          Pointer<Void>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
        ),
        int Function(
          Pointer<Void>,
          int,
          int,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Void>,
        )
      >('SetSecurityInfo');
  static final _open = _kernel
      .lookupFunction<
        Pointer<Void> Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          Pointer<Void>,
        ),
        Pointer<Void> Function(
          Pointer<Utf16>,
          int,
          int,
          Pointer<Void>,
          int,
          int,
          Pointer<Void>,
        )
      >('CreateFileW');
  static final _fileInfo = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint32>),
        int Function(Pointer<Void>, Pointer<Uint32>)
      >('GetFileInformationByHandle');
  static final _mkdir = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Pointer<_SecurityAttributes>),
        int Function(Pointer<Utf16>, Pointer<_SecurityAttributes>)
      >('CreateDirectoryW');

  static Never _fail(String path, [int? code]) => throw FileSystemException(
    'Could not protect private storage',
    path,
    OSError('Windows private storage operation failed', code ?? _lastError()),
  );
  static void _check(int value, String path) {
    if (value == 0) _fail(path);
  }

  static Pointer<Utf16> _name(String path) {
    if (path.contains('\u0000'))
      throw FileSystemException('Invalid private storage path', path);
    return path.toNativeUtf16();
  }

  static String _sid(Pointer<Void> sid, String path) {
    final out = calloc<Pointer<Utf16>>();
    try {
      _check(_sidString(sid, out), path);
      return out.value.toDartString();
    } finally {
      if (out.value != nullptr) _free(out.value.cast());
      calloc.free(out);
    }
  }

  static final String _user = _readUser();
  static String _readUser() {
    final token = calloc<Pointer<Void>>();
    final needed = calloc<Uint32>();
    Pointer<Uint8> buffer = nullptr;
    try {
      _check(_openToken(_process(), 8, token), 'process token');
      _tokenInfo(token.value, 1, nullptr, 0, needed);
      if (needed.value == 0) _fail('process token');
      buffer = calloc<Uint8>(needed.value);
      _check(
        _tokenInfo(token.value, 1, buffer.cast(), needed.value, needed),
        'process token',
      );
      return _sid(buffer.cast<Pointer<Void>>().value, 'process token');
    } finally {
      if (token.value != nullptr) _close(token.value);
      if (buffer != nullptr) calloc.free(buffer);
      calloc.free(token);
      calloc.free(needed);
    }
  }

  static T _withDescriptor<T>(
    bool directory,
    String path,
    T Function(Pointer<_SecurityAttributes>) operation,
  ) {
    final inherit = directory ? 'OICI' : '';
    final text =
        'D:P(A;$inherit;FA;;;$_user)(A;$inherit;FA;;;SY)(A;$inherit;FA;;;BA)'
            .toNativeUtf16();
    final descriptor = calloc<Pointer<Void>>();
    final attributes = calloc<_SecurityAttributes>();
    try {
      _check(_descriptor(text, 1, descriptor, nullptr), path);
      attributes.ref
        ..length = sizeOf<_SecurityAttributes>()
        ..descriptor = descriptor.value
        ..inherit = 0;
      return operation(attributes);
    } finally {
      if (descriptor.value != nullptr) _free(descriptor.value);
      calloc.free(attributes);
      calloc.free(descriptor);
      malloc.free(text);
    }
  }

  static void _protectHandle(
    Pointer<Void> handle,
    bool directory,
    String path,
  ) {
    final info = calloc<Uint32>(13);
    final owner = calloc<Pointer<Void>>();
    final descriptor = calloc<Pointer<Void>>();
    try {
      _check(_fileInfo(handle, info), path);
      if (info[0] & 0x400 != 0 ||
          (info[0] & 0x10 != 0) != directory ||
          (!directory && info[10] != 1)) {
        throw FileSystemException(
          'Private storage rejects reparse points, hardlinks and unexpected file types',
          path,
        );
      }
      final code = _getSecurity(
        handle,
        1,
        1,
        owner,
        nullptr,
        nullptr,
        nullptr,
        descriptor,
      );
      if (code != 0) _fail(path, code);
      final actualOwner = _sid(owner.value, path);
      if (actualOwner != _user &&
          actualOwner != 'S-1-5-18' &&
          actualOwner != 'S-1-5-32-544') {
        throw FileSystemException(
          'Private storage has an unrelated owner; refusing to change ownership',
          path,
        );
      }
      _withDescriptor(directory, path, (attributes) {
        final present = calloc<Int32>();
        final acl = calloc<Pointer<Void>>();
        final defaulted = calloc<Int32>();
        try {
          _check(
            _getDacl(attributes.ref.descriptor, present, acl, defaulted),
            path,
          );
          if (present.value == 0 || acl.value == nullptr) _fail(path, 5);
          final code = _setSecurity(
            handle,
            1,
            0x80000004,
            nullptr,
            nullptr,
            acl.value,
            nullptr,
          );
          if (code != 0) _fail(path, code);
        } finally {
          calloc.free(present);
          calloc.free(acl);
          calloc.free(defaulted);
        }
      });
    } finally {
      if (descriptor.value != nullptr) _free(descriptor.value);
      calloc.free(info);
      calloc.free(owner);
      calloc.free(descriptor);
    }
  }

  static void protect(
    String path, {
    required bool directory,
    bool missingOk = false,
  }) {
    final name = _name(path);
    Pointer<Void> handle = Pointer.fromAddress(-1);
    try {
      // FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE (7) avoids
      // spurious sharing violations on files held open with delete-sharing.
      handle = _open(name, 0x60080, 7, nullptr, 3, 0x02200000, nullptr);
      if (handle.address == -1 || handle.address == 0xffffffffffffffff) {
        final code = _lastError();
        if (missingOk && (code == 2 || code == 3)) return;
        _fail(path, code);
      }
      _protectHandle(handle, directory, path);
    } finally {
      if (handle.address != -1 && handle.address != 0xffffffffffffffff)
        _close(handle);
      malloc.free(name);
    }
  }

  static void createDirectory(String path) =>
      _withDescriptor(true, path, (attributes) {
        final name = _name(path);
        try {
          if (_mkdir(name, attributes) == 0 && _lastError() != 183) _fail(path);
        } finally {
          malloc.free(name);
        }
        protect(path, directory: true);
      });
  static void createFile(String path) =>
      _withDescriptor(false, path, (attributes) {
        final name = _name(path);
        final handle = _open(
          name,
          0x60080,
          7,
          attributes.cast(),
          1,
          0x02200000,
          nullptr,
        );
        final openError = _lastError();
        malloc.free(name);
        if (handle.address == -1 || handle.address == 0xffffffffffffffff) {
          final code = openError;
          if (code == 80 || code == 183) {
            protect(path, directory: false);
            return;
          }
          _fail(path, code);
        }
        try {
          _protectHandle(handle, false, path);
        } finally {
          _close(handle);
        }
      });
}
