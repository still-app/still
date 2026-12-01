#ifndef STILL_MONITOR_IDENTITY_H_
#define STILL_MONITOR_IDENTITY_H_

#include <gdk/gdk.h>
#include <string>
#include <vector>

struct ResolvedMonitor {
  std::string id;
  std::string name;
  int width = 0;
  int height = 0;
  double scale = 1.0;
  bool is_primary = false;
};

// One connector per GDK monitor. Empty entries mean that the display server
// did not provide an identity; callers must not substitute enumeration indices.
std::vector<std::string> monitor_connectors(GdkDisplay* display);

// Queries active compositor / display-server CLIs (hyprctl, swaymsg, scrollmsg,
// niri, wlr-randr, kscreen-doctor, gnome-randr, xrandr) for real output names.
std::vector<ResolvedMonitor> query_compositor_monitors();

// Returns real connector IDs from GDK when complete, falling back to compositor
// monitor queries so Wayland/X11 sessions without xdg-output still resolve outputs.
std::vector<std::string> resolve_monitor_connector_ids(GdkDisplay* display);

#endif
