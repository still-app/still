#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>
#include <winrt/Windows.Networking.Connectivity.h>

#include "desktop_widgets.h"
#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "utils.h"

namespace {

constexpr UINT kTrayMessage = WM_APP + 1;
constexpr UINT kFinishQuitMessage = WM_APP + 2;
constexpr UINT kQuitFailedMessage = WM_APP + 3;
constexpr UINT kTrayShowCommand = 41001;
constexpr UINT kTrayQuitCommand = 41002;
constexpr UINT kTrayNextWallpaperCommand = 41003;
constexpr UINT kTrayTogglePlaybackCommand = 41004;
constexpr UINT kTrayFavoriteCurrentCommand = 41005;
constexpr UINT_PTR kDataMaintenanceTimer = 0x53544d41;
constexpr wchar_t kStartupRegistryPath[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kStartupRegistryValue[] = L"StillWallpaper";

bool SystemUsesChinese() {
  return PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE;
}

bool g_tray_chinese = SystemUsesChinese();

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return {};
  const int length = MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0);
  std::wstring converted(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(),
                      static_cast<int>(value.size()), converted.data(), length);
  return converted;
}

std::wstring CurrentExecutablePath() {
  std::wstring value(32768, L'\0');
  const DWORD length = GetModuleFileNameW(
      nullptr, value.data(), static_cast<DWORD>(value.size()));
  if (length == 0 || length >= value.size()) return {};
  value.resize(length);
  return value;
}

std::wstring QuoteArgument(const std::wstring& value) {
  std::wstring quoted = L"\"";
  size_t backslashes = 0;
  for (const wchar_t character : value) {
    if (character == L'\\') { ++backslashes; continue; }
    quoted.append(backslashes * (character == L'"' ? 2 : 1), L'\\');
    if (character == L'"') quoted += L'\\';
    quoted += character;
    backslashes = 0;
  }
  quoted.append(backslashes * 2, L'\\');
  return quoted + L'"';
}

std::wstring SiblingDaemonPath() {
  const std::wstring executable = CurrentExecutablePath();
  if (executable.empty()) return {};
  std::error_code error;
  const std::filesystem::path candidate =
      std::filesystem::path(executable).parent_path() / L"still_daemon.exe";
  if (std::filesystem::is_regular_file(candidate, error)) {
    return candidate.wstring();
  }
  return {};
}

