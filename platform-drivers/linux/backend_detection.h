#ifndef STILL_LINUX_BACKEND_DETECTION_H_
#define STILL_LINUX_BACKEND_DETECTION_H_

#include <gio/gio.h>
#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>
#include "driver_common.h"
#include "session_support.h"
#include "../common/json_parser.h"

namespace linux_driver {

inline bool gsettings_schema_has_key(const char* schema_name, const char* key) {
  GSettingsSchemaSource* source = g_settings_schema_source_get_default();
  if (schema_name == nullptr || source == nullptr) return false;
  g_autoptr(GSettingsSchema) schema =
      g_settings_schema_source_lookup(source, schema_name, TRUE);
  return schema != nullptr && g_settings_schema_has_key(schema, key);
}

inline bool accounts_service_available() {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nullptr, &error);
  if (bus == nullptr) return false;
  g_autoptr(GVariant) response = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", "org.freedesktop.Accounts"),
      G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 1500, nullptr, &error);
  gboolean owned = FALSE;
  if (response != nullptr) g_variant_get(response, "(b)", &owned);
  return owned;
}

inline bool xfce_desktop_active() {
  if (session_bus_name_owned("org.xfce.xfdesktop")) return true;
  if (!command_exists("xfconf-query")) return false;
  // Xfce <= 4.16 does not always expose org.xfce.xfdesktop on the session bus.
  std::string out, err;
  return capture_command({"xfconf-query", "-c", "xfce4-desktop", "-l"}, &out, &err) &&
         out.find("/backdrop/screen") != std::string::npos;
}

inline bool lxqt_pcmanfm_desktop_active() {
  if (!is_wayland_session()) return true;
  return session_bus_name_owned("org.pcmanfm.PCManFM") ||
         process_running_with_arg("pcmanfm-qt", "--desktop");
}

inline bool is_known_x11_wm_token(const std::vector<std::string>& tokens) {
  static const char* const kX11Wms[] = {
      "awesome", "qtile", "i3", "bspwm", "dwm", "xmonad", "openbox",
      "herbstluftwm", "spectrwm", "ratpoison", "stumpwm", "cwm", "jwm",
      "pekwm", "afterstep", "twm", "ctwm", "vtwm", "mwm", "fvwm", "fvwm3",
      "fluxbox", "blackbox", "icewm", "wmaker", "windowmaker", "berry",
      "worm", "dk", "frankenwm", "2bwm", "sawfish", "matchbox", "evilwm",
      "wmii", "sowm", "tinywm", "leftwm", "notion", "exwm", "ion",
      "ratpoison", "echinus", "larswm", "musca", "subtle", "wmfs",
  };
  for (const char* wm : kX11Wms) {
    if (has_desktop_token(tokens, wm)) return true;
  }
  return false;
}

inline bool is_known_wayland_compositor_token(const std::vector<std::string>& tokens) {
  static const char* const kWaylandCompositors[] = {
      "hyprland", "sway", "swayfx", "scroll", "niri", "river", "wayfire",
      "weston", "labwc", "dwl", "cage", "cagebreak", "mangowc", "jay",
      "miracle-wm", "hikari", "qtile", "newm", "velox", "vivarium", "kiwmi",
      "dms", "dankmaterialshell", "noctalia", "noctalia-shell",
  };
  for (const char* comp : kWaylandCompositors) {
    if (has_desktop_token(tokens, comp)) return true;
  }
  return !env_or_empty("HYPRLAND_INSTANCE_SIGNATURE").empty() ||
         !env_or_empty("SWAYSOCK").empty() ||
         !env_or_empty("SCROLLSOCK").empty() ||
         !env_or_empty("NIRI_SOCKET").empty() ||
         !env_or_empty("RIVER_SOCKET").empty() ||
         !env_or_empty("DMS_SOCKET").empty();
}

inline bool qtile_ready() {
  if (!command_exists("qtile")) return false;
  std::string out, err;
  return capture_command({"qtile", "cmd-obj", "-o", "root", "-f", "status"}, &out, &err);
}

