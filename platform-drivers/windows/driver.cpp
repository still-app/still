#include <windows.h>
#include <shellscalingapi.h>
#include <shobjidl.h>

#ifdef _MSC_VER
#pragma comment(lib, "shcore.lib")
#endif

#include <algorithm>
#include <cctype>
#include <iostream>
#include <map>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

#include "../common/json_parser.h"

namespace {
std::string utf8(const wchar_t* value) {
  if (value == nullptr || *value == L'\0') return {};
  const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, -1, nullptr, 0, nullptr, nullptr);
  if (bytes <= 0) throw std::runtime_error("Invalid UTF-16 text");
  std::string output(static_cast<size_t>(bytes), '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value, -1, output.data(), bytes, nullptr, nullptr);
  output.pop_back();
  return output;
}

std::wstring wide(const std::string& value) {
  if (value.find('\0') != std::string::npos) throw std::runtime_error("Invalid embedded NUL");
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), nullptr, 0);
  if (count <= 0 && !value.empty()) throw std::runtime_error("Invalid UTF-8 text");
  std::wstring result(static_cast<size_t>(count), L'\0');
  if (count != 0) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), result.data(), count);
  return result;
}

std::wstring normalize_windows_path(std::wstring path) {
  if (path.rfind(L"\\\\?\\", 0) == 0) path.erase(0, 4);
  for (wchar_t& ch : path) {
    if (ch == L'/') ch = L'\\';
  }
  while (path.size() > 3 && path.back() == L'\\') path.pop_back();
  return path;
}

bool same_windows_path(const std::wstring& lhs, const std::wstring& rhs) {
  const std::wstring a = normalize_windows_path(lhs);
  const std::wstring b = normalize_windows_path(rhs);
  return CompareStringOrdinal(a.c_str(), static_cast<int>(a.size()), b.c_str(),
                              static_cast<int>(b.size()), TRUE) == CSTR_EQUAL;
}

std::map<std::wstring, std::string> query_friendly_monitor_names() {
  std::map<std::wstring, std::string> names;
  UINT32 path_count = 0, mode_count = 0;
  if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count, &mode_count) != ERROR_SUCCESS ||
      path_count == 0) {
    return names;
  }
  std::vector<DISPLAYCONFIG_PATH_INFO> paths(path_count);
  std::vector<DISPLAYCONFIG_MODE_INFO> modes(mode_count);
  if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count, paths.data(), &mode_count,
                         modes.data(), nullptr) != ERROR_SUCCESS) {
    return names;
  }
  paths.resize(path_count);
  for (const auto& path : paths) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME source{};
    source.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    source.header.size = sizeof(source);
    source.header.adapterId = path.sourceInfo.adapterId;
    source.header.id = path.sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&source.header) != ERROR_SUCCESS) continue;

    DISPLAYCONFIG_TARGET_DEVICE_NAME target{};
    target.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
    target.header.size = sizeof(target);
    target.header.adapterId = path.targetInfo.adapterId;
    target.header.id = path.targetInfo.id;
    if (DisplayConfigGetDeviceInfo(&target.header) != ERROR_SUCCESS) continue;

    if (target.flags.friendlyNameFromEdid && target.monitorFriendlyDeviceName[0] != L'\0') {
      names[source.viewGdiDeviceName] = utf8(target.monitorFriendlyDeviceName);
    } else if (target.monitorFriendlyDeviceName[0] != L'\0' &&
               names.find(source.viewGdiDeviceName) == names.end()) {
      names[source.viewGdiDeviceName] = utf8(target.monitorFriendlyDeviceName);
    }
  }
  return names;
}