void StopSiblingDaemon(const std::wstring& root) {
  if (root.empty()) return;
  const std::wstring identity = RootInstance::DaemonIdentity(root);
  if (identity.empty()) return;
  struct DaemonSearch {
    const wchar_t* identity;
    HWND window;
  } search{identity.c_str(), nullptr};
  EnumWindows(
      [](HWND found, LPARAM parameter) -> BOOL {
        auto* s = reinterpret_cast<DaemonSearch*>(parameter);
        if (GetPropW(found, s->identity) != nullptr) {
          s->window = found;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&search));
  if (search.window != nullptr) {
    DWORD_PTR result = 0;
    SendMessageTimeoutW(search.window, WM_CLOSE, 0, 0,
                        SMTO_ABORTIFHUNG | SMTO_BLOCK, 2000, &result);
  }
}

bool LaunchSiblingDaemon(const std::wstring& root, bool chinese) {
  const std::wstring daemon = SiblingDaemonPath();
  if (daemon.empty()) return false;
  std::wstring command = QuoteArgument(daemon);
  if (!root.empty()) {
    command += L" --portable-root " + QuoteArgument(root);
  }
  command += chinese ? L" --locale zh" : L" --locale en";
  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  if (!CreateProcessW(daemon.c_str(), command.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
    return false;
  }
  if (pi.hThread) CloseHandle(pi.hThread);
  if (pi.hProcess) CloseHandle(pi.hProcess);
  return true;
}

std::wstring StartupCommand(const std::wstring& data_root = {}) {
  const std::wstring daemon = SiblingDaemonPath();
  if (!daemon.empty()) {
    return QuoteArgument(daemon) +
           (data_root.empty() ? L"" : L" --portable-root " + QuoteArgument(data_root));
  }
  const std::wstring executable = CurrentExecutablePath();
  if (executable.empty()) return {};
  return QuoteArgument(executable) +
         (data_root.empty() ? L"" : L" --portable-root " + QuoteArgument(data_root)) +
         L" --background";
}

LSTATUS ReadStartupCommand(std::wstring* actual) {
  DWORD bytes = 0;
  LSTATUS status = RegGetValueW(
      HKEY_CURRENT_USER, kStartupRegistryPath, kStartupRegistryValue,
      RRF_RT_REG_SZ, nullptr, nullptr, &bytes);
  if (status != ERROR_SUCCESS) return status;
  if (bytes < sizeof(wchar_t)) return ERROR_INVALID_DATA;
  actual->assign(bytes / sizeof(wchar_t), L'\0');
  status = RegGetValueW(HKEY_CURRENT_USER, kStartupRegistryPath,
                        kStartupRegistryValue, RRF_RT_REG_SZ, nullptr,
                        actual->data(), &bytes);
  if (status != ERROR_SUCCESS) return status;
  if (!actual->empty() && actual->back() == L'\0') actual->pop_back();
  return ERROR_SUCCESS;
}

enum class StartupRegistration { foreign, legacy, current };

StartupRegistration MatchStartupRegistration(const std::wstring& actual,
                                             const std::wstring& data_root) {
  if (actual.find(L'\0') != std::wstring::npos) return StartupRegistration::foreign;
  int count = 0;
  auto** arguments = CommandLineToArgvW(actual.c_str(), &count);
  if (!arguments) return StartupRegistration::foreign;
  StartupRegistration matched = StartupRegistration::foreign;
  const std::wstring daemon = SiblingDaemonPath();
  if (count >= 1 && !daemon.empty() && std::filesystem::path(arguments[0]).is_absolute() &&
      RootInstance::SameFile(arguments[0], daemon)) {
    if (count == 1) {
      matched = StartupRegistration::legacy;
    } else if (count == 3 && std::wstring(arguments[1]) == L"--portable-root" &&
               std::filesystem::path(arguments[2]).is_absolute() &&
               RootInstance::SameDirectory(arguments[2], data_root)) {
      matched = StartupRegistration::current;
    }
  } else if (count >= 2 && std::filesystem::path(arguments[0]).is_absolute() &&
             RootInstance::SameFile(arguments[0], CurrentExecutablePath())) {
    if (!daemon.empty()) {
      // Automatically migrate desktop `--background` startup entries to `still_daemon.exe`.
      if ((count == 2 && std::wstring(arguments[1]) == L"--background") ||
          (count == 4 && std::wstring(arguments[1]) == L"--portable-root" &&
           std::wstring(arguments[3]) == L"--background" &&
           std::filesystem::path(arguments[2]).is_absolute() &&
           RootInstance::SameDirectory(arguments[2], data_root))) {
        matched = StartupRegistration::legacy;
      }
    } else if (count == 2 && std::wstring(arguments[1]) == L"--background") {
      matched = StartupRegistration::legacy;
    } else if (count == 4 && std::wstring(arguments[1]) == L"--portable-root" &&
               std::wstring(arguments[3]) == L"--background" &&
               std::filesystem::path(arguments[2]).is_absolute() &&
               RootInstance::SameDirectory(arguments[2], data_root)) {
      matched = StartupRegistration::current;
    }
  }
  LocalFree(arguments);
  return matched;
}

LSTATUS SetLaunchAtStartupEnabled(bool enabled, const std::wstring& data_root) {
  if (!enabled) {
    std::wstring actual;
    const LSTATUS read = ReadStartupCommand(&actual);
    if (read == ERROR_FILE_NOT_FOUND) return ERROR_SUCCESS;
    if (read != ERROR_SUCCESS) return read;
    if (MatchStartupRegistration(actual, data_root) == StartupRegistration::foreign) return ERROR_SUCCESS;
  }
  HKEY key = nullptr;
  LSTATUS status = RegCreateKeyExW(
      HKEY_CURRENT_USER, kStartupRegistryPath, 0, nullptr, 0, KEY_SET_VALUE,
      nullptr, &key, nullptr);
  if (status != ERROR_SUCCESS) return status;
  if (enabled) {
    const std::wstring command = StartupCommand(data_root);
    if (command.empty()) { RegCloseKey(key); return ERROR_FILE_NOT_FOUND; }
    status = RegSetValueExW(
        key, kStartupRegistryValue, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(command.c_str()),
        static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
  } else {
    status = RegDeleteValueW(key, kStartupRegistryValue);
    if (status == ERROR_FILE_NOT_FOUND) status = ERROR_SUCCESS;
  }
  RegCloseKey(key);
  return status;
}

LSTATUS IsLaunchAtStartupEnabled(const std::wstring& data_root, bool* enabled) {
  std::wstring actual;
  const LSTATUS status = ReadStartupCommand(&actual);
  *enabled = false;
  if (status == ERROR_FILE_NOT_FOUND) return ERROR_SUCCESS;
  if (status != ERROR_SUCCESS) return status;
  const auto registration = MatchStartupRegistration(actual, data_root);
  if (registration == StartupRegistration::legacy) {
    const LSTATUS migration = SetLaunchAtStartupEnabled(true, data_root);
    *enabled = migration == ERROR_SUCCESS;
    return migration;
  }
  *enabled = registration == StartupRegistration::current;
  return ERROR_SUCCESS;
}

const flutter::EncodableMap* ArgumentsMap(
    const flutter::MethodCall<flutter::EncodableValue>& call) {
  return std::get_if<flutter::EncodableMap>(call.arguments());
}

std::optional<std::string> StringArgument(
    const flutter::EncodableMap* arguments, const std::string& key) {
  if (arguments == nullptr) return std::nullopt;
  const auto found = arguments->find(flutter::EncodableValue(key));
  if (found == arguments->end()) return std::nullopt;
  const auto* value = std::get_if<std::string>(&found->second);
  return value == nullptr ? std::nullopt : std::optional(*value);
}

HRESULT PickImageFiles(HWND window, flutter::EncodableList* paths) {
  IFileOpenDialog* dialog = nullptr;
  HRESULT status = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(status)) return status;
  DWORD options = 0;
  dialog->GetOptions(&options);
  dialog->SetOptions(options | FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST | FOS_FORCEFILESYSTEM);
  const COMDLG_FILTERSPEC filters[] = {{L"Images", L"*.jpg;*.jpeg;*.png;*.webp;*.bmp"}, {L"All files", L"*.*"}};
  dialog->SetFileTypes(ARRAYSIZE(filters), filters);
  if (SUCCEEDED(status = dialog->Show(window))) {
    IShellItemArray* items = nullptr;
    if (SUCCEEDED(status = dialog->GetResults(&items))) {
      DWORD count = 0;
      items->GetCount(&count);
      for (DWORD i = 0; i < count; ++i) {
        IShellItem* item = nullptr;
        if (FAILED(items->GetItemAt(i, &item))) continue;
        PWSTR path = nullptr;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
          paths->emplace_back(Utf8FromUtf16(path));
          CoTaskMemFree(path);
        }
        item->Release();
      }
      items->Release();
    }
  }
  dialog->Release();
  return status;
}

HRESULT PickDirectory(HWND window, std::string* path) {
  IFileOpenDialog* dialog = nullptr;
  HRESULT status = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(status)) return status;
  DWORD options = 0;
  dialog->GetOptions(&options);
  dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST | FOS_FORCEFILESYSTEM);
  if (SUCCEEDED(status = dialog->Show(window))) {
    IShellItem* item = nullptr;
    if (SUCCEEDED(status = dialog->GetResult(&item))) {
      PWSTR selected = nullptr;
      if (SUCCEEDED(status = item->GetDisplayName(SIGDN_FILESYSPATH, &selected)) && selected) *path = Utf8FromUtf16(selected);
      if (selected) CoTaskMemFree(selected);
      item->Release();
    }
  }
  dialog->Release();
  return status;
}