inline std::string detect_x11_setter(const std::vector<std::string>& tokens) {
  // All callers, including desktop-specific fallbacks, share this boundary.
  // DISPLAY may identify XWayland rather than the native desktop compositor.
  if (is_wayland_session() || !is_x11_session()) return "";
  if ((!env_or_empty("AWESOME_SOCK").empty() || has_desktop_token(tokens, "awesome")) &&
      command_exists("awesome-client")) {
    return "linux-awesome";
  }
  if (has_desktop_token(tokens, "qtile") && command_exists("qtile")) {
    return "linux-qtile";
  }
  if ((has_desktop_token(tokens, "wmaker") || has_desktop_token(tokens, "windowmaker")) &&
      command_exists("wmsetbg")) {
    return "linux-wmsetbg";
  }
  if (has_desktop_token(tokens, "fluxbox") && command_exists("fbsetbg")) {
    return "linux-fbsetbg";
  }
  if (has_desktop_token(tokens, "blackbox") && command_exists("bsetbg")) {
    return "linux-bsetbg";
  }
  if (has_desktop_token(tokens, "icewm") && command_exists("icewmbg")) {
    return "linux-icewmbg";
  }
  if ((has_desktop_token(tokens, "fvwm") || has_desktop_token(tokens, "fvwm3")) &&
      command_exists("fvwm-root")) {
    return "linux-fvwm-root";
  }
  (void)is_known_x11_wm_token(tokens);
  if (command_exists("xwallpaper")) return "linux-xwallpaper";
  if (command_exists("feh")) return "linux-feh";
  if (command_exists("nitrogen")) return "linux-nitrogen";
  if (command_exists("hsetroot")) return "linux-hsetroot";
  if (command_exists("imlibsetroot")) return "linux-imlibsetroot";
  if (command_exists("wmsetbg")) return "linux-wmsetbg";
  if (command_exists("fbsetbg")) return "linux-fbsetbg";
  if (command_exists("bsetbg")) return "linux-bsetbg";
  if (command_exists("icewmbg")) return "linux-icewmbg";
  if (command_exists("Esetroot") || command_exists("esetroot")) return "linux-esetroot";
  if (command_exists("habak")) return "linux-habak";
  if (command_exists("xsri")) return "linux-xsri";
  if (command_exists("pcmanfm-qt")) return "linux-pcmanfm-qt";
  if (command_exists("pcmanfm")) return "linux-pcmanfm";
  if (command_exists("fvwm-root")) return "linux-fvwm-root";
  if (command_exists("xsetbg") || command_exists("xli")) return "linux-xsetbg";
  if (command_exists("display")) return "linux-imagemagick";
  return "";
}

inline bool daemon_has_outputs(const std::string& command) {
  std::string out, err;
  return capture_command({command, "query"}, &out, &err) && !trim(out).empty();
}

inline bool ipc_response_ok(const std::string& raw) {
  const std::string lower = to_lower(trim(raw));
  return lower.rfind("error", 0) != 0 && lower.rfind("unknown", 0) != 0 &&
         lower.rfind("invalid", 0) != 0 && lower.rfind("failed", 0) != 0 &&
         lower.find("not running") == std::string::npos &&
         lower.find("no running") == std::string::npos &&
         lower.find("could not connect") == std::string::npos &&
         lower.find("couldn't connect") == std::string::npos;
}

inline bool dms_ready() {
  if (!command_exists("dms")) return false;
  std::string out, err;
  return capture_command({"dms", "ipc", "call", "wallpaper", "get"}, &out, &err) &&
         ipc_response_ok(out);
}

enum class NoctaliaIpcKind {
  kNone,
  kNoctaliaMsg,
  kNoctaliaShellIpc,
  kQsIpc,
};

