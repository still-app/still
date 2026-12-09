#ifndef STILL_LINUX_DE_EXTRA_BACKENDS_H_
#define STILL_LINUX_DE_EXTRA_BACKENDS_H_

#include <gio/gio.h>
#include <unistd.h>
#include <filesystem>
#include <set>
#include <sstream>
#include <string>
#include <vector>
#include "../common/json.h"
#include "backend_detection.h"
#include "cosmic_backend.h"
#include "driver_common.h"
#include "wayland_backends.h"
#include "x11_backends.h"

namespace linux_driver {

// ---------------- LXQt & LXDE ----------------

inline bool set_lxqt_wallpaper(const std::string& image_path,
                               const std::string& placement,
                               std::string* error) {
  return run_command({"pcmanfm-qt", "--set-wallpaper=" + image_path,
                      "--wallpaper-mode=" + pcmanfm_mode(placement)},
                     error);
}

inline Json query_ini_key_wallpaper(const std::filesystem::path& file,
                                    const std::string& key_prefix) {
  Json values = json_map();
  std::string contents;
  if (!read_small_file(file, &contents)) return values;
  std::istringstream lines(contents);
  std::string line;
  while (std::getline(lines, line)) {
    line = trim(line);
    if (line.rfind(key_prefix, 0) == 0) {
      const std::string path = file_path_from_uri_or_quoted(
          line.substr(key_prefix.size()));
      if (!path.empty()) {
        json_set(values, "all", json_string(path.c_str()));
        break;
      }
    }
  }
  return values;
}

inline Json query_lxqt_wallpapers() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return json_map();
  return query_ini_key_wallpaper(config_home / "pcmanfm-qt/lxqt/settings.conf",
                                 "Wallpaper=");
}

inline bool set_lxde_wallpaper(const std::string& image_path,
                               const std::string& placement,
                               std::string* error) {
  return run_command({"pcmanfm", "--set-wallpaper=" + image_path,
                      "--wallpaper-mode=" + pcmanfm_mode(placement)},
                     error);
}

inline Json query_lxde_wallpapers() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return json_map();
  return query_ini_key_wallpaper(config_home / "pcmanfm/LXDE/desktop-items-0.conf",
                                 "wallpaper=");
}

// ---------------- Deepin DDE ----------------

inline bool set_deepin_wallpaper(const std::string& image_path,
                                 const std::string& display_id,
                                 const std::vector<std::string>& connectors,
                                 std::string* error) {
  const std::string uri = path_to_file_uri(image_path);
  std::vector<std::string> monitors;
  if (!display_id.empty() && display_id != "all") {
    monitors.push_back(display_id);
  } else {
    for (const auto& c : connectors) {
      if (!c.empty()) monitors.push_back(c);
    }
    if (monitors.empty()) monitors.push_back("Primary");
  }
  const std::string qdbus = find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
  const bool has_dbus_send = command_exists("dbus-send");
  if (qdbus.empty() && !has_dbus_send) {
    *error = "qdbus or dbus-send is required for Deepin DDE";
    return false;
  }
  for (const auto& monitor : monitors) {
    std::string err1, err2;
    bool ok = false;
    if (!qdbus.empty()) {
      ok = run_command({qdbus, "org.deepin.dde.Appearance1",
                        "/org/deepin/dde/Appearance1",
                        "org.deepin.dde.Appearance1.SetMonitorBackground",
                        monitor, uri}, &err1) ||
           run_command({qdbus, "com.deepin.daemon.Appearance",
                        "/com/deepin/daemon/Appearance",
                        "com.deepin.daemon.Appearance.SetMonitorBackground",
                        monitor, uri}, &err2);
    }
    if (!ok && has_dbus_send) {
      ok = run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                        "--dest=org.deepin.dde.Appearance1",
                        "/org/deepin/dde/Appearance1",
                        "org.deepin.dde.Appearance1.SetMonitorBackground",
                        "string:" + monitor, "string:" + uri}, &err1) ||
           run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                        "--dest=com.deepin.daemon.Appearance",
                        "/com/deepin/daemon/Appearance",
                        "com.deepin.daemon.Appearance.SetMonitorBackground",
                        "string:" + monitor, "string:" + uri}, &err2);
    }
    if (!ok) {
      *error = !err1.empty() ? err1 : (!err2.empty() ? err2 : "Deepin DDE DBus call failed");
      return false;
    }
  }
  return true;
}

