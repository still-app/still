#ifndef STILL_LINUX_SESSION_SUPPORT_H_
#define STILL_LINUX_SESSION_SUPPORT_H_

#include <gio/gio.h>
#include <wayland-client.h>
#include <set>
#include <string>

namespace linux_driver {

// Probe the connected compositor rather than inferring a protocol from its
// desktop name. In particular Weston and wlroots have different shell APIs.
inline std::set<std::string> wayland_session_protocols() {
  std::set<std::string> interfaces;
  wl_display* display = wl_display_connect(nullptr);
  if (display == nullptr) return interfaces;
  wl_registry* registry = wl_display_get_registry(display);
  static const wl_registry_listener listener = {
      [](void* data, wl_registry*, uint32_t, const char* name, uint32_t) {
        static_cast<std::set<std::string>*>(data)->insert(name);
      },
      [](void*, wl_registry*, uint32_t) {}};
  wl_registry_add_listener(registry, &listener, &interfaces);
  if (wl_display_roundtrip(display) < 0) interfaces.clear();
  wl_registry_destroy(registry);
  wl_display_disconnect(display);
  return interfaces;
}

inline bool layer_shell_available() {
  static const auto protocols = wayland_session_protocols();
  return protocols.count("zwlr_layer_shell_v1") != 0;
}

inline bool session_bus_name_owned(const char* name) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) return false;
  g_autoptr(GVariant) response = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner", g_variant_new("(s)", name),
      G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 1500, nullptr, &error);
  gboolean owned = FALSE;
  if (response != nullptr) g_variant_get(response, "(b)", &owned);
  return owned;
}

inline bool wallpaper_portal_available() {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) return false;
  g_autoptr(GVariant) response = g_dbus_connection_call_sync(
      bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
      "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", "org.freedesktop.portal.Wallpaper", "version"),
      G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 1500, nullptr, &error);
  return response != nullptr;
}

}  // namespace linux_driver

#endif
