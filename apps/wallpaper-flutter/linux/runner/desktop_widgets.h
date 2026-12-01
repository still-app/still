#ifndef RUNNER_DESKTOP_WIDGETS_H_
#define RUNNER_DESKTOP_WIDGETS_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <memory>
#include <string>
#include <unordered_map>

// Hosts lightweight GTK3/Cairo desktop widget overlay windows managed over
// the `still/desktop_widgets` Flutter MethodChannel.
class DesktopWidgetHost {
 public:
  DesktopWidgetHost(FlBinaryMessenger* messenger, GdkDisplay* display);
  ~DesktopWidgetHost();

  DesktopWidgetHost(const DesktopWidgetHost&) = delete;
  DesktopWidgetHost& operator=(const DesktopWidgetHost&) = delete;

  void NotifyDisplaysChanged();
  void ClearAll();

 private:
  struct OverlayEntry;

  static void MethodCallCb(FlMethodChannel* channel,
                           FlMethodCall* method_call,
                           gpointer user_data);
  void HandleMethodCall(FlMethodCall* call);
  void SyncWidgets(FlValue* list);
  void RemoveWidget(const std::string& id);
  void DestroyEntry(OverlayEntry& entry);
  void EmitWidgetMoved(OverlayEntry& entry);
  FlValue* EnumerateMonitors() const;
  std::string MonitorIdAt(int index) const;
  double ScaleAtPoint(int px, int py) const;

  FlMethodChannel* channel_ = nullptr;
  GdkDisplay* display_ = nullptr;
  std::unordered_map<std::string, std::unique_ptr<OverlayEntry>> entries_;
};

#endif  // RUNNER_DESKTOP_WIDGETS_H_