inline std::string parse_dbus_string_reply(const std::string& raw) {
  std::istringstream lines(raw);
  std::string line;
  while (std::getline(lines, line)) {
    line = trim(line);
    const size_t pos = line.find("string \"");
    if (pos != std::string::npos) {
      const size_t end = line.rfind('"');
      if (end > pos + 8) {
        return file_path_from_uri_or_quoted(line.substr(pos + 8, end - pos - 8));
      }
    }
  }
  return file_path_from_uri_or_quoted(raw);
}

inline Json query_deepin_wallpapers(const std::vector<std::string>& connectors) {
  Json values = json_map();
  const std::string qdbus = find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
  const bool has_dbus_send = command_exists("dbus-send");
  std::vector<std::string> monitors;
  for (const auto& c : connectors) {
    if (!c.empty()) monitors.push_back(c);
  }
  if (monitors.empty()) monitors.push_back("Primary");
  for (const auto& monitor : monitors) {
    std::string raw, err;
    bool ok = false;
    if (!qdbus.empty()) {
      ok = capture_command({qdbus, "org.deepin.dde.Appearance1",
                            "/org/deepin/dde/Appearance1",
                            "org.deepin.dde.Appearance1.GetCurrentWorkspaceBackgroundForMonitor",
                            monitor}, &raw, &err) ||
           capture_command({qdbus, "com.deepin.daemon.Appearance",
                            "/com/deepin/daemon/Appearance",
                            "com.deepin.daemon.Appearance.GetCurrentWorkspaceBackgroundForMonitor",
                            monitor}, &raw, &err);
    }
    if (!ok && has_dbus_send) {
      ok = capture_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                            "--dest=org.deepin.dde.Appearance1",
                            "/org/deepin/dde/Appearance1",
                            "org.deepin.dde.Appearance1.GetCurrentWorkspaceBackgroundForMonitor",
                            "string:" + monitor}, &raw, &err) ||
           capture_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                            "--dest=com.deepin.daemon.Appearance",
                            "/com/deepin/daemon/Appearance",
                            "com.deepin.daemon.Appearance.GetCurrentWorkspaceBackgroundForMonitor",
                            "string:" + monitor}, &raw, &err);
    }
    if (ok) {
      const std::string path = parse_dbus_string_reply(raw);
      if (!path.empty()) {
        const std::string key = monitor == "Primary" ? "all" : monitor;
        json_set(values, key.c_str(), json_string(path.c_str()));
      }
    }
  }
  return values;
}

// ---------------- Enlightenment & Moksha ----------------

inline bool set_enlightenment_wallpaper(const std::string& image_path,
                                        const std::string& placement,
                                        const std::string& display_id,
                                        const std::vector<std::string>& connectors,
                                        std::string* error) {
  const std::string ext = to_lower(std::filesystem::path(image_path).extension().string());
  if (command_exists("enlightenment_remote")) {
    if (ext == ".edj") {
      return run_command({"enlightenment_remote", "-desktop-bg-set",
                          "-1", "-1", "-1", "-1", image_path},
                         error);
    }
    if (command_exists("edje_cc")) {
      const auto dir = runtime_state_dir();
      const auto edc_path = dir / "still-enlightenment-bg.edc";
      const auto edj_path = dir / "still-enlightenment-bg.edj";
      const std::string filename = std::filesystem::path(image_path).filename().string();
      const std::string image_dir = std::filesystem::path(image_path).parent_path().string();
      const std::string edc =
          "images { image: " + escape_quoted_string(filename) + " COMP; }\n"
          "collections { group { name: \"e/desktop/background\";\n"
          "  parts { part { name: \"bg\"; type: IMAGE; mouse_events: 0;\n"
          "    description { state: \"default\" 0.0;\n"
          "      image.normal: " + escape_quoted_string(filename) + ";\n"
          "    } } } } }\n";
      std::string compile_err;
      if (atomic_write_file(edc_path, edc, &compile_err) &&
          run_command({"edje_cc", "-id", image_dir, edc_path.string(), edj_path.string()},
                      &compile_err) &&
          run_command({"enlightenment_remote", "-desktop-bg-set",
                       "-1", "-1", "-1", "-1", edj_path.string()},
                      &compile_err)) {
        return true;
      }
    }
  }
  // Clean fallback to X11/Wayland setter when image isn't .edj and edje_cc is absent.
  const auto tokens = desktop_tokens();
  if (!is_wayland_session() && is_x11_session()) {
    const std::string x11 = detect_x11_setter(tokens);
    if (!x11.empty()) {
      return set_x11_wallpaper(x11, image_path, placement, display_id, connectors, error);
    }
  } else if (is_wayland_session()) {
    const std::string wl = detect_wayland_setter(tokens);
    if (wl == "linux-swaybg") {
      return set_swaybg_wallpaper(image_path, placement, display_id, connectors, error);
    }
    if (wl == "linux-awww" || wl == "linux-swww") {
      return set_swww_wallpaper(wl, image_path, placement, display_id, error);
    }
  }
  *error = "Enlightenment/Moksha requires .edj files, edje_cc, or a fallback X11/Wayland setter";
  return false;
}