HRESULT PickFile(HWND window, bool save, const flutter::EncodableMap* arguments,
                 std::string* path) {
  if (arguments == nullptr) return E_INVALIDARG;
  std::vector<std::string> extensions;
  const auto found = arguments->find(flutter::EncodableValue("extensions"));
  if (found != arguments->end()) {
    const auto* values = std::get_if<flutter::EncodableList>(&found->second);
    if (values == nullptr) return E_INVALIDARG;
    for (const auto& value : *values) {
      const auto* extension = std::get_if<std::string>(&value);
      if (extension == nullptr || extension->empty() ||
          extension->find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") != std::string::npos) {
        return E_INVALIDARG;
      }
      extensions.push_back(*extension);
    }
  }
  const auto suggested = StringArgument(arguments, "suggestedName");
  if (save && (!suggested.has_value() || suggested->empty() ||
               suggested->find_first_of("/\\") != std::string::npos ||
               suggested->find('\0') != std::string::npos)) return E_INVALIDARG;
  IFileDialog* dialog = nullptr;
  HRESULT status = CoCreateInstance(save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog,
                                    nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(status)) return status;
  DWORD options = 0;
  dialog->GetOptions(&options);
  dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                     (save ? FOS_OVERWRITEPROMPT : FOS_FILEMUSTEXIST));
  const auto title = StringArgument(arguments, "title");
  const std::wstring label = title.has_value() ? Utf8ToWide(*title)
      : save ? (g_tray_chinese ? L"保存文件" : L"Save file")
             : (g_tray_chinese ? L"选择文件" : L"Choose file");
  dialog->SetTitle(label.c_str());
  if (save) dialog->SetFileName(Utf8ToWide(*suggested).c_str());
  std::wstring pattern;
  for (const auto& extension : extensions) {
    if (!pattern.empty()) pattern += L";";
    pattern += L"*." + Utf8ToWide(extension);
  }
  if (!pattern.empty()) {
    const COMDLG_FILTERSPEC filters[] = {
        {g_tray_chinese ? L"所选文件类型" : L"Selected file types", pattern.c_str()},
        {g_tray_chinese ? L"所有文件" : L"All files", L"*.*"},
    };
    dialog->SetFileTypes(ARRAYSIZE(filters), filters);
    if (save) dialog->SetDefaultExtension(Utf8ToWide(extensions.front()).c_str());
  }
  status = dialog->Show(window);
  if (SUCCEEDED(status)) {
    IShellItem* item = nullptr;
    status = dialog->GetResult(&item);
    if (SUCCEEDED(status)) {
      PWSTR selected = nullptr;
      status = item->GetDisplayName(SIGDN_FILESYSPATH, &selected);
      if (SUCCEEDED(status) && selected != nullptr) *path = Utf8FromUtf16(selected);
      if (selected != nullptr) CoTaskMemFree(selected);
      item->Release();
    }
  }
  dialog->Release();
  return status;
}

