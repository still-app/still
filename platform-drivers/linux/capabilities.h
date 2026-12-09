#ifndef STILL_LINUX_CAPABILITIES_H_
#define STILL_LINUX_CAPABILITIES_H_

#include <gdk/gdk.h>
#include <algorithm>
#include <string>
#include <vector>
#include "../common/json.h"
#include "backend_detection.h"
#include "de_backends.h"
#include "de_extra_backends.h"
#include "driver_common.h"
#include "monitor_identity.h"
#include "wayland_backends.h"
#include "x11_backends.h"

namespace linux_driver {

inline bool connector_ids_available(const std::vector<std::string>& connectors) {
  return !connectors.empty() &&
         std::all_of(connectors.begin(), connectors.end(),
                     [](const std::string& name) { return !name.empty() && name != "all"; });
}

inline std::vector<const char*> adapter_placements(const std::string& adapter) {
  if (is_gsettings_gnome_family(adapter) || adapter == "linux-cinnamon" ||
      is_gsettings_mate_family(adapter) || adapter == "linux-kde" ||
      adapter == "linux-xfce" || adapter == "linux-lxqt" || adapter == "linux-lxde" ||
      adapter == "linux-trinity" || adapter == "linux-lumina" ||
      adapter == "linux-paperde" || adapter == "linux-swaymsg" ||
      adapter == "linux-scrollmsg" || adapter == "linux-swaybg" ||
      adapter == "linux-oguri" || adapter == "linux-xwallpaper" ||
      adapter == "linux-feh" || adapter == "linux-nitrogen" ||
      adapter == "linux-hsetroot" || adapter == "linux-imlibsetroot" ||
      adapter == "linux-wmsetbg" || adapter == "linux-fbsetbg" ||
      adapter == "linux-bsetbg" || adapter == "linux-esetroot" ||
      adapter == "linux-xsri" || adapter == "linux-pcmanfm-qt" ||
      adapter == "linux-pcmanfm" || adapter == "linux-xsetbg") {
    return {"fill", "fit", "stretch", "center", "tile"};
  }
  if (adapter == "linux-awww" || adapter == "linux-swww" ||
      adapter == "linux-awesome" || adapter == "linux-mpvpaper" ||
      adapter == "linux-habak") {
    return {"fill", "fit", "stretch", "center"};
  }
  if (adapter == "linux-hyprpaper") {
    return {"fill", "fit", "tile"};
  }
  if (adapter == "linux-cosmic") {
    return {"fill", "fit", "stretch"};
  }
  if (adapter == "linux-weston") {
    return {"fill", "stretch", "center", "tile"};
  }
  if (adapter == "linux-wbg" || adapter == "linux-qtile" ||
      adapter == "linux-wayfire") {
    return {"fill", "stretch"};
  }
  if (adapter == "linux-maui") {
    return {"fill", "fit"};
  }
  if (adapter == "linux-icewmbg") {
    return {"fill", "stretch", "center"};
  }
  if (adapter == "linux-deepin" || adapter == "linux-enlightenment" ||
      adapter == "linux-moksha" || adapter == "linux-cutefish" ||
      adapter == "linux-cde" || adapter == "linux-fvwm-root" ||
      adapter == "linux-wl-wallpaper" || adapter == "linux-xdg-portal" ||
      adapter == "linux-imagemagick" || adapter == "linux-wpaperd" ||
      adapter == "linux-dms" || adapter == "linux-noctalia") {
    return {"fill"};
  }
  return {};
}

inline bool adapter_required_tools_ready(const std::string& adapter,
                                         std::string* limitation) {
  if (adapter == "linux-unsupported") {
    *limitation = "This driver does not support the active desktop; install a supported wallpaper setter or configure a custom command.";
    return false;
  }
  if (is_gsettings_gnome_family(adapter) || adapter == "linux-cinnamon" ||
      is_gsettings_mate_family(adapter)) {
    if (!command_exists("gsettings")) {
      *limitation = "gsettings is required for this desktop environment.";
      return false;
    }
    const char* schema = adapter == "linux-cinnamon" ? "org.cinnamon.desktop.background" :
                         is_gsettings_mate_family(adapter) ? "org.mate.background" :
                         "org.gnome.desktop.background";
    const char* key = is_gsettings_mate_family(adapter) ? "picture-filename" : "picture-uri";
    if (!gsettings_schema_has_key(schema, key)) {
      *limitation = "The desktop background GSettings schema is unavailable in this session.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-kde") {
    if (kde_qdbus_command().empty() && !command_exists("plasma-apply-wallpaperimage")) {
      *limitation = "qdbus6, qdbus, qdbus-qt5, or plasma-apply-wallpaperimage is required for KDE Plasma.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-xfce") {
    if (!command_exists("xfconf-query") || !xfce_desktop_active()) {
      *limitation = "A running xfdesktop renderer and xfconf-query are required for Xfce.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-lxqt") {
    if (!command_exists("pcmanfm-qt")) {
      *limitation = "pcmanfm-qt is required for LXQt.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-lxde") {
    if (!command_exists("pcmanfm")) {
      *limitation = "pcmanfm is required for LXDE.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-cosmic") {
    if (cosmic_config_dir().empty()) {
      *limitation = "Cannot resolve COSMIC configuration directory.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-deepin" || adapter == "linux-cutefish") {
    if (find_first_command({"qdbus6", "qdbus", "qdbus-qt5", "dbus-send"}).empty()) {
      *limitation = "qdbus or dbus-send is required for this desktop environment.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-enlightenment" || adapter == "linux-moksha") {
    if (command_exists("enlightenment_remote")) return true;
    const auto tokens = desktop_tokens();
    if (is_wayland_session()) {
      const std::string wl = detect_wayland_setter(tokens);
      if (wl == "linux-swaybg" || wl == "linux-awww" || wl == "linux-swww") {
        return true;
      }
      *limitation = "enlightenment_remote or a supported Wayland setter (swaybg/awww/swww) is required.";
      return false;
    }
    if (detect_x11_setter(tokens).empty()) {
      *limitation = "enlightenment_remote or a fallback X11 wallpaper setter is required.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-lumina") {
    if (xdg_config_home().empty() && (is_wayland_session() || !command_exists("feh"))) {
      *limitation = "Lumina requires XDG_CONFIG_HOME or feh in an X11 session.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-trinity") {
    if (!command_exists("dcop")) {
      *limitation = "dcop is required for Trinity Desktop Environment.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-maui" || adapter == "linux-paperde" ||
      adapter == "linux-wayfire" || adapter == "linux-weston") {
    if (xdg_config_home().empty()) {
      *limitation = "Cannot resolve XDG_CONFIG_HOME for this desktop environment.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-cde") {
    if (detect_x11_setter(desktop_tokens()).empty()) {
      *limitation = "CDE requires an installed X11 wallpaper setter.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-dms") {
    if (!dms_ready()) {
      *limitation = "A running DankMaterialShell (DMS) session with wallpaper IPC is required.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-noctalia") {
    if (!noctalia_ready()) {
      *limitation = "A running Noctalia Shell session with wallpaper IPC is required.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-awww" || adapter == "linux-swww") {
    std::string daemon_err;
    if (query_wallpaper_daemon(adapter, &daemon_err).empty()) {
      *limitation = "The wallpaper daemon is installed but is not running.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-hyprpaper") {
    if (!hyprpaper_ready()) {
      *limitation = "A running hyprpaper daemon with compatible hyprctl IPC is required.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-swaymsg") {
    if (!sway_ready()) {
      *limitation = "The active Sway IPC socket must expose at least one output.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-scrollmsg") {
    if (!scroll_ready()) {
      *limitation = "The active Scroll IPC socket must expose at least one output.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-oguri") {
    if (!oguri_ready()) {
      *limitation = "A running oguri daemon with ogurictl is required.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-xdg-portal") {
    if (!wallpaper_portal_available()) {
      *limitation = "The session has no available XDG Wallpaper portal.";
      return false;
    }
    return true;
  }
  if (adapter == "linux-wpaperd" || adapter == "linux-swaybg" ||
      adapter == "linux-wbg" || adapter == "linux-mpvpaper" ||
      adapter == "linux-wl-wallpaper") {
    if (!layer_shell_available()) {
      *limitation = "The connected Wayland compositor does not expose layer-shell.";
      return false;
    }
    if (adapter == "linux-wpaperd" && !wpaperd_ready()) {
      *limitation = "A running wpaperd daemon with wpaperctl IPC is required.";
      return false;
    }
  }
  return true;
}

inline Json platform_capabilities() {
  const std::string adapter = detect_linux_adapter();
  const auto connectors = resolve_monitor_connector_ids(gdk_display_get_default());
  const bool resolved_outputs = connector_ids_available(connectors);
  const bool graphical = gdk_display_get_default() != nullptr || resolved_outputs ||
                         is_wayland_session() || is_x11_session();
  std::string limitation;
  const bool tools_ready = adapter_required_tools_ready(adapter, &limitation);
  const bool desktop = graphical && tools_ready;

  bool per_display = false;
  if (desktop) {
    if (adapter == "linux-awww" || adapter == "linux-swww") {
      std::string err;
      per_display = !query_wallpaper_daemon(adapter, &err).empty();
    } else if (adapter == "linux-wpaperd") {
      std::string err;
      per_display = resolved_outputs || !query_wpaperd_wallpapers(&err).object().empty();
    } else if (adapter == "linux-xfce") {
      std::string err;
      per_display = resolved_outputs || !enumerate_xfce_image_properties(&err).empty();
    } else if (adapter == "linux-kde") {
      per_display = resolved_outputs && !kde_qdbus_command().empty();
    } else if (adapter == "linux-dms" || adapter == "linux-noctalia" ||
               adapter == "linux-hyprpaper" || adapter == "linux-swaymsg" ||
               adapter == "linux-scrollmsg" || adapter == "linux-swaybg" ||
               adapter == "linux-mpvpaper" || adapter == "linux-oguri" ||
               adapter == "linux-cosmic" || adapter == "linux-wayfire" ||
               adapter == "linux-deepin" || adapter == "linux-xwallpaper" ||
               adapter == "linux-nitrogen" || adapter == "linux-awesome" ||
               adapter == "linux-qtile") {
      // Gate per_display strictly on actually resolving non-"all" output IDs.
      per_display = resolved_outputs;
    }
  }

  const bool lock_screen = desktop && supports_lock_screen(adapter);
  Json placements = json_list();
  if (desktop) {
    for (const char* placement : adapter_placements(adapter)) {
      json_append(placements, json_string(placement));
    }
  }

  Json value = json_map();
  json_set(value, "adapter", json_string(adapter.c_str()));
  json_set(value, "desktop", json_bool(desktop));
  json_set(value, "lockScreen", json_bool(lock_screen));
  json_set(value, "perDisplay", json_bool(per_display));
  json_set(value, "placements", json_ref(placements));
  if (!graphical) {
    json_set(value, "limitation",
             json_string("The graphical session or required desktop tools are unavailable."));
  } else if (!desktop) {
    json_set(value, "limitation", json_string(limitation.c_str()));
  }
  return value;
}

inline bool set_linux_wallpaper(const std::string& image_path,
                                const std::string& placement,
                                const std::string& display_id,
                                std::string* error) {
  if (!validate_image_file(image_path, error)) return false;
  if (!validate_display_id(display_id, error)) return false;

  const std::string adapter = detect_linux_adapter();
  if (!adapter_required_tools_ready(adapter, error)) return false;
  const auto connectors = resolve_monitor_connector_ids(gdk_display_get_default());

  if (is_gsettings_gnome_family(adapter) || adapter == "linux-cinnamon" ||
      is_gsettings_mate_family(adapter)) {
    return set_gsettings_de_wallpaper(adapter, image_path, placement, error);
  }
  if (adapter == "linux-kde") {
    return set_kde_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-xfce") {
    return set_xfce_wallpaper(image_path, placement, display_id, connectors, error);
  }
  if (adapter == "linux-lxqt") return set_lxqt_wallpaper(image_path, placement, error);
  if (adapter == "linux-lxde") return set_lxde_wallpaper(image_path, placement, error);
  if (adapter == "linux-cosmic") {
    return set_cosmic_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-deepin") {
    return set_deepin_wallpaper(image_path, display_id, connectors, error);
  }
  if (adapter == "linux-enlightenment" || adapter == "linux-moksha") {
    return set_enlightenment_wallpaper(image_path, placement, display_id, connectors, error);
  }
  if (adapter == "linux-cutefish") return set_cutefish_wallpaper(image_path, error);
  if (adapter == "linux-trinity") return set_trinity_wallpaper(image_path, placement, error);
  if (adapter == "linux-lumina") return set_lumina_wallpaper(image_path, placement, error);
  if (adapter == "linux-maui") return set_maui_wallpaper(image_path, placement, error);
  if (adapter == "linux-paperde") return set_paperde_wallpaper(image_path, placement, error);
  if (adapter == "linux-cde") {
    return set_cde_wallpaper(image_path, placement, display_id, connectors, error);
  }

  if (adapter == "linux-dms") {
    return set_dms_wallpaper(image_path, display_id, error);
  }
  if (adapter == "linux-noctalia") {
    return set_noctalia_wallpaper(image_path, display_id, connectors, error);
  }
  if (adapter == "linux-awww" || adapter == "linux-swww") {
    return set_swww_wallpaper(adapter, image_path, placement, display_id, error);
  }
  if (adapter == "linux-hyprpaper") {
    return set_hyprpaper_wallpaper(image_path, placement, display_id, connectors, error);
  }
  if (adapter == "linux-swaymsg") {
    return set_swaymsg_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-scrollmsg") {
    return set_scrollmsg_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-swaybg") {
    return set_swaybg_wallpaper(image_path, placement, display_id, connectors, error);
  }
  if (adapter == "linux-wbg") return set_wbg_wallpaper(image_path, placement, error);
  if (adapter == "linux-mpvpaper") {
    return set_mpvpaper_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-wl-wallpaper") return set_wl_wallpaper(image_path, error);
  if (adapter == "linux-oguri") {
    return set_oguri_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-wayfire") {
    return set_wayfire_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-weston") return set_weston_wallpaper(image_path, placement, error);
  if (adapter == "linux-wpaperd") {
    return set_wpaperd_wallpaper(image_path, placement, display_id, error);
  }
  if (adapter == "linux-xdg-portal") {
    return set_xdg_portal_wallpaper(image_path, "background", error);
  }
  if (is_x11_adapter(adapter)) {
    return set_x11_wallpaper(adapter, image_path, placement, display_id, connectors, error);
  }

  *error = "No built-in wallpaper adapter is available";
  return false;
}

inline Json current_desktop_wallpapers(std::string* error) {
  const std::string adapter = detect_linux_adapter();
  const auto connectors = resolve_monitor_connector_ids(gdk_display_get_default());

  if (is_gsettings_gnome_family(adapter) || adapter == "linux-cinnamon" ||
      is_gsettings_mate_family(adapter)) {
    return query_gsettings_de_wallpapers(adapter, error);
  }
  if (adapter == "linux-kde") return query_kde_wallpapers(error);
  if (adapter == "linux-xfce") return query_xfce_wallpapers(error);
  if (adapter == "linux-lxqt" || adapter == "linux-pcmanfm-qt") return query_lxqt_wallpapers();
  if (adapter == "linux-lxde" || adapter == "linux-pcmanfm") return query_lxde_wallpapers();
  if (adapter == "linux-cosmic") return query_cosmic_wallpapers();
  if (adapter == "linux-deepin") return query_deepin_wallpapers(connectors);
  if (adapter == "linux-cutefish") return query_cutefish_wallpapers();
  if (adapter == "linux-trinity") return query_trinity_wallpapers();
  if (adapter == "linux-lumina") return query_lumina_wallpapers();
  if (adapter == "linux-maui") return query_maui_wallpapers();
  if (adapter == "linux-paperde") return query_paperde_wallpapers();
  if (adapter == "linux-wayfire") return query_wayfire_wallpapers();
  if (adapter == "linux-weston") return query_weston_wallpapers();

  if (adapter == "linux-dms") return query_dms_wallpapers(connectors, error);
  if (adapter == "linux-noctalia") return query_noctalia_wallpapers(connectors, error);
  if (adapter == "linux-awww" || adapter == "linux-swww") {
    Json values = json_map();
    const auto outputs = query_wallpaper_daemon(adapter, error);
    if (!error->empty()) return nullptr;
    for (const auto& item : outputs) {
      if (!item.image.empty()) {
        json_set(values, item.name.c_str(), json_string(item.image.c_str()));
      }
    }
    return values;
  }
  if (adapter == "linux-hyprpaper") return query_hyprpaper_wallpapers(error);
  if (adapter == "linux-swaybg") return query_managed_daemon_wallpapers("swaybg");
  if (adapter == "linux-wbg") return query_managed_daemon_wallpapers("wbg");
  if (adapter == "linux-mpvpaper") return query_managed_daemon_wallpapers("mpvpaper");
  if (adapter == "linux-wl-wallpaper") return query_managed_daemon_wallpapers("wl-wallpaper");
  if (adapter == "linux-wpaperd") return query_wpaperd_wallpapers(error);
  if (adapter == "linux-feh") return query_feh_wallpapers();
  if (adapter == "linux-icewmbg") return query_icewm_wallpapers();
  if (adapter == "linux-nitrogen") return query_nitrogen_wallpapers(connectors);

  return json_map();
}

inline bool set_linux_lock_screen(const std::string& image_path, std::string* error) {
  if (!validate_image_file(image_path, error)) return false;
  const std::string adapter = detect_linux_adapter();
  const std::string backend = detect_lock_screen_backend(adapter);
  if (backend.empty()) {
    *error = "This desktop does not expose a separate lock screen wallpaper";
    return false;
  }
  if (backend == "kde") return set_kde_lock_screen(image_path, error);
  if (backend == "xdg-portal") return set_xdg_portal_wallpaper(image_path, "lockscreen", error);
  if (backend == "gnome-screensaver") {
    return run_command({"gsettings", "set", "org.gnome.desktop.screensaver",
                        "picture-uri", path_to_file_uri(image_path)}, error);
  }
  if (backend == "cinnamon-screensaver") {
    return run_command({"gsettings", "set", "org.cinnamon.desktop.screensaver",
                        "picture-uri", path_to_file_uri(image_path)}, error);
  }
  if (backend == "mate-screensaver") {
    return run_command({"gsettings", "set", "org.mate.screensaver",
                        "picture-filename", image_path}, error);
  }
  if (backend == "ukui-screensaver") {
    return run_command({"gsettings", "set", "org.ukui.screensaver",
                        "background", image_path}, error);
  }
  if (backend == "deepin") return set_deepin_lock_screen(image_path, error);
  if (backend == "xfce4-screensaver") {
    return run_command({"xfconf-query", "-c", "xfce4-screensaver", "-p",
                        "/lock/background-image", "-n", "-t", "string", "-s", image_path},
                       error);
  }
  if (backend == "hyprlock") return set_hyprlock_wallpaper(image_path, error);
  if (backend == "swaylock") return set_swaylock_wallpaper(image_path, error);
  if (backend == "gtklock") return set_gtklock_wallpaper(image_path, error);
  if (backend == "betterlockscreen") {
    return run_command({"betterlockscreen", "-u", image_path}, error);
  }
  if (backend == "pantheon" || backend == "accountsservice") {
    return set_accounts_service_background(image_path, error);
  }
  *error = "The active Linux adapter has no lock-screen API";
  return false;
}

inline std::string current_lock_screen_wallpaper(std::string* error) {
  const std::string adapter = detect_linux_adapter();
  const std::string backend = detect_lock_screen_backend(adapter);
  if (backend.empty()) return "";
  if (backend == "kde") return query_kde_lock_screen(error);
  if (backend == "hyprlock") return query_hyprlock_wallpaper();
  if (backend == "swaylock") return query_swaylock_wallpaper();
  if (backend == "gtklock") return query_gtklock_wallpaper();
  if (backend == "pantheon" || backend == "accountsservice") {
    return query_accounts_service_background();
  }
  std::string output;
  bool ok = false;
  if (backend == "gnome-screensaver") {
    ok = capture_command({"gsettings", "get", "org.gnome.desktop.screensaver",
                          "picture-uri"}, &output, error);
  } else if (backend == "cinnamon-screensaver") {
    ok = capture_command({"gsettings", "get", "org.cinnamon.desktop.screensaver",
                          "picture-uri"}, &output, error);
  } else if (backend == "mate-screensaver") {
    ok = capture_command({"gsettings", "get", "org.mate.screensaver",
                          "picture-filename"}, &output, error);
  } else if (backend == "ukui-screensaver") {
    ok = capture_command({"gsettings", "get", "org.ukui.screensaver",
                          "background"}, &output, error);
  } else if (backend == "xfce4-screensaver") {
    ok = capture_command({"xfconf-query", "-c", "xfce4-screensaver", "-p",
                          "/lock/background-image"}, &output, error);
  }
  return ok ? file_path_from_uri_or_quoted(output) : "";
}

}  // namespace linux_driver

#endif  // STILL_LINUX_CAPABILITIES_H_
