#ifndef RUNNER_ROOT_INSTANCE_H_
#define RUNNER_ROOT_INSTANCE_H_

#include <windows.h>

#include <chrono>
#include <functional>
#include <string>
#include <vector>

// Shared with the isolated native process tests. No title-based lookup or
// executable-wide singleton: the identity belongs to the physical directory.
class RootInstance {
 public:
  static constexpr ULONG_PTR kCommand = 0x53545232;
  enum class Claim { owner, forwarded, failed };
  RootInstance() = default;
  RootInstance(const RootInstance&) = delete;
  RootInstance& operator=(const RootInstance&) = delete;
  ~RootInstance() {
    StopAccepting();
    if (mutex_) { ReleaseMutex(mutex_); CloseHandle(mutex_); }
  }

  void StopAccepting() {
    if (window_ && !identity_.empty()) {
      RemovePropW(window_, identity_.c_str());
    }
    window_ = nullptr;
  }

  static std::wstring PhysicalRootSuffix(const std::wstring& path) {
    return PhysicalSuffix(path, true);
  }
  static std::wstring DaemonIdentity(const std::wstring& path) {
    const auto suffix = PhysicalRootSuffix(path);
    return suffix.empty() ? std::wstring{} : L"Still.Daemon." + suffix;
  }

  static bool SameDirectory(const std::wstring& left, const std::wstring& right) {
    const auto identity = PhysicalIdentity(left, true);
    return !identity.empty() && identity == PhysicalIdentity(right, true);
  }
  static bool SameFile(const std::wstring& left, const std::wstring& right) {
    const auto identity = PhysicalIdentity(left, false);
    return !identity.empty() && identity == PhysicalIdentity(right, false);
  }

  Claim Acquire(HWND window, const std::wstring& root,
                const std::vector<std::wstring>& arguments, bool background,
                std::string* error) {
    const auto identity = PhysicalIdentity(root, true);
    if (identity.empty()) { *error = "Could not identify the data directory."; return Claim::failed; }
    if (mutex_) {
      if (identity == identity_) return Claim::owner;
      *error = "This process already owns another data directory."; return Claim::failed;
    }
    HANDLE candidate = CreateMutexW(nullptr, FALSE, (L"Global\\" + identity).c_str());
    if (!candidate) {
      *error = "Could not access the data directory instance lock (Windows error " +
          std::to_string(GetLastError()) + "). Another account or session may own this directory.";
      return Claim::failed;
    }
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
    while (std::chrono::steady_clock::now() < deadline) {
      const DWORD locked = WaitForSingleObject(candidate, 0);
      if (locked == WAIT_OBJECT_0 || locked == WAIT_ABANDONED) {
        if (!SetPropW(window, identity.c_str(), reinterpret_cast<HANDLE>(1))) {
          ReleaseMutex(candidate); CloseHandle(candidate);
          *error = "Could not publish the instance owner."; return Claim::failed;
        }
        mutex_ = candidate; window_ = window; identity_ = identity;
        return Claim::owner;
      }
      if (locked == WAIT_FAILED) break;
      Search search{identity.c_str(), nullptr};
      EnumWindows([](HWND found, LPARAM parameter) -> BOOL {
        auto* search = reinterpret_cast<Search*>(parameter);
        if (GetPropW(found, search->identity)) { search->window = found; return FALSE; }
        return TRUE;
      }, reinterpret_cast<LPARAM>(&search));
      if (search.window) {
        std::vector<wchar_t> payload{background ? L'1' : L'0', L'\0'};
        for (const auto& argument : arguments) {
          if (argument.find(L'\0') != std::wstring::npos) {
            CloseHandle(candidate); *error = "A launch argument contains a null character."; return Claim::failed;
          }
          payload.insert(payload.end(), argument.begin(), argument.end()); payload.push_back(L'\0');
        }
        if (payload.size() > 32768) { CloseHandle(candidate); *error = "Launch arguments are too large."; return Claim::failed; }
        COPYDATASTRUCT command{}; command.dwData = kCommand;
        command.cbData = static_cast<DWORD>(payload.size() * sizeof(wchar_t));
        command.lpData = payload.data();
        if (!background) {
          DWORD owner_pid = 0;
          GetWindowThreadProcessId(search.window, &owner_pid);
          if (owner_pid) AllowSetForegroundWindow(owner_pid);
        }
        DWORD_PTR accepted = 0;
        const auto delivered = SendMessageTimeoutW(search.window, WM_COPYDATA, 0,
            reinterpret_cast<LPARAM>(&command), SMTO_ABORTIFHUNG | SMTO_BLOCK,
            5000, &accepted);
        if (delivered && accepted == TRUE) {
          CloseHandle(candidate);
          return Claim::forwarded;
        }
        // If the previous owner began shutting down while forwarding, keep
        // polling until deadline so we can claim ownership once it exits.
        if (!IsWindow(search.window) ||
            !GetPropW(search.window, identity.c_str())) {
          Sleep(25);
          continue;
        }
        CloseHandle(candidate);
        *error = "The existing instance did not accept this launch. It may be busy; retry when it is ready.";
        return Claim::failed;
      }
      Sleep(25);
    }
    CloseHandle(candidate);
    *error = "The data directory is busy. Its owner may be starting or running in another Windows session; it cannot be activated across desktops.";
    return Claim::failed;
  }