void RegisterPlatformChannel(flutter::FlutterEngine* engine) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "com.still.app/platform",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "networkType") {
      try {
        using namespace winrt::Windows::Networking::Connectivity;
        const auto profile = NetworkInformation::GetInternetConnectionProfile();
        const std::string type =
            !profile || profile.GetNetworkConnectivityLevel() == NetworkConnectivityLevel::None
                ? "offline"
                : profile.IsWlanConnectionProfile() ? "wifi" : "other";
        result->Success(flutter::EncodableValue(type));
      } catch (const winrt::hresult_error&) {
        result->Success(flutter::EncodableValue("unknown"));
      }
      return;
    }
    result->NotImplemented();
  });
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
RegisterWindowChannel(
    flutter::FlutterEngine* engine, HWND window, RootInstance* instance,
    std::function<void()> on_ready,
    std::function<void(bool, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>)> on_maintenance,
    std::function<void(const std::wstring&, bool)> on_claimed,
    std::function<void(const std::string&)> on_update_tray_tooltip) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "com.still.app/window",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [window, instance, on_ready, on_maintenance, on_claimed,
       on_update_tray_tooltip](const auto& call, auto result) {
        const std::string& method = call.method_name();
        if (method == "claimDataRoot") {
          const auto* map = ArgumentsMap(call);
          const auto root = StringArgument(map, "dataRoot");
          const auto args = map ? map->find(flutter::EncodableValue("arguments")) : flutter::EncodableMap::const_iterator{};
          const auto bg = map ? map->find(flutter::EncodableValue("background")) : flutter::EncodableMap::const_iterator{};
          const auto* values = map && args != map->end() ? std::get_if<flutter::EncodableList>(&args->second) : nullptr;
          const auto* background = map && bg != map->end() ? std::get_if<bool>(&bg->second) : nullptr;
          if (!root || root->find('\0') != std::string::npos ||
              !std::filesystem::path(Utf8ToWide(*root)).is_absolute() || !values || !background) {
            result->Error("instance_claim_failed", "Expected an absolute dataRoot, launch arguments and background flag");
            return;
          }
          std::vector<std::wstring> arguments;
          for (const auto& value : *values) {
            const auto* text = std::get_if<std::string>(&value);
            if (!text) { result->Error("instance_claim_failed", "Expected string launch arguments"); return; }
            arguments.push_back(Utf8ToWide(*text));
          }
          std::string error;
          const std::wstring wide_root = Utf8ToWide(*root);
          const auto claim = instance->Acquire(window, wide_root, arguments, *background, &error);
          if (claim == RootInstance::Claim::failed) { result->Error("instance_claim_failed", error); return; }
          if (claim == RootInstance::Claim::owner) on_claimed(wide_root, *background);
          result->Success(flutter::EncodableValue(claim == RootInstance::Claim::owner));
          return;
        } else if (method == "applicationReady") {
          on_ready();
        } else if (method == "setDataMaintenance") {
          const auto* enabled = std::get_if<bool>(call.arguments());
          if (!enabled) { result->Error("data_maintenance_failed", "Expected a maintenance boolean"); return; }
          on_maintenance(*enabled, std::move(result));
          return;
        } else if (method == "show") {
          ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
          SetForegroundWindow(window);
        } else if (method == "minimize") {
          ShowWindow(window, SW_MINIMIZE);
        } else if (method == "toggleMaximize") {
          ShowWindow(window, IsZoomed(window) ? SW_RESTORE : SW_MAXIMIZE);
        } else if (method == "close") {
          PostMessage(window, WM_CLOSE, 0, 0);
        } else if (method == "quit") {
          PostMessage(window, WM_COMMAND, kTrayQuitCommand, 0);
        } else if (method == "setLocale") {
          const auto* language = std::get_if<std::string>(call.arguments());
          g_tray_chinese = language == nullptr ? SystemUsesChinese()
                                               : language->rfind("zh", 0) == 0;
        } else if (method == "updateTrayTooltip") {
          const auto* tooltip = std::get_if<std::string>(call.arguments());
          if (tooltip == nullptr) { result->Error("invalid_tooltip", "Expected a tooltip string"); return; }
          on_update_tray_tooltip(*tooltip);
        } else if (method == "isLaunchAtStartupEnabled") {
          const auto root = StringArgument(ArgumentsMap(call), "dataRoot");
          if (!root || root->find('\0') != std::string::npos ||
              !std::filesystem::path(Utf8ToWide(*root)).is_absolute()) {
            result->Error("invalid_startup_value", "Expected an absolute dataRoot");
            return;
          }
          bool enabled = false;
          const LSTATUS status = IsLaunchAtStartupEnabled(Utf8ToWide(*root), &enabled);
          if (status != ERROR_SUCCESS) {
            result->Error("startup_update_failed", "Windows could not inspect or migrate the startup registration",
                          flutter::EncodableValue(static_cast<int>(status)));
            return;
          }
          result->Success(flutter::EncodableValue(enabled));
          return;
        } else if (method == "setLaunchAtStartupEnabled") {
          const auto* arguments = ArgumentsMap(call);
          const auto root = StringArgument(arguments, "dataRoot");
          const auto found = arguments == nullptr ? flutter::EncodableMap::const_iterator{} : arguments->find(flutter::EncodableValue("enabled"));
          const auto* enabled = arguments != nullptr && found != arguments->end() ? std::get_if<bool>(&found->second) : nullptr;
          if (enabled == nullptr || !root || root->find('\0') != std::string::npos ||
              !std::filesystem::path(Utf8ToWide(*root)).is_absolute()) {
            result->Error("invalid_startup_value", "Expected enabled and an absolute dataRoot");
            return;
          }
          const LSTATUS status = SetLaunchAtStartupEnabled(*enabled, Utf8ToWide(*root));
          if (status != ERROR_SUCCESS) {
            result->Error("startup_update_failed", "Windows could not update the startup registration",
                          flutter::EncodableValue(static_cast<int>(status)));
            return;
          }
        } else if (method == "startDrag") {
          ReleaseCapture();
          result->Success();
          PostMessage(window, WM_NCLBUTTONDOWN, HTCAPTION, GetMessagePos());
          return;
        } else if (method == "pickImages") {
          flutter::EncodableList paths;
          const HRESULT status = PickImageFiles(window, &paths);
          if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) { result->Success(flutter::EncodableValue(paths)); return; }
          if (FAILED(status)) { result->Error("file_picker_failed", "Windows could not open the image picker"); return; }
          result->Success(flutter::EncodableValue(paths));
          return;
        } else if (method == "pickDirectory") {
          std::string path;
          const HRESULT status = PickDirectory(window, &path);
          if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) { result->Success(); return; }
          if (FAILED(status)) { result->Error("directory_picker_failed", "Windows could not open the folder picker"); return; }
          result->Success(flutter::EncodableValue(path));
          return;
        } else if (method == "pickFile" || method == "saveFile") {
          std::string path;
          const HRESULT status = PickFile(window, method == "saveFile", ArgumentsMap(call), &path);
          if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) { result->Success(); return; }
          if (FAILED(status)) {
            result->Error(status == E_INVALIDARG ? "invalid_file_options" : "file_picker_failed",
                          "Windows could not complete file selection");
            return;
          }
          result->Success(flutter::EncodableValue(path));
          return;
        } else if (method == "openExternal") {
          const auto* uri = std::get_if<std::string>(call.arguments());
          if (uri == nullptr) { result->Error("invalid_uri", "Expected a source URI string"); return; }
          const std::wstring wide_uri = Utf8ToWide(*uri);
          const HINSTANCE opened = ShellExecuteW(window, L"open", wide_uri.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
          if (reinterpret_cast<INT_PTR>(opened) <= 32) { result->Error("open_failed", "Windows could not open the URI"); return; }
          result->Success(flutter::EncodableValue(true));
          return;
        } else {
          result->NotImplemented();
          return;
        }
        result->Success();
      });
  return channel;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  // Win32Window::Create calls virtual OnDestroy even before the first HWND.
  // Initialize the receipt state here, after that preliminary cleanup.
  data_barrier_ = std::make_shared<DataMaintenanceBarrier>();
  lifetime_ = std::make_shared<int>(0);
  owns_data_root_ = false;
  claimed_data_root_.clear();
  handoff_to_daemon_ = false;
  quit_pending_ = false;
  if (!Win32Window::OnCreate()) return false;

  taskbar_created_message_ = RegisterWindowMessageW(L"TaskbarCreated");
  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) return false;
  RegisterPlugins(flutter_controller_->engine());
  window_channel_ = RegisterWindowChannel(
      flutter_controller_->engine(), GetHandle(), &root_instance_,
      [this]() {
        application_ready_ = true;
        data_barrier_->ApplicationReady();
        auto pending = std::move(pending_external_arguments_);
        pending_external_arguments_.clear();
        for (auto& command : pending) ForwardExternalArguments(std::move(command));
      },
      [this](bool enabled, auto result) { SetDataMaintenance(enabled, std::move(result)); },
      [this](const std::wstring& root, bool background) {
        owns_data_root_ = true;
        claimed_data_root_ = root;
        start_hidden_ = background;
        StopSiblingDaemon(claimed_data_root_);
        AddTrayIcon();
        if (!background) ShowFromTray();
      },
      [this](const std::string& tooltip) { UpdateTrayTooltip(tooltip); });
  RegisterPlatformChannel(flutter_controller_->engine());
  desktop_widgets_ = std::make_unique<DesktopWidgetHost>(flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  DragAcceptFiles(GetHandle(), TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_hidden_) this->Show();
  });
  flutter_controller_->ForceRedraw();
  return true;
}