inline NoctaliaIpcKind detect_noctalia_ipc() {
  std::string out, err;
  if (command_exists("noctalia") &&
      capture_command({"noctalia", "msg", "wallpaper-get"}, &out, &err) &&
      ipc_response_ok(out)) {
    return NoctaliaIpcKind::kNoctaliaMsg;
  }
  out.clear();
  err.clear();
  if (command_exists("noctalia-shell") &&
      capture_command({"noctalia-shell", "ipc", "call", "wallpaper", "get"}, &out, &err) &&
      ipc_response_ok(out)) {
    return NoctaliaIpcKind::kNoctaliaShellIpc;
  }
  out.clear();
  err.clear();
  if (command_exists("qs") &&
      capture_command({"qs", "-c", "noctalia-shell", "ipc", "call", "wallpaper", "get"}, &out, &err) &&
      ipc_response_ok(out)) {
    return NoctaliaIpcKind::kQsIpc;
  }
  return NoctaliaIpcKind::kNone;
}

inline bool noctalia_ready() {
  return detect_noctalia_ipc() != NoctaliaIpcKind::kNone;
}

inline bool hyprpaper_ready() {
  if (!command_exists("hyprctl")) return false;
  std::string out, error;
  if (!capture_command({"hyprctl", "hyprpaper", "listactive"}, &out, &error)) return false;
  return ipc_response_ok(out);
}

inline bool sway_ipc_ready(const char* cmd) {
  if (!command_exists(cmd)) return false;
  std::string out, error;
  return capture_command({cmd, "-t", "get_outputs", "-r"}, &out, &error) &&
         trim(out).find("\"name\"") != std::string::npos;
}

inline bool sway_ready() { return sway_ipc_ready("swaymsg"); }
inline bool scroll_ready() { return sway_ipc_ready("scrollmsg"); }

inline bool oguri_ready() {
  return command_exists("ogurictl") && process_running_with_arg("oguri", "");
}

inline bool wpaperd_ready() {
  if (!command_exists("wpaperctl")) return false;
  std::string out, error;
  if (!capture_command({"wpaperctl", "set", "--help"}, &out, &error) ||
      !capture_command({"wpaperctl", "all-wallpapers", "--json"}, &out, &error)) return false;
  try { return !JsonParser(out).parse().array().empty(); }
  catch (...) { return false; }
}

inline std::string detect_wayland_setter(const std::vector<std::string>& tokens) {
  // Desktop shells (DMS / Noctalia) own the Quickshell background layer and
  // palette sync on top of Hyprland/Niri/Sway; prefer them when live over IPC.
  if (dms_ready()) return "linux-dms";
  if (noctalia_ready()) return "linux-noctalia";

  const bool has_awww = command_exists("awww");
  const bool has_swww = command_exists("swww");
  if (has_awww && daemon_has_outputs("awww")) return "linux-awww";
  if (has_swww && daemon_has_outputs("swww")) return "linux-swww";

  const bool is_hyprland = !env_or_empty("HYPRLAND_INSTANCE_SIGNATURE").empty() ||
                           has_desktop_token(tokens, "hyprland");
  if (is_hyprland && hyprpaper_ready()) return "linux-hyprpaper";

  const bool is_sway = !env_or_empty("SWAYSOCK").empty() ||
                       has_desktop_token(tokens, "sway") ||
                       has_desktop_token(tokens, "swayfx");
  if (is_sway && sway_ready()) return "linux-swaymsg";

  const bool is_scroll = !env_or_empty("SCROLLSOCK").empty() ||
                         has_desktop_token(tokens, "scroll");
  if (is_scroll && scroll_ready()) return "linux-scrollmsg";

  if (has_desktop_token(tokens, "qtile") && qtile_ready()) return "linux-qtile";

  if (has_desktop_token(tokens, "wayfire") && !xdg_config_home().empty()) {
    return "linux-wayfire";
  }

  if (has_desktop_token(tokens, "weston") && !xdg_config_home().empty()) {
    return "linux-weston";
  }

  (void)is_known_wayland_compositor_token(tokens);
  if (layer_shell_available()) {
    if (wpaperd_ready()) return "linux-wpaperd";
    if (oguri_ready()) return "linux-oguri";
    for (const char* setter : {"swaybg", "wbg", "mpvpaper", "wl-wallpaper"}) {
      if (command_exists(setter)) return std::string("linux-") + setter;
    }
  }

  if (wallpaper_portal_available()) return "linux-xdg-portal";

  // Keep daemon-not-running diagnostic only after all usable fallbacks.
  if (has_awww) return "linux-awww";
  if (has_swww) return "linux-swww";
  return "";
}

