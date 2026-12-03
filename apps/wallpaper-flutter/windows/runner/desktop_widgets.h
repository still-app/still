#ifndef RUNNER_DESKTOP_WIDGETS_H_
#define RUNNER_DESKTOP_WIDGETS_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <unordered_map>

// Hosts lightweight Win32 layered desktop widget overlay windows managed over
// the `still/desktop_widgets` Flutter MethodChannel.
class DesktopWidgetHost {
 public:
  explicit DesktopWidgetHost(flutter::BinaryMessenger* messenger);
  ~DesktopWidgetHost();

  DesktopWidgetHost(const DesktopWidgetHost&) = delete;
  DesktopWidgetHost& operator=(const DesktopWidgetHost&) = delete;

  void NotifyDisplaysChanged();
  void ClearAll();
  bool HasActiveWidgets() const { return !entries_.empty(); }

 private:
  struct OverlayEntry {
    DesktopWidgetHost* host = nullptr;
    std::string id, render_hash, layer = "desktop_bottom";
    HWND hwnd = nullptr;
    int x = 0, y = 0, width = 0, height = 0;
    double dpi_scale = 1.0;
    bool locked = false, click_through = false;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void SyncWidgets(const flutter::EncodableList& widgets);
  void RemoveWidget(const std::string& id);
  void ApplyWindowState(OverlayEntry& entry, bool force_zorder);
  void EmitWidgetMoved(OverlayEntry& entry);
  static LRESULT CALLBACK OverlayWndProc(HWND hwnd, UINT message, WPARAM wparam,
                                         LPARAM lparam) noexcept;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unordered_map<std::string, std::unique_ptr<OverlayEntry>> entries_;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_started_ = false, class_registered_ = false;
};

#endif  // RUNNER_DESKTOP_WIDGETS_H_