void FlutterWindow::OnDestroy() {
  DragAcceptFiles(GetHandle(), FALSE);
  lifetime_.reset();
  root_instance_.StopAccepting();
  RemoveTrayIcon();
  KillTimer(GetHandle(), kDataMaintenanceTimer);
  if (data_barrier_) data_barrier_->Stop();
  desktop_widgets_.reset();
  if (window_channel_) window_channel_->SetMethodCallHandler(nullptr);
  window_channel_.reset();
  flutter_controller_ = nullptr;
  data_barrier_.reset();
  Win32Window::OnDestroy();
}

LRESULT FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
    if (result) return *result;
  }

  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    if (owns_data_root_) {
      tray_icon_added_ = false;
      AddTrayIcon();
    }
    return 0;
  }

  switch (message) {
    case kFinishQuitMessage:
      if (quit_pending_) FinishQuit();
      return 0;
    case kQuitFailedMessage: {
      quit_pending_ = false;
      const std::wstring text = (g_tray_chinese
          ? L"数据尚未安全保存，Still 已保留运行。请稍后再次退出。\n\n"
          : L"Still could not finish saving its data and is still running. Try quitting again.\n\n") + Utf8ToWide(quit_error_);
      MessageBoxW(hwnd, text.c_str(), g_tray_chinese ? L"暂未退出 Still" : L"Still is still running", MB_OK | MB_ICONWARNING);
      return 0;
    }
    case WM_TIMER:
      if (wparam == kDataMaintenanceTimer && data_barrier_) {
        KillTimer(hwnd, kDataMaintenanceTimer);
        data_barrier_->Timeout();
        return 0;
      }
      break;
    case WM_COPYDATA: {
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      return root_instance_.Receive(data, [this](std::vector<std::wstring> values, bool background) {
        if (!data_barrier_) return false;
        const auto ticket = data_barrier_->Accept();
        if (!ticket) return false;
        std::vector<std::string> arguments;
        arguments.emplace_back("--");
        for (const auto& value : values) arguments.push_back(Utf8FromUtf16(value.c_str()));
        PendingExternalCommand command{ticket, std::move(arguments)};
        if (application_ready_) ForwardExternalArguments(std::move(command));
        else pending_external_arguments_.push_back(std::move(command));
        if (!background) ShowFromTray();
        return true;
      }) ? TRUE : FALSE;
    }
    case WM_DROPFILES: {
      HDROP drop = reinterpret_cast<HDROP>(wparam);
      const UINT total = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      const UINT count = total > 1024 ? 1024 : total;
      std::vector<std::string> arguments;
      if (count > 0) {
        arguments.reserve(static_cast<size_t>(count) + 1);
        arguments.emplace_back("--");
        for (UINT i = 0; i < count; ++i) {
          const UINT chars = DragQueryFileW(drop, i, nullptr, 0);
          if (chars == 0 || chars > 32767) continue;
          std::wstring path(static_cast<size_t>(chars) + 1, L'\0');
          if (DragQueryFileW(drop, i, path.data(), chars + 1) > 0) {
            arguments.push_back(Utf8FromUtf16(path.c_str()));
          }
        }
      }
      DragFinish(drop);
      if (arguments.size() > 1 && data_barrier_) {
        if (const auto ticket = data_barrier_->Accept()) {
          PendingExternalCommand command{ticket, std::move(arguments)};
          if (application_ready_) ForwardExternalArguments(std::move(command));
          else pending_external_arguments_.push_back(std::move(command));
        }
      }
      return 0;
    }
    case WM_DISPLAYCHANGE:
      if (window_channel_) window_channel_->InvokeMethod("displaysChanged", nullptr);
      if (desktop_widgets_) desktop_widgets_->NotifyDisplaysChanged();
      break;
    case WM_POWERBROADCAST:
      if ((wparam == PBT_APMRESUMEAUTOMATIC || wparam == PBT_APMRESUMESUSPEND) && window_channel_) {
        window_channel_->InvokeMethod("systemWake", nullptr);
      }
      return TRUE;
    case WM_CLOSE:
      if (!owns_data_root_ || !tray_icon_added_) {
        handoff_to_daemon_ = false;
        RequestQuit();
        return 0;
      }
      if (!SiblingDaemonPath().empty() &&
          (!desktop_widgets_ || !desktop_widgets_->HasActiveWidgets()) &&
          !claimed_data_root_.empty()) {
        handoff_to_daemon_ = true;
        RequestQuit();
        return 0;
      }
      ShowWindow(hwnd, SW_HIDE);
      SetProcessWorkingSetSize(GetCurrentProcess(), static_cast<SIZE_T>(-1),
                               static_cast<SIZE_T>(-1));
      return 0;
    case WM_QUERYENDSESSION:
      // Never block Windows logoff/shutdown unconditionally; begin graceful save
      // immediately and allow Windows to proceed to WM_ENDSESSION.
      if (owns_data_root_ && !quit_pending_) RequestQuit();
      return TRUE;
    case WM_ENDSESSION:
      if (wparam == TRUE) {
        root_instance_.StopAccepting();
        desktop_widgets_.reset();
        RemoveTrayIcon();
        DestroyWindow(hwnd);
      } else {
        quit_pending_ = false;
      }
      return 0;
    case kTrayMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        ShowFromTray();
      } else if (lparam == WM_RBUTTONUP) {
        POINT cursor{};
        GetCursorPos(&cursor);
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, kTrayShowCommand,
                    g_tray_chinese ? L"打开 Still" : L"Open Still");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, kTrayNextWallpaperCommand,
                    g_tray_chinese ? L"下一张壁纸" : L"Next Wallpaper");
        AppendMenuW(menu, MF_STRING, kTrayTogglePlaybackCommand,
                    g_tray_chinese ? L"播放 / 暂停轮换" : L"Play / Pause Rotation");
        AppendMenuW(menu, MF_STRING, kTrayFavoriteCurrentCommand,
                    g_tray_chinese ? L"收藏当前壁纸" : L"Favorite Current");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, kTrayQuitCommand,
                    g_tray_chinese ? L"退出 Still" : L"Quit Still");
        SetForegroundWindow(hwnd);
        TrackPopupMenu(menu, TPM_RIGHTBUTTON, cursor.x, cursor.y, 0, hwnd, nullptr);
        PostMessage(hwnd, WM_NULL, 0, 0);
        DestroyMenu(menu);
      }
      return 0;
    case WM_COMMAND:
      switch (LOWORD(wparam)) {
        case kTrayShowCommand: ShowFromTray(); return 0;
        case kTrayNextWallpaperCommand: InvokeTrayAction("next_wallpaper"); return 0;
        case kTrayTogglePlaybackCommand: InvokeTrayAction("toggle_playback"); return 0;
        case kTrayFavoriteCurrentCommand: InvokeTrayAction("favorite_current"); return 0;
        case kTrayQuitCommand:
          handoff_to_daemon_ = false;
          RequestQuit();
          return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

void FlutterWindow::RequestQuit() {
  if (quit_pending_) return;
  quit_pending_ = true;
  if (!owns_data_root_) { FinishQuit(); return; }
  if (!window_channel_) { QuitFailed("The shutdown handler is unavailable."); return; }
  const std::weak_ptr<int> lifetime = lifetime_;
  window_channel_->InvokeMethod(
      "prepareToQuit", nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [this, lifetime](const auto*) {
            if (!lifetime.expired()) PostMessage(GetHandle(), kFinishQuitMessage, 0, 0);
          },
          [this, lifetime](const auto& code, const auto& message, const auto*) {
            if (!lifetime.expired()) QuitFailed(code + ": " + message);
          },
          [this, lifetime]() {
            if (!lifetime.expired()) QuitFailed("The shutdown handler is unavailable.");
          }));
}