// ---------------- Cutefish, Trinity, Lumina, Maui Shell, PaperDE, CDE ----------------

inline bool set_cutefish_wallpaper(const std::string& image_path, std::string* error) {
  const std::string qdbus = find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
  std::string err1, err2;
  if (!qdbus.empty()) {
    if (run_command({qdbus, "com.cutefish.Settings", "/Theme",
                     "com.cutefish.Theme.setWallpaper", image_path}, &err1) ||
        run_command({qdbus, "org.cutefish.Settings", "/Theme",
                     "org.cutefish.Theme.setWallpaper", image_path}, &err2)) {
      return true;
    }
  }
  if (command_exists("dbus-send")) {
    if (run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                     "--dest=com.cutefish.Settings", "/Theme",
                     "com.cutefish.Theme.setWallpaper", "string:" + image_path}, &err1) ||
        run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                     "--dest=org.cutefish.Settings", "/Theme",
                     "org.cutefish.Theme.setWallpaper", "string:" + image_path}, &err2)) {
      return true;
    }
    *error = !err1.empty() ? err1 : (!err2.empty() ? err2 : "Cutefish DBus call failed");
    return false;
  }
  *error = !err1.empty() ? err1 : (!err2.empty() ? err2 : "qdbus or dbus-send is required for Cutefish");
  return false;
}

inline Json query_cutefish_wallpapers() {
  Json values = json_map();
  const std::string qdbus = find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
  std::string raw, err;
  bool ok = false;
  if (!qdbus.empty()) {
    ok = capture_command({qdbus, "com.cutefish.Settings", "/Theme",
                          "org.freedesktop.DBus.Properties.Get",
                          "com.cutefish.Theme", "wallpaper"}, &raw, &err) ||
         capture_command({qdbus, "org.cutefish.Settings", "/Theme",
                          "org.freedesktop.DBus.Properties.Get",
                          "org.cutefish.Theme", "wallpaper"}, &raw, &err);
  }
  if (!ok && command_exists("dbus-send")) {
    ok = capture_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                          "--dest=com.cutefish.Settings", "/Theme",
                          "org.freedesktop.DBus.Properties.Get",
                          "string:com.cutefish.Theme", "string:wallpaper"}, &raw, &err) ||
         capture_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                          "--dest=org.cutefish.Settings", "/Theme",
                          "org.freedesktop.DBus.Properties.Get",
                          "string:org.cutefish.Theme", "string:wallpaper"}, &raw, &err);
  }
  if (ok) {
    const std::string path = parse_dbus_string_reply(raw);
    if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  }
  return values;
}

inline bool set_trinity_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  std::string* error) {
  std::string mode = "6";  // Scaled & Cropped (fill)
  if (placement == "fit") mode = "4";
  else if (placement == "stretch") mode = "3";
  else if (placement == "center") mode = "1";
  else if (placement == "tile") mode = "2";
  return run_command({"dcop", "kdesktop", "KBackgroundIface", "setWallpaper",
                      image_path, mode},
                     error);
}