class Desktop {
 public:
  Desktop() {
    initialized_ = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    status_ = CoCreateInstance(CLSID_DesktopWallpaper, nullptr, CLSCTX_LOCAL_SERVER, IID_PPV_ARGS(&wallpaper_));
  }
  ~Desktop() {
    if (wallpaper_ != nullptr) wallpaper_->Release();
    if (initialized_ == S_OK || initialized_ == S_FALSE) CoUninitialize();
  }
  bool available() const { return SUCCEEDED(status_); }
  IDesktopWallpaper* get() const { return wallpaper_; }
  Desktop(const Desktop&) = delete;
  Desktop& operator=(const Desktop&) = delete;
 private:
  HRESULT initialized_ = E_FAIL;
  HRESULT status_ = E_FAIL;
  IDesktopWallpaper* wallpaper_ = nullptr;
};

struct ComString {
  LPWSTR value = nullptr;
  ~ComString() { if (value != nullptr) CoTaskMemFree(value); }
};

DESKTOP_WALLPAPER_POSITION position(const std::wstring& name) {
  if (name == L"fill") return DWPOS_FILL;
  if (name == L"fit") return DWPOS_FIT;
  if (name == L"stretch") return DWPOS_STRETCH;
  if (name == L"center") return DWPOS_CENTER;
  if (name == L"tile") return DWPOS_TILE;
  throw std::runtime_error("Unsupported wallpaper placement");
}