void FlutterWindow::FinishQuit() {
  const bool handoff = handoff_to_daemon_;
  const std::wstring root = claimed_data_root_;
  handoff_to_daemon_ = false;
  root_instance_.StopAccepting();
  desktop_widgets_.reset();
  RemoveTrayIcon();
  if (handoff && !root.empty()) {
    LaunchSiblingDaemon(root, g_tray_chinese);
  }
  DestroyWindow(GetHandle());
  PostQuitMessage(0);
}

void FlutterWindow::QuitFailed(const std::string& message) {
  // Never enter a modal message loop inside a Flutter reply callback: a retry
  // could otherwise destroy the engine before the first callback unwinds.
  handoff_to_daemon_ = false;
  quit_error_ = message;
  PostMessage(GetHandle(), kQuitFailedMessage, 0, 0);
}

void FlutterWindow::ForwardExternalArguments(PendingExternalCommand command) {
  if (!window_channel_) {
    data_barrier_->Complete(command.ticket, false, "The Flutter command handler is unavailable.");
    return;
  }
  flutter::EncodableList values;
  values.reserve(command.arguments.size());
  for (const auto& argument : command.arguments) values.emplace_back(argument);
  const std::weak_ptr<DataMaintenanceBarrier> barrier = data_barrier_;
  const auto ticket = command.ticket;
  window_channel_->InvokeMethod(
      "externalCommand", std::make_unique<flutter::EncodableValue>(values),
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [barrier, ticket](const auto*) {
            if (auto state = barrier.lock()) state->Complete(ticket, true);
          },
          [barrier, ticket](const auto& code, const auto& message, const auto*) {
            if (auto state = barrier.lock())
              state->Complete(ticket, false, "External command failed: " + code + ": " + message);
          },
          [barrier, ticket]() {
            if (auto state = barrier.lock())
              state->Complete(ticket, false, "The Flutter external-command handler is unavailable.");
          }));
}

