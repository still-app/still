#ifndef STILL_LINUX_WALLPAPER_PORTAL_H_
#define STILL_LINUX_WALLPAPER_PORTAL_H_

#include <gio/gio.h>
#include <string>
#include "driver_common.h"

namespace linux_driver {

struct WallpaperPortalResponse {
  GMainLoop* loop;
  std::string path;
  guint code = 2;
  bool received = false;
};

inline bool set_xdg_portal_wallpaper(const std::string& image_path,
                                    const std::string& set_on,
                                    std::string* error) {
  g_autoptr(GError) failure = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &failure);
  if (bus == nullptr) {
    *error = failure != nullptr ? failure->message : "No session bus";
    return false;
  }
  g_autoptr(GVariant) owner = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
      "GetNameOwner", g_variant_new("(s)", "org.freedesktop.portal.Desktop"),
      G_VARIANT_TYPE("(s)"), G_DBUS_CALL_FLAGS_NONE, 1500, nullptr, &failure);
  if (owner == nullptr) {
    *error = "The session has no active wallpaper portal";
    return false;
  }
  const gchar* sender = nullptr;
  g_variant_get(owner, "(&s)", &sender);
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  WallpaperPortalResponse result{loop, "", 2, false};
  const guint subscription = g_dbus_connection_signal_subscribe(
      bus, sender, "org.freedesktop.portal.Request", "Response", nullptr, nullptr,
      G_DBUS_SIGNAL_FLAGS_NONE,
      [](GDBusConnection*, const gchar*, const gchar* path, const gchar*, const gchar*,
         GVariant* parameters, gpointer data) {
        auto* response = static_cast<WallpaperPortalResponse*>(data);
        if (response->path != path) return;
        g_autoptr(GVariant) details = nullptr;
        g_variant_get(parameters, "(u@a{sv})", &response->code, &details);
        response->received = true;
        g_main_loop_quit(response->loop);
      },
      &result, nullptr);
  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options, "{sv}", "show-preview", g_variant_new_boolean(FALSE));
  g_variant_builder_add(&options, "{sv}", "set-on", g_variant_new_string(set_on.c_str()));
  const int fd = open(image_path.c_str(), O_RDONLY | O_CLOEXEC);
  if (fd < 0) {
    g_variant_builder_clear(&options);
    g_dbus_connection_signal_unsubscribe(bus, subscription);
    *error = "Cannot open wallpaper for the portal";
    return false;
  }
  g_autoptr(GUnixFDList) descriptors = g_unix_fd_list_new();
  const gint index = g_unix_fd_list_append(descriptors, fd, &failure);
  close(fd);
  if (index < 0) {
    g_variant_builder_clear(&options);
    g_dbus_connection_signal_unsubscribe(bus, subscription);
    *error = "Cannot pass wallpaper to the portal";
    return false;
  }
  // Local images must use the file-descriptor method. Wallpaper.SetWallpaperURI
  // explicitly excludes file: URIs in the portal's public API.
  g_autoptr(GVariant) reply = g_dbus_connection_call_with_unix_fd_list_sync(
      bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
      "org.freedesktop.portal.Wallpaper", "SetWallpaperFile",
      g_variant_new("(sh@a{sv})", "", index,
                    g_variant_builder_end(&options)),
      G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, 5000, descriptors, nullptr,
      nullptr, &failure);
  if (reply == nullptr) {
    g_dbus_connection_signal_unsubscribe(bus, subscription);
    *error = failure != nullptr ? failure->message : "Wallpaper portal request failed";
    return false;
  }
  const gchar* handle = nullptr;
  g_variant_get(reply, "(&o)", &handle);
  result.path = handle;
  const guint timeout = g_timeout_add_seconds(
      20,
      [](gpointer data) -> gboolean {
        g_main_loop_quit(static_cast<WallpaperPortalResponse*>(data)->loop);
        return G_SOURCE_REMOVE;
      },
      &result);
  g_main_loop_run(loop);
  if (result.received) g_source_remove(timeout);
  g_dbus_connection_signal_unsubscribe(bus, subscription);
  if (!result.received) {
    // Release a timed out request rather than leaving a portal prompt alive.
    g_autoptr(GVariant) closed = g_dbus_connection_call_sync(
        bus, "org.freedesktop.portal.Desktop", result.path.c_str(),
        "org.freedesktop.portal.Request", "Close", nullptr, nullptr,
        G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, nullptr);
    *error = "Wallpaper portal did not confirm the operation before timeout";
    return false;
  }
  if (result.code != 0) {
    *error = result.code == 1 ? "Wallpaper portal request was cancelled"
                              : "Wallpaper portal rejected the wallpaper request";
    return false;
  }
  return true;
}

}  // namespace linux_driver

#endif
