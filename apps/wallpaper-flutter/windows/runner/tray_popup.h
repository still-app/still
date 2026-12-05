#ifndef RUNNER_TRAY_POPUP_H_
#define RUNNER_TRAY_POPUP_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>
#include <vector>

struct TrayMenuEntry {
  std::string kind;
  std::string id;
  std::wstring label;
  std::string icon;
  bool enabled = true;
  bool checked = false;
  bool active = false;
  bool is_default = false;
  std::vector<TrayMenuEntry> items;
};

// Architectural sharp-edged native Windows tray popup host matching Still's
// monochrome graphite & daylight gallery theme, supporting HiDPI scaling,
// keyboard navigation, and cascading submenus without modal blocking loops.
class TrayPopupHost {
 public:
  TrayPopupHost();
  TrayPopupHost(const TrayPopupHost&) = delete;
  TrayPopupHost& operator=(const TrayPopupHost&) = delete;
  ~TrayPopupHost();

  void Show(HWND owner, POINT anchor, const std::vector<TrayMenuEntry>& entries,
            std::function<void(const std::string&)> on_select);
  void Dismiss();
  bool IsVisible() const;

 private:
  class PopupWindow;
  friend class PopupWindow;

  bool OwnsWindow(HWND hwnd) const;
  void InvokeSelection(const std::string& action);

  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_started_ = false;
  std::shared_ptr<PopupWindow> root_;
  std::function<void(const std::string&)> on_select_;
};

#endif  // RUNNER_TRAY_POPUP_H_