template <typename F> void for_each_display(Desktop& desktop, F&& callback) {
  UINT count = 0;
  if (FAILED(desktop.get()->GetMonitorDevicePathCount(&count))) throw std::runtime_error("Could not enumerate displays");
  std::set<std::string> seen;
  size_t visible = 0;
  for (UINT index = 0; index < count; ++index) {
    ComString path;
    RECT rectangle{};
    if (FAILED(desktop.get()->GetMonitorDevicePathAt(index, &path.value))) continue;
    std::string id = utf8(path.value);
    if (id.empty()) continue;
    if (FAILED(desktop.get()->GetMonitorRECT(path.value, &rectangle)) ||
        rectangle.right <= rectangle.left || rectangle.bottom <= rectangle.top) continue;
    std::transform(id.begin(), id.end(), id.begin(),
                   [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
    if (!seen.insert(std::move(id)).second) continue;
    callback(path.value, rectangle, ++visible);
  }
}

Json capabilities(Desktop& desktop) {
  Json value = json_map();
  value["adapter"] = "windows-idesktopwallpaper";
  value["desktop"] = desktop.available();
  value["lockScreen"] = false;
  value["perDisplay"] = desktop.available();
  Json placements = json_list();
  if (desktop.available()) for (const char* name : {"fill", "fit", "stretch", "center", "tile"}) placements.append(name);
  value["placements"] = placements;
  value["limitation"] = desktop.available()
      ? "Windows has no supported unpackaged lock-screen API without user-facing authorization."
      : "IDesktopWallpaper is unavailable in this session.";
  return value;
}

Json desktop_state(Desktop& desktop) {
  DESKTOP_WALLPAPER_POSITION placement{};
  DESKTOP_SLIDESHOW_STATE status{};
  COLORREF color = 0;
  if (FAILED(desktop.get()->GetPosition(&placement)) || FAILED(desktop.get()->GetBackgroundColor(&color)) ||
      FAILED(desktop.get()->GetStatus(&status)))
    throw std::runtime_error("Could not query desktop appearance");
  Json value = json_map(), displays = json_list(), shared = json_map();
  value["schemaVersion"] = int64_t{1};
  value["adapter"] = "windows-idesktopwallpaper";
  value["restoration"] = (status & DSS_SLIDESHOW) != 0 ? "image_only" : "exact";
  // Position and background color are global, even for a per-monitor image.
  value["scope"] = "all";
  shared["position"] = static_cast<int64_t>(placement);
  shared["backgroundColor"] = static_cast<int64_t>(color);
  shared["enabled"] = (status & DSS_ENABLED) != 0;
  value["sharedOptions"] = shared;
  for_each_display(desktop, [&](const wchar_t* path, RECT, size_t) {
    ComString image;
    if (FAILED(desktop.get()->GetWallpaper(path, &image.value))) throw std::runtime_error("Could not query display wallpaper");
    Json item = json_map();
    item["id"] = utf8(path);
    item["imagePath"] = utf8(image.value);
    item["options"] = json_map();
    displays.append(item);
  });
  value["displays"] = displays;
  return value;
}

bool desktop_states_equivalent(const Json& actual, const Json& expected) {
  if (actual.at("schemaVersion").integer() != expected.at("schemaVersion").integer() ||
      actual.at("adapter").string() != expected.at("adapter").string() ||
      actual.at("restoration").string() != expected.at("restoration").string() ||
      actual.at("scope").string() != expected.at("scope").string()) {
    return false;
  }
  const auto& actual_shared = actual.at("sharedOptions");
  const auto& expected_shared = expected.at("sharedOptions");
  if (actual_shared.at("enabled").boolean() != expected_shared.at("enabled").boolean() ||
      actual_shared.at("position").integer() != expected_shared.at("position").integer() ||
      actual_shared.at("backgroundColor").integer() != expected_shared.at("backgroundColor").integer()) {
    return false;
  }
  std::map<std::wstring, std::wstring> actual_map;
  for (const auto& entry : actual.at("displays").array()) {
    actual_map[wide(entry.at("id").string())] = wide(entry.at("imagePath").string());
  }
  const auto& expected_displays = expected.at("displays").array();
  if (actual_map.size() != expected_displays.size()) return false;
  for (const auto& entry : expected_displays) {
    const auto it = actual_map.find(wide(entry.at("id").string()));
    if (it == actual_map.end()) return false;
    if (!same_windows_path(it->second, wide(entry.at("imagePath").string()))) return false;
  }
  return true;
}

Json restore_desktop_state(Desktop& desktop, const Json& snapshot) {
  if (snapshot.object().size() != 6 || snapshot.at("schemaVersion").integer() != 1 || snapshot.at("adapter").string() != "windows-idesktopwallpaper" ||
      snapshot.at("restoration").string() != "exact" || snapshot.at("scope").string() != "all")
    throw std::runtime_error("Unsupported desktop snapshot");
  const auto& shared = snapshot.at("sharedOptions");
  if (shared.object().size() != 3) throw std::runtime_error("Unknown desktop option");
  const auto enabled = shared.at("enabled").boolean();
  const auto placement = shared.at("position").integer();
  const auto color = shared.at("backgroundColor").integer();
  if (placement < DWPOS_CENTER || placement > DWPOS_SPAN || color < 0 || color > 0xffffff)
    throw std::runtime_error("Invalid desktop appearance");
  std::set<std::wstring> available;
  for_each_display(desktop, [&](const wchar_t* path, RECT, size_t) { available.emplace(path); });
  std::vector<std::pair<std::wstring, std::wstring>> images;
  std::set<std::wstring> seen;
  for (const auto& entry : snapshot.at("displays").array()) {
    const auto id = wide(entry.at("id").string()), image = wide(entry.at("imagePath").string());
    if (entry.object().size() != 3 || !entry.at("options").object().empty() || !available.count(id) || !seen.insert(id).second)
      throw std::runtime_error("Invalid or unavailable snapshot display");
    if (!image.empty()) {
      const DWORD attributes = GetFileAttributesW(image.c_str());
      if (!std::filesystem::path(image).is_absolute() || attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0)
        throw std::runtime_error("Snapshot wallpaper is unavailable");
    }
    images.emplace_back(id, image);
  }
  if (seen != available || seen.empty()) throw std::runtime_error("Global appearance restore requires the complete display scope");
  for (const auto& image : images)
    if (FAILED(desktop.get()->SetWallpaper(image.first.c_str(), image.second.c_str())))
      throw std::runtime_error("Desktop restore partially failed while setting images");
  if (FAILED(desktop.get()->SetPosition(static_cast<DESKTOP_WALLPAPER_POSITION>(placement))) ||
      FAILED(desktop.get()->SetBackgroundColor(static_cast<COLORREF>(color))))
    throw std::runtime_error("Desktop restore partially failed while setting appearance");
  if (FAILED(desktop.get()->Enable(enabled))) throw std::runtime_error("Could not restore desktop visibility");
  if (!desktop_states_equivalent(desktop_state(desktop), snapshot))
    throw std::runtime_error("Restored desktop state did not match the snapshot");
  return nullptr;
}

Json dispatch(Desktop& desktop, int argc, wchar_t** argv) {
  if (argc < 2) throw std::runtime_error("Expected a driver operation");
  const std::wstring operation = argv[1];
  if (operation == L"probe") return capabilities(desktop);
  if (!desktop.available()) throw std::runtime_error("IDesktopWallpaper is unavailable");
  if (operation == L"currentDesktopState" && argc == 2) return desktop_state(desktop);
  if (operation == L"restoreDesktopState" && argc == 3) return restore_desktop_state(desktop, read_snapshot_file(std::filesystem::path(argv[2])));
  if (operation == L"listDisplays") {
    const auto friendly_names = query_friendly_monitor_names();
    Json displays = json_list();
    for_each_display(desktop, [&](const wchar_t* path, RECT rectangle, size_t ordinal) {
      Json item = json_map();
      item["id"] = utf8(path);
      const HMONITOR monitor = MonitorFromRect(&rectangle, MONITOR_DEFAULTTONULL);
      MONITORINFOEXW info{};
      info.cbSize = sizeof(info);
      const bool has_info = monitor != nullptr && GetMonitorInfoW(monitor, &info) != FALSE;
      std::string display_name = "Display " + std::to_string(ordinal);
      if (has_info) {
        const auto found = friendly_names.find(info.szDevice);
        if (found != friendly_names.end() && !found->second.empty()) {
          display_name = found->second;
        }
      }
      item["name"] = display_name;
      item["width"] = static_cast<int64_t>(rectangle.right - rectangle.left);
      item["height"] = static_cast<int64_t>(rectangle.bottom - rectangle.top);
      UINT dpi_x = 96, dpi_y = 96;
      if (monitor == nullptr || FAILED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y)) || dpi_x == 0) {
        dpi_x = 96;
      }
      item["scale"] = static_cast<double>(dpi_x) / 96.0;
      item["isPrimary"] = has_info && (info.dwFlags & MONITORINFOF_PRIMARY) != 0;
      displays.append(item);
    });
    return displays;
  }
  if (operation == L"currentDesktopWallpapers") {
    Json values = json_map();
    for_each_display(desktop, [&](const wchar_t* path, RECT, size_t) {
      ComString image;
      if (SUCCEEDED(desktop.get()->GetWallpaper(path, &image.value)) && image.value != nullptr && *image.value != L'\0') values[utf8(path)] = utf8(image.value);
    });
    return values;
  }
  if (operation == L"currentLockScreenWallpaper") return nullptr;
  if (operation != L"setDesktop" || argc != 5) throw std::runtime_error("Unsupported driver operation or arguments");
  const DWORD attributes = GetFileAttributesW(argv[2]);
  if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) throw std::runtime_error("Wallpaper image does not exist");
  const auto placement = position(argv[3]);
  const std::wstring target = argv[4];
  bool found = target.empty();
  for_each_display(desktop, [&](const wchar_t* path, RECT, size_t) { if (target == path) found = true; });
  if (!found) throw std::runtime_error("The target display is no longer available");
  if (FAILED(desktop.get()->SetPosition(placement)) || FAILED(desktop.get()->SetWallpaper(target.empty() ? nullptr : target.c_str(), argv[2]))) throw std::runtime_error("IDesktopWallpaper rejected the operation");
  return nullptr;
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  try {
    Desktop desktop;
    std::cout << dispatch(desktop, argc, argv).encode() << '\n';
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