inline std::string detect_linux_adapter() {
  const auto tokens = desktop_tokens();

  // 1. Desktop Environments (Arch Wiki order with derived DEs before GNOME).
  if (has_desktop_token(tokens, "budgie")) return "linux-budgie";
  if (has_desktop_token(tokens, "pantheon")) return "linux-pantheon";
  if (has_desktop_token(tokens, "unity")) return "linux-unity";
  if (has_desktop_token(tokens, "phosh")) return "linux-phosh";
  if (has_desktop_token(tokens, "cinnamon")) return "linux-cinnamon";
  if (has_desktop_token(tokens, "ukui")) return "linux-ukui";
  if (has_desktop_token(tokens, "mate")) return "linux-mate";
  if (has_desktop_token(tokens, "gnome")) return "linux-gnome";
  if (has_desktop_token(tokens, "kde") || has_desktop_token(tokens, "plasma") ||
      !env_or_empty("KDE_FULL_SESSION").empty()) {
    return "linux-kde";
  }
  if (has_desktop_token(tokens, "xfce") && xfce_desktop_active()) {
    return "linux-xfce";
  }
  if (has_desktop_token(tokens, "lxqt")) {
    if (lxqt_pcmanfm_desktop_active() && command_exists("pcmanfm-qt")) {
      return "linux-lxqt";
    }
    if (is_wayland_session()) {
      const std::string wayland = detect_wayland_setter(tokens);
      if (!wayland.empty()) return wayland;
    }
    return "linux-lxqt";
  }
  if (has_desktop_token(tokens, "lxde")) return "linux-lxde";
  if (has_desktop_token(tokens, "cosmic")) return "linux-cosmic";
  if (has_desktop_token(tokens, "deepin") || has_desktop_token(tokens, "dde")) {
    return "linux-deepin";
  }
  if (has_desktop_token(tokens, "moksha")) {
    if (command_exists("enlightenment_remote")) return "linux-moksha";
    const std::string fallback = is_wayland_session() ? detect_wayland_setter(tokens)
                                                      : detect_x11_setter(tokens);
    return fallback.empty() ? "linux-moksha" : fallback;
  }
  if (has_desktop_token(tokens, "enlightenment")) {
    if (command_exists("enlightenment_remote")) return "linux-enlightenment";
    const std::string fallback = is_wayland_session() ? detect_wayland_setter(tokens)
                                                      : detect_x11_setter(tokens);
    return fallback.empty() ? "linux-enlightenment" : fallback;
  }
  if (has_desktop_token(tokens, "cutefish")) return "linux-cutefish";
  if (has_desktop_token(tokens, "trinity") || has_desktop_token(tokens, "tde") ||
      !env_or_empty("TDE_FULL_SESSION").empty()) {
    return "linux-trinity";
  }
  if (has_desktop_token(tokens, "lumina")) return "linux-lumina";
  if (has_desktop_token(tokens, "maui") || has_desktop_token(tokens, "mauishell") ||
      has_desktop_token(tokens, "cask")) {
    return "linux-maui";
  }
  if (has_desktop_token(tokens, "paperde") || has_desktop_token(tokens, "paperdesktop")) {
    return "linux-paperde";
  }
  if (has_desktop_token(tokens, "cde")) return "linux-cde";
  if (has_desktop_token(tokens, "sugar")) {
    if (command_exists("gsettings")) return "linux-sugar";
    const std::string fallback = detect_x11_setter(tokens);
    return fallback.empty() ? "linux-sugar" : fallback;
  }

  // 2. Wayland Compositors & Setters.
  if (is_wayland_session()) {
    const std::string wayland = detect_wayland_setter(tokens);
    return wayland.empty() ? "linux-unsupported" : wayland;
  }

  // 3. X11 WMs & Root Setters (never XWayland).
  if (is_x11_session()) {
    const std::string x11 = detect_x11_setter(tokens);
    if (!x11.empty()) return x11;
  }

  // 4. Sandboxed / portal fallback (Flatpak / Snap).
  if ((!env_or_empty("FLATPAK_ID").empty() || !env_or_empty("SNAP").empty()) &&
      wallpaper_portal_available()) {
    return "linux-xdg-portal";
  }

  return "linux-unsupported";
}