void FlutterWindow::SetDataMaintenance(
    bool enabled,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!data_barrier_) { result->Error("data_maintenance_failed", "The application is shutting down."); return; }
  if (!enabled) {
    std::string error;
    if (!data_barrier_->Open(&error)) result->Error("data_maintenance_failed", error);
    else result->Success();
    return;
  }
  if (data_barrier_->waiting()) {
    result->Error("data_maintenance_failed", "A data-maintenance barrier is already pending.");
    return;
  }
  const HWND window = GetHandle();
  const std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> response(std::move(result));
  data_barrier_->Close([window, response](bool success, const std::string& error) {
    KillTimer(window, kDataMaintenanceTimer);
    if (success) response->Success();
    else response->Error("data_maintenance_failed", error);
  });
  if (data_barrier_->waiting() && !SetTimer(window, kDataMaintenanceTimer, 15000, nullptr)) {
    data_barrier_->Timeout();
  }
}

void FlutterWindow::AddTrayIcon() {
  if (owns_tray_hicon_ && tray_icon_.hIcon != nullptr) {
    DestroyIcon(tray_icon_.hIcon);
    tray_icon_.hIcon = nullptr;
    owns_tray_hicon_ = false;
  }
  tray_icon_ = {};
  tray_icon_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_icon_.hWnd = GetHandle();
  tray_icon_.uID = 1;
  tray_icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_icon_.uCallbackMessage = kTrayMessage;
  HICON icon = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  if (icon != nullptr) {
    tray_icon_.hIcon = icon;
    owns_tray_hicon_ = true;
  } else {
    tray_icon_.hIcon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
    owns_tray_hicon_ = false;
  }
  constexpr size_t kMaxTipLength = ARRAYSIZE(tray_icon_.szTip) - 1;
  wcsncpy_s(tray_icon_.szTip, tray_tooltip_.c_str(), kMaxTipLength);
  tray_icon_added_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_) == TRUE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_icon_added_) { Shell_NotifyIconW(NIM_DELETE, &tray_icon_); tray_icon_added_ = false; }
  if (owns_tray_hicon_ && tray_icon_.hIcon) { DestroyIcon(tray_icon_.hIcon); tray_icon_.hIcon = nullptr; owns_tray_hicon_ = false; }
}

void FlutterWindow::UpdateTrayTooltip(const std::string& tooltip) {
  std::wstring wide = tooltip.empty() ? L"Still" : Utf8ToWide(tooltip);
  constexpr size_t kMaxTipLength = ARRAYSIZE(tray_icon_.szTip) - 1;
  if (wide.size() > kMaxTipLength) {
    wide.resize(kMaxTipLength);
    if (!wide.empty() && IS_HIGH_SURROGATE(wide.back())) wide.pop_back();
  }
  tray_tooltip_ = wide;
  if (!tray_icon_added_) return;
  tray_icon_.uFlags = NIF_TIP;
  wcsncpy_s(tray_icon_.szTip, tray_tooltip_.c_str(), kMaxTipLength);
  Shell_NotifyIconW(NIM_MODIFY, &tray_icon_);
}

void FlutterWindow::InvokeTrayAction(const std::string& action) {
  if (window_channel_) window_channel_->InvokeMethod("trayAction", std::make_unique<flutter::EncodableValue>(action));
}

void FlutterWindow::ShowFromTray() {
  const HWND hwnd = GetHandle();
  if (!hwnd) return;
  ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  BringWindowToTop(hwnd);
  SetForegroundWindow(hwnd);
}