inline Json query_trinity_wallpapers() {
  Json values = json_map();
  std::string raw, err;
  if (capture_command({"dcop", "kdesktop", "KBackgroundIface",
                       "currentWallpaper", "1"}, &raw, &err)) {
    const std::string path = file_path_from_uri_or_quoted(raw);
    if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  }
  return values;
}

inline bool set_lumina_wallpaper(const std::string& image_path,
                                 const std::string& placement,
                                 std::string* error) {
  const auto config_home = xdg_config_home();
  if (!config_home.empty()) {
    const auto conf = config_home / "lumina-desktop/desktopsettings.conf";
    std::string mode = "zoom";
    if (placement == "fit") mode = "fit";
    else if (placement == "stretch") mode = "stretch";
    else if (placement == "center") mode = "center";
    else if (placement == "tile") mode = "tile";
    if (upsert_ini_section_keys(
            conf, "desktop-0",
            {{"background\\filelist", image_path}, {"background\\format", mode}},
            error, "=")) {
      if (!is_wayland_session() && command_exists("feh")) {
        run_command({"feh", feh_flag(placement), image_path}, nullptr);
      }
      return true;
    }
  }
  if (!is_wayland_session() && command_exists("feh")) {
    return run_command({"feh", feh_flag(placement), image_path}, error);
  }
  *error = "Cannot update Lumina desktop settings and feh is unavailable";
  return false;
}

inline Json query_lumina_wallpapers() {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  const std::string raw = read_ini_section_key(
      config_home / "lumina-desktop/desktopsettings.conf", "desktop-0", "background\\filelist");
  // Lumina may store a comma-separated list; report the first valid path.
  const size_t comma = raw.find(',');
  const std::string first = trim(comma == std::string::npos ? raw : raw.substr(0, comma));
  if (!first.empty()) json_set(values, "all", json_string(first.c_str()));
  return values;
}

inline bool set_maui_wallpaper(const std::string& image_path,
                               const std::string& placement,
                               std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for Maui Shell";
    return false;
  }
  const std::string uri = path_to_file_uri(image_path);
  return upsert_ini_section_keys(
      config_home / "Maui/cask.conf", "Background",
      {{"wallpaperSource", uri}, {"fitWallpaper", placement == "fit" ? "true" : "false"}},
      error, "=");
}

inline Json query_maui_wallpapers() {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  const std::string path = read_ini_section_key(
      config_home / "Maui/cask.conf", "Background", "wallpaperSource");
  if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  return values;
}

inline bool set_paperde_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for PaperDE";
    return false;
  }
  std::string mode = "2";  // fill/zoom
  if (placement == "fit") mode = "1";
  else if (placement == "stretch") mode = "0";
  else if (placement == "center") mode = "3";
  else if (placement == "tile") mode = "4";
  return upsert_ini_section_keys(
      config_home / "paperde/paper.conf", "Personalization",
      {{"Background", image_path}, {"BackgroundPosition", mode}}, error, "=");
}

inline Json query_paperde_wallpapers() {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  const std::string path = read_ini_section_key(
      config_home / "paperde/paper.conf", "Personalization", "Background");
  if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  return values;
}

inline bool set_cde_wallpaper(const std::string& image_path,
                              const std::string& placement,
                              const std::string& display_id,
                              const std::vector<std::string>& connectors,
                              std::string* error) {
  const std::string x11 = detect_x11_setter(desktop_tokens());
  if (!x11.empty()) {
    return set_x11_wallpaper(x11, image_path, placement, display_id, connectors, error);
  }
  *error = "CDE requires an X11 root wallpaper setter (xwallpaper, feh, hsetroot, or display)";
  return false;
}

// ---------------- Extended Lock Screens ----------------

inline bool set_accounts_service_background(const std::string& image_path, std::string* error) {
  g_autoptr(GError) dbus_err = nullptr;
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nullptr, &dbus_err);
  if (bus == nullptr) {
    if (error != nullptr) *error = dbus_err ? dbus_err->message : "System DBus unavailable";
    return false;
  }
  const std::string user_path = "/org/freedesktop/Accounts/User" + std::to_string(geteuid());
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.Accounts", user_path.c_str(),
      "org.freedesktop.Accounts.User", "SetBackgroundFile",
      g_variant_new("(s)", image_path.c_str()),
      nullptr, G_DBUS_CALL_FLAGS_NONE, 3000, nullptr, &dbus_err);
  if (reply == nullptr) {
    if (error != nullptr) *error = dbus_err ? dbus_err->message : "AccountsService call failed";
    return false;
  }
  return true;
}