inline bool is_gsettings_gnome_family(const std::string& adapter) {
  return adapter == "linux-gnome" || adapter == "linux-budgie" ||
         adapter == "linux-pantheon" || adapter == "linux-unity" ||
         adapter == "linux-phosh" || adapter == "linux-sugar";
}

inline bool is_gsettings_mate_family(const std::string& adapter) {
  return adapter == "linux-mate" || adapter == "linux-ukui";
}

inline std::string detect_lock_screen_backend(const std::string& adapter) {
  if (adapter == "linux-kde" &&
      (command_exists("kwriteconfig6") || command_exists("kwriteconfig5"))) {
    return "kde";
  }
  if (adapter == "linux-xdg-portal" && wallpaper_portal_available()) {
    return "xdg-portal";
  }
  if ((adapter == "linux-gnome" || adapter == "linux-budgie" ||
       adapter == "linux-unity" || adapter == "linux-phosh") &&
      gsettings_schema_has_key("org.gnome.desktop.screensaver", "picture-uri")) {
    return "gnome-screensaver";
  }
  if (adapter == "linux-cinnamon" &&
      gsettings_schema_has_key("org.cinnamon.desktop.screensaver", "picture-uri")) {
    return "cinnamon-screensaver";
  }
  if (adapter == "linux-mate" &&
      gsettings_schema_has_key("org.mate.screensaver", "picture-filename")) {
    return "mate-screensaver";
  }
  if (adapter == "linux-ukui" &&
      gsettings_schema_has_key("org.ukui.screensaver", "background")) {
    return "ukui-screensaver";
  }
  if (adapter == "linux-deepin" &&
      !find_first_command({"qdbus6", "qdbus", "qdbus-qt5", "dbus-send"}).empty()) {
    return "deepin";
  }
  if (adapter == "linux-xfce" && command_exists("xfce4-screensaver") &&
      command_exists("xfconf-query")) {
    return "xfce4-screensaver";
  }
  if (adapter == "linux-pantheon" && accounts_service_available()) {
    return "pantheon";
  }

  const auto config_home = xdg_config_home();
  if (command_exists("hyprlock") ||
      (!config_home.empty() && std::filesystem::exists(config_home / "hypr/hyprlock.conf"))) {
    return "hyprlock";
  }
  if (command_exists("swaylock") ||
      (!config_home.empty() && std::filesystem::exists(config_home / "swaylock/config"))) {
    return "swaylock";
  }
  if (command_exists("gtklock") ||
      (!config_home.empty() && std::filesystem::exists(config_home / "gtklock/style.css"))) {
    return "gtklock";
  }
  if (command_exists("xfce4-screensaver") && command_exists("xfconf-query")) {
    return "xfce4-screensaver";
  }
  if (command_exists("betterlockscreen")) {
    return "betterlockscreen";
  }
  if (accounts_service_available()) {
    return "accountsservice";
  }
  return "";
}

inline bool supports_lock_screen(const std::string& adapter) {
  return !detect_lock_screen_backend(adapter).empty();
}

inline bool supports_exact_snapshot(const std::string& adapter) {
  return is_gsettings_gnome_family(adapter) || adapter == "linux-cinnamon" ||
         is_gsettings_mate_family(adapter) || adapter == "linux-xfce" ||
         adapter == "linux-cosmic";
}

}  // namespace linux_driver

#endif  // STILL_LINUX_BACKEND_DETECTION_H_