  bool Receive(const COPYDATASTRUCT* command,
               const std::function<bool(std::vector<std::wstring>, bool)>& accept) const {
    if (!mutex_ || !command || command->dwData != kCommand || !command->lpData ||
        command->cbData < 2 * sizeof(wchar_t) || command->cbData % sizeof(wchar_t) ||
        command->cbData > 32768 * sizeof(wchar_t)) return false;
    const auto* text = static_cast<const wchar_t*>(command->lpData);
    const size_t length = command->cbData / sizeof(wchar_t);
    if ((text[0] != L'0' && text[0] != L'1') || text[1] || text[length - 1]) return false;
    std::vector<std::wstring> arguments;
    for (size_t offset = 2; offset < length;) {
      size_t end = offset; while (end < length && text[end]) ++end;
      if (end == length || arguments.size() >= 256) return false;
      arguments.emplace_back(text + offset, end - offset); offset = end + 1;
    }
    return accept(std::move(arguments), text[0] == L'1');
  }

 private:
  static std::wstring PhysicalIdentity(const std::wstring& path, bool directory_required) {
    const auto suffix = PhysicalSuffix(path, directory_required);
    return suffix.empty() ? std::wstring{} : L"Still.Root." + suffix;
  }
  static std::wstring PhysicalSuffix(const std::wstring& path, bool directory_required) {
    HANDLE directory = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
        OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    BY_HANDLE_FILE_INFORMATION info{};
    FILE_ID_INFO full_id{};
    const bool valid = directory != INVALID_HANDLE_VALUE &&
        GetFileInformationByHandle(directory, &info) &&
        (((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) == directory_required);
    const bool full_identity = valid && GetFileInformationByHandleEx(
        directory, FileIdInfo, &full_id, sizeof(full_id));
    if (directory != INVALID_HANDLE_VALUE) CloseHandle(directory);
    if (!valid) return {};
    std::wstring suffix = std::to_wstring(info.dwVolumeSerialNumber) + L"." +
        std::to_wstring(info.nFileIndexHigh) + L"." + std::to_wstring(info.nFileIndexLow);
    if (full_identity) {
      suffix = L"v2." + std::to_wstring(full_id.VolumeSerialNumber);
      for (const auto byte : full_id.FileId.Identifier) suffix += L"." + std::to_wstring(byte);
    }
    return suffix;
  }
  struct Search { const wchar_t* identity; HWND window; };
  HANDLE mutex_ = nullptr;
  HWND window_ = nullptr;
  std::wstring identity_;
};
#endif