inline std::string query_accounts_service_background() {
  g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nullptr, nullptr);
  if (bus == nullptr) return "";
  const std::string user_path = "/org/freedesktop/Accounts/User" + std::to_string(geteuid());
  g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.Accounts", user_path.c_str(),
      "org.freedesktop.DBus.Properties", "Get",
      g_variant_new("(ss)", "org.freedesktop.Accounts.User", "BackgroundFile"),
      G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, nullptr);
  if (reply == nullptr) return "";
  g_autoptr(GVariant) inner = nullptr;
  g_variant_get(reply, "(v)", &inner);
  if (inner == nullptr || !g_variant_is_of_type(inner, G_VARIANT_TYPE_STRING)) return "";
  return file_path_from_uri_or_quoted(g_variant_get_string(inner, nullptr));
}

inline bool set_hyprlock_wallpaper(const std::string& image_path, std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for hyprlock";
    return false;
  }
  const auto conf = config_home / "hypr/hyprlock.conf";
  std::string existing;
  read_small_file(conf, &existing);
  if (existing.empty()) {
    return atomic_write_file(conf, "background {\n    monitor =\n    path = " + image_path + "\n}\n", error);
  }
  std::istringstream stream(existing);
  std::string line;
  std::ostringstream out;
  bool in_bg = false, updated = false;
  int depth = 0;
  while (std::getline(stream, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    const std::string trimmed = trim(line);
    if (!in_bg) {
      const size_t open_brace = trimmed.find('{');
      if (open_brace != std::string::npos &&
          trim(trimmed.substr(0, open_brace)) == "background") {
        in_bg = true;
        depth = 0;
        for (size_t i = open_brace; i < trimmed.size(); ++i) {
          if (trimmed[i] == '{') ++depth;
          else if (trimmed[i] == '}') --depth;
        }
        if (depth <= 0) {
          in_bg = false;
        }
        out << line << '\n';
        continue;
      }
    } else {
      for (char ch : trimmed) {
        if (ch == '{') ++depth;
        else if (ch == '}') --depth;
      }
      const size_t eq = trimmed.find('=');
      if (!updated && eq != std::string::npos && trim(trimmed.substr(0, eq)) == "path") {
        out << "    path = " << image_path << '\n';
        updated = true;
        if (depth <= 0) in_bg = false;
        continue;
      }
      if (depth <= 0) {
        if (!updated) {
          out << "    path = " << image_path << '\n';
          updated = true;
        }
        in_bg = false;
      }
    }
    out << line << '\n';
  }
  if (!updated) {
    out << "\nbackground {\n    monitor =\n    path = " << image_path << "\n}\n";
  }
  return atomic_write_file(conf, out.str(), error);
}

inline std::string query_hyprlock_wallpaper() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return "";
  std::string existing;
  if (!read_small_file(config_home / "hypr/hyprlock.conf", &existing)) return "";
  std::istringstream stream(existing);
  std::string line;
  bool in_bg = false;
  while (std::getline(stream, line)) {
    const std::string trimmed = trim(line);
    if (!in_bg && trimmed.rfind("background", 0) == 0 && trimmed.find('{') != std::string::npos) {
      in_bg = true;
      continue;
    }
    if (in_bg) {
      if (trimmed.find('}') != std::string::npos) in_bg = false;
      const size_t eq = trimmed.find('=');
      if (eq != std::string::npos && trim(trimmed.substr(0, eq)) == "path") {
        const std::string path = file_path_from_uri_or_quoted(trimmed.substr(eq + 1));
        if (!path.empty() && g_path_is_absolute(path.c_str())) return path;
      }
    }
  }
  return "";
}

inline bool set_swaylock_wallpaper(const std::string& image_path, std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for swaylock";
    return false;
  }
  return upsert_ini_section_keys(config_home / "swaylock/config", "", {{"image", image_path}}, error, "=");
}

