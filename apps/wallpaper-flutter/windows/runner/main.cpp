#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <windows.h>

#include <filesystem>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

std::wstring QuoteWinArg(const std::wstring& value) {
  std::wstring quoted = L"\"";
  size_t backslashes = 0;
  for (const wchar_t character : value) {
    if (character == L'\\') {
      ++backslashes;
      continue;
    }
    quoted.append(backslashes * (character == L'"' ? 2 : 1), L'\\');
    if (character == L'"') quoted += L'\\';
    quoted += character;
    backslashes = 0;
  }
  quoted.append(backslashes * 2, L'\\');
  return quoted + L'"';
}

bool TryLaunchDaemonForBackground() {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return false;

  bool background = false;
  bool has_other_args = false;
  bool options = true;
  std::wstring portable_root;
  std::wstring storage_mode;

  for (int i = 1; i < argc; ++i) {
    const std::wstring arg = argv[i];
    if (options && arg == L"--") {
      options = false;
    } else if (options && arg == L"--background") {
      background = true;
    } else if (options && arg == L"--portable-root" && i + 1 < argc) {
      portable_root = argv[++i];
    } else if (options && arg.rfind(L"--portable-root=", 0) == 0) {
      portable_root = arg.substr(16);
    } else if (options && arg == L"--storage-mode" && i + 1 < argc) {
      storage_mode = argv[++i];
    } else if (options && arg.rfind(L"--storage-mode=", 0) == 0) {
      storage_mode = arg.substr(15);
    } else {
      has_other_args = true;
      break;
    }
  }
  ::LocalFree(argv);

  if (!background || has_other_args) return false;

  std::wstring exe(32768, L'\0');
  const DWORD len =
      ::GetModuleFileNameW(nullptr, exe.data(), static_cast<DWORD>(exe.size()));
  if (len == 0 || len >= exe.size()) return false;
  exe.resize(len);

  std::error_code ec;
  const std::filesystem::path daemon_path =
      std::filesystem::path(exe).parent_path() / L"still_daemon.exe";
  if (!std::filesystem::is_regular_file(daemon_path, ec)) return false;

  std::wstring command = QuoteWinArg(daemon_path.wstring());
  if (!portable_root.empty()) {
    command += L" --portable-root " + QuoteWinArg(portable_root);
  }
  if (!storage_mode.empty()) {
    command += L" --storage-mode " + QuoteWinArg(storage_mode);
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  if (!::CreateProcessW(daemon_path.c_str(), command.data(), nullptr, nullptr,
                        FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
    return false;
  }
  if (pi.hThread) ::CloseHandle(pi.hThread);
  if (pi.hProcess) ::CloseHandle(pi.hProcess);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  if (TryLaunchDaemonForBackground()) {
    return EXIT_SUCCESS;
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, true);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Still", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
