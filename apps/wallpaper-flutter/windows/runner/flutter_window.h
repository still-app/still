#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <shellapi.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"
#include "root_instance.h"
#include "tray_popup.h"
#include "../../native/data_maintenance_barrier.h"

class DesktopWidgetHost;

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool start_hidden = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  std::unique_ptr<DesktopWidgetHost> desktop_widgets_;
  std::unique_ptr<TrayPopupHost> tray_popup_;
  NOTIFYICONDATAW tray_icon_{};
  bool tray_icon_added_ = false;
  bool owns_tray_hicon_ = false;
  UINT taskbar_created_message_ = 0;
  std::wstring tray_tooltip_ = L"Still";
  std::vector<TrayMenuEntry> tray_menu_;
  bool window_visible_ = false;
  bool start_hidden_ = false;
  RootInstance root_instance_;
  std::wstring claimed_data_root_;
  bool first_frame_rendered_ = false;
  bool show_when_ready_ = false;
  bool application_ready_ = false;
  bool owns_data_root_ = false;
  bool quit_pending_ = false;
  std::string quit_error_;
  std::shared_ptr<int> lifetime_;
  std::shared_ptr<DataMaintenanceBarrier> data_barrier_;
  std::vector<PendingExternalCommand> pending_external_arguments_;

  void AddTrayIcon();
  void RemoveTrayIcon();
  void UpdateTrayTooltip(const std::string& tooltip);
  void UpdateTrayMenu(const flutter::EncodableList& items);
  std::vector<TrayMenuEntry> FallbackTrayEntries() const;
  void NotifyWindowVisibility(bool visible, bool force = false);
  void InvokeTrayAction(const std::string& action);
  void ShowFromTray();
  void RequestQuit();
  void FinishQuit();
  void QuitFailed(const std::string& message);
  void ForwardExternalArguments(PendingExternalCommand command);
  void SetDataMaintenance(bool enabled,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