inline std::string query_swaylock_wallpaper() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return "";
  return read_ini_section_key(config_home / "swaylock/config", "", "image");
}

inline bool set_gtklock_wallpaper(const std::string& image_path, std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for gtklock";
    return false;
  }
  const auto css_path = config_home / "gtklock/style.css";
  std::string existing;
  read_small_file(css_path, &existing);
  const std::string start_marker = "/* still-managed-background-start */";
  const std::string end_marker = "/* still-managed-background-end */";
  const std::string block =
      start_marker + "\nwindow {\n  background-image: url(" +
      escape_quoted_string(path_to_file_uri(image_path)) +
      ");\n  background-size: cover;\n  background-position: center;\n}\n" + end_marker + "\n";
  const size_t s = existing.find(start_marker);
  const size_t e = existing.find(end_marker);
  if (s != std::string::npos && e != std::string::npos && e > s) {
    existing.replace(s, e - s + end_marker.size(), block);
  } else {
    if (!existing.empty() && existing.back() != '\n') existing += '\n';
    existing += block;
  }
  return atomic_write_file(css_path, existing, error);
}

inline std::string query_gtklock_wallpaper() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return "";
  std::string content;
  if (!read_small_file(config_home / "gtklock/style.css", &content)) return "";
  const std::string start_marker = "/* still-managed-background-start */";
  const std::string end_marker = "/* still-managed-background-end */";
  std::string scope = content;
  const size_t s = content.find(start_marker);
  const size_t e = content.find(end_marker);
  if (s != std::string::npos && e != std::string::npos && e > s) {
    scope = content.substr(s, e - s);
  }
  const size_t url_pos = scope.find("background-image:");
  if (url_pos == std::string::npos) return "";
  const size_t paren = scope.find("url(", url_pos);
  if (paren == std::string::npos) return "";
  size_t pos = paren + 4;
  while (pos < scope.size() && g_ascii_isspace(scope[pos])) ++pos;
  if (pos >= scope.size()) return "";
  std::string raw;
  if (scope[pos] == '"' || scope[pos] == '\'') {
    const char quote = scope[pos++];
    while (pos < scope.size() && scope[pos] != quote) {
      if (scope[pos] == '\\' && pos + 1 < scope.size()) {
        ++pos;
      }
      raw += scope[pos++];
    }
    if (pos >= scope.size() || scope[pos] != quote) return "";
  } else {
    const size_t end_pos = scope.find(')', pos);
    if (end_pos == std::string::npos) return "";
    raw = scope.substr(pos, end_pos - pos);
  }
  return file_path_from_uri_or_quoted(raw);
}

inline bool set_deepin_lock_screen(const std::string& image_path, std::string* error) {
  const std::string uri = path_to_file_uri(image_path);
  const std::string qdbus = find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
  std::string err1, err2;
  if (!qdbus.empty()) {
    if (run_command({qdbus, "org.deepin.dde.Appearance1", "/org/deepin/dde/Appearance1",
                     "org.deepin.dde.Appearance1.Set", "greeterbackground", uri}, &err1) ||
        run_command({qdbus, "com.deepin.daemon.Appearance", "/com/deepin/daemon/Appearance",
                     "com.deepin.daemon.Appearance.Set", "greeterbackground", uri}, &err2)) {
      return true;
    }
  }
  if (command_exists("dbus-send")) {
    if (run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                     "--dest=org.deepin.dde.Appearance1", "/org/deepin/dde/Appearance1",
                     "org.deepin.dde.Appearance1.Set", "string:greeterbackground", "string:" + uri}, &err1) ||
        run_command({"dbus-send", "--session", "--type=method_call", "--print-reply",
                     "--dest=com.deepin.daemon.Appearance", "/com/deepin/daemon/Appearance",
                     "com.deepin.daemon.Appearance.Set", "string:greeterbackground", "string:" + uri}, &err2)) {
      return true;
    }
  }
  if (error != nullptr) *error = !err1.empty() ? err1 : (!err2.empty() ? err2 : "Deepin lock screen DBus call failed");
  return false;
}

}  // namespace linux_driver

#endif  // STILL_LINUX_DE_EXTRA_BACKENDS_H_
