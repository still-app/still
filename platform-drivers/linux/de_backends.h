#ifndef STILL_LINUX_DE_BACKENDS_H_
#define STILL_LINUX_DE_BACKENDS_H_

#include <algorithm>
#include <filesystem>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <vector>
#include "../common/json.h"
#include "../common/json_parser.h"
#include "backend_detection.h"
#include "driver_common.h"

namespace linux_driver {

struct XfceMonitorProperty {
  std::string property;
  std::string monitor;
  std::string workspace;
};

inline std::vector<XfceMonitorProperty> enumerate_xfce_image_properties(
    std::string* error) {
  std::string raw;
  if (!capture_command({"xfconf-query", "-c", "xfce4-desktop", "-l"}, &raw, error)) {
    return {};
  }
  std::vector<XfceMonitorProperty> result;
  std::istringstream lines(raw);
  std::string line;
  while (std::getline(lines, line)) {
    line = trim(line);
    if (line.rfind("/backdrop/screen", 0) != 0) continue;
    const bool is_last_image =
        line.size() > 11 && line.compare(line.size() - 11, 11, "/last-image") == 0;
    const bool is_legacy =
        line.size() > 11 && line.compare(line.size() - 11, 11, "/image-path") == 0;
    if (!is_last_image && !is_legacy) continue;
    const size_t mon_pos = line.find("/monitor");
    if (mon_pos == std::string::npos) continue;
    const size_t mon_start = mon_pos + 8;  // strlen("/monitor")
    const size_t mon_end = line.find('/', mon_start);
    if (mon_end == std::string::npos) continue;
    XfceMonitorProperty item;
    item.property = line;
    item.monitor = line.substr(mon_start, mon_end - mon_start);
    const size_t ws_pos = line.find("/workspace", mon_end);
    if (ws_pos != std::string::npos) {
      const size_t ws_end = line.find('/', ws_pos + 1);
      item.workspace = ws_end == std::string::npos
                           ? line.substr(ws_pos + 1)
                           : line.substr(ws_pos + 1, ws_end - ws_pos - 1);
    }
    result.push_back(item);
  }
  return result;
}

inline std::string xfce_style_property_for(const std::string& image_property) {
  const size_t slash = image_property.rfind('/');
  if (slash == std::string::npos) return "";
  return image_property.substr(0, slash + 1) + "image-style";
}

inline bool set_xfce_wallpaper(const std::string& image_path,
                               const std::string& placement,
                               const std::string& display_id,
                               const std::vector<std::string>& known_connectors,
                               std::string* error) {
  std::string enum_error;
  const auto properties = enumerate_xfce_image_properties(&enum_error);
  std::vector<std::string> targets;
  const bool specific_display = !display_id.empty() && display_id != "all";

  if (specific_display) {
    for (const auto& item : properties) {
      if (item.monitor == display_id) targets.push_back(item.property);
    }
    if (targets.empty()) {
      const std::string lower_disp = to_lower(display_id);
      for (const auto& item : properties) {
        if (to_lower(item.monitor) == lower_disp) targets.push_back(item.property);
      }
    }
    if (targets.empty()) {
      const bool known = std::find(known_connectors.begin(), known_connectors.end(),
                                   display_id) != known_connectors.end();
      if (known) {
        targets.push_back("/backdrop/screen0/monitor" + display_id +
                          "/workspace0/last-image");
      } else {
        *error = "The selected Xfce display is unavailable: " + display_id;
        return false;
      }
    }
  } else {
    for (const auto& item : properties) targets.push_back(item.property);
    if (targets.empty()) {
      if (!enum_error.empty()) {
        *error = enum_error;
        return false;
      }
      if (!known_connectors.empty() && !known_connectors.front().empty()) {
        for (const auto& connector : known_connectors) {
          if (!connector.empty()) {
            targets.push_back("/backdrop/screen0/monitor" + connector +
                              "/workspace0/last-image");
          }
        }
      } else {
        targets.push_back("/backdrop/screen0/monitor0/workspace0/last-image");
      }
    }
  }

  const std::string style_value = std::to_string(xfce_image_style(placement));
  for (const auto& prop : targets) {
    if (!run_command({"xfconf-query", "-c", "xfce4-desktop", "-p", prop, "-n",
                      "-t", "string", "-s", image_path},
                     error)) {
      return false;
    }
    const std::string style_prop = xfce_style_property_for(prop);
    if (!style_prop.empty()) {
      run_command({"xfconf-query", "-c", "xfce4-desktop", "-p", style_prop, "-n",
                   "-t", "int", "-s", style_value},
                  nullptr);
    }
  }
  return true;
}

inline Json query_xfce_wallpapers(std::string* error) {
  Json values = json_map();
  const auto properties = enumerate_xfce_image_properties(error);
  if (!error->empty()) return nullptr;
  std::map<std::string, std::string> best_prop;
  for (const auto& item : properties) {
    if (best_prop.count(item.monitor) == 0 || item.workspace == "workspace0") {
      best_prop[item.monitor] = item.property;
    }
  }
  for (const auto& entry : best_prop) {
    std::string raw, prop_err;
    if (capture_command({"xfconf-query", "-c", "xfce4-desktop", "-p", entry.second},
                        &raw, &prop_err)) {
      const std::string path = file_path_from_uri_or_quoted(raw);
      if (!path.empty()) {
        const std::string key = (best_prop.size() == 1 && entry.first == "0")
                                    ? "all"
                                    : entry.first;
        json_set(values, key.c_str(), json_string(path.c_str()));
      }
    }
  }
  return values;
}

inline std::string kde_qdbus_command() {
  return find_first_command({"qdbus6", "qdbus", "qdbus-qt5"});
}

inline int kde_kscreen_connector_index(const std::string& display_id) {
  if (display_id.empty() || display_id == "all" || !command_exists("kscreen-doctor")) return -1;
  std::string raw, err;
  if (!capture_command({"kscreen-doctor", "-j"}, &raw, &err)) return -1;
  try {
    const auto parsed = JsonParser(raw).parse();
    int enabled_index = 0;
    for (const auto& entry : parsed.at("outputs").array()) {
      const auto& obj = entry.object();
      auto en = obj.find("enabled");
      if (en != obj.end() && en->second.is_bool() && !en->second.boolean()) {
        continue;
      }
      auto name_it = obj.find("name");
      if (name_it != obj.end() && name_it->second.is_string() &&
          name_it->second.string() == display_id) {
        return enabled_index;
      }
      ++enabled_index;
    }
  } catch (...) {}
  return -1;
}

inline std::string kde_apply_fill_mode_arg(const std::string& placement) {
  if (placement == "fit") return "preserveAspectFit";
  if (placement == "stretch") return "stretch";
  if (placement == "center") return "pad";
  if (placement == "tile") return "tile";
  return "preserveAspectCrop";
}

inline bool set_kde_wallpaper(const std::string& image_path,
                              const std::string& placement,
                              const std::string& display_id,
                              std::string* error) {
  const std::string qdbus = kde_qdbus_command();
  const bool specific_display = !display_id.empty() && display_id != "all";
  std::string qdbus_err;
  if (!qdbus.empty()) {
    const std::string uri = path_to_file_uri(image_path);
    const int kscreen_idx = specific_display ? kde_kscreen_connector_index(display_id) : -1;
    const std::string target = !specific_display
        ? "null"
        : "(typeof screenForConnector==='function'?screenForConnector(" +
              escape_quoted_string(display_id) + "):" + std::to_string(kscreen_idx) + ")";
    const std::string script =
        "var target=" + target +
        "; if(target!==null && target<0) "
        "throw new Error('The selected display is unavailable');"
        "var changed=false; var ds=desktops(); for(var i=0;i<ds.length;i++){"
        "var d=ds[i]; if(target===null || d.screen===target){"
        "d.wallpaperPlugin='org.kde.image';"
        "d.currentConfigGroup=['Wallpaper','org.kde.image','General'];"
        "d.writeConfig('Image'," + escape_quoted_string(uri) + ");"
        "d.writeConfig('FillMode'," + std::to_string(kde_fill_mode(placement)) + ");"
        "changed=true;}}"
        "if(!changed) throw new Error('The selected display is unavailable');";
    if (run_command({qdbus, "org.kde.plasmashell", "/PlasmaShell",
                     "org.kde.PlasmaShell.evaluateScript", script},
                    &qdbus_err)) {
      return true;
    }
  }
  // Fallback: plasma-apply-wallpaperimage CLI (global apply).
  if (!specific_display && command_exists("plasma-apply-wallpaperimage")) {
    std::string cli_err;
    if (run_command({"plasma-apply-wallpaperimage", "-f",
                     kde_apply_fill_mode_arg(placement), image_path},
                    &cli_err) ||
        run_command({"plasma-apply-wallpaperimage", image_path}, &cli_err)) {
      return true;
    }
    if (error != nullptr) *error = !qdbus_err.empty() ? qdbus_err : cli_err;
    return false;
  }
  if (error != nullptr) {
    *error = !qdbus_err.empty()
                 ? qdbus_err
                 : "qdbus6, qdbus, qdbus-qt5, or plasma-apply-wallpaperimage is required for KDE Plasma";
  }
  return false;
}

inline Json query_kde_wallpapers(std::string* error) {
  Json values = json_map();
  const std::string qdbus = kde_qdbus_command();
  if (!qdbus.empty()) {
    const std::string script =
        "var ds=desktops(); for(var i=0;i<ds.length;i++){"
        "var d=ds[i]; d.currentConfigGroup=['Wallpaper','org.kde.image','General'];"
        "var img=d.readConfig('Image'); if(img){"
        "var name=(typeof screenName==='function')?screenName(d.screen):(''+d.screen);"
        "print(name+'\\t'+img);}}";
    std::string raw, cmd_err;
    if (capture_command({qdbus, "org.kde.plasmashell", "/PlasmaShell",
                         "org.kde.PlasmaShell.evaluateScript", script},
                        &raw, &cmd_err)) {
      std::istringstream lines(raw);
      std::string line;
      while (std::getline(lines, line)) {
        const size_t tab = line.find('\t');
        if (tab == std::string::npos) continue;
        const std::string screen = trim(line.substr(0, tab));
        const std::string path = file_path_from_uri_or_quoted(line.substr(tab + 1));
        if (!screen.empty() && !path.empty()) {
          json_set(values, screen.c_str(), json_string(path.c_str()));
        }
      }
      if (!values.object().empty()) return values;
    }
  }
  const auto config_home = xdg_config_home();
  if (!config_home.empty()) {
    std::string contents;
    if (read_small_file(config_home / "plasma-org.kde.plasma.desktop-appletsrc",
                        &contents)) {
      std::istringstream lines(contents);
      std::string line;
      bool in_wallpaper_group = false;
      while (std::getline(lines, line)) {
        line = trim(line);
        if (line.size() >= 2 && line.front() == '[' && line.back() == ']') {
          in_wallpaper_group =
              line.find("[Wallpaper][org.kde.image][General]") != std::string::npos;
        } else if (in_wallpaper_group && line.rfind("Image=", 0) == 0) {
          const std::string path = file_path_from_uri_or_quoted(line.substr(6));
          if (!path.empty()) {
            json_set(values, "all", json_string(path.c_str()));
            break;
          }
        }
      }
    }
  }
  (void)error;
  return values;
}

inline bool set_kde_lock_screen(const std::string& image_path, std::string* error) {
  const std::string tool = find_first_command({"kwriteconfig6", "kwriteconfig5"});
  if (tool.empty()) {
    *error = "kwriteconfig6 or kwriteconfig5 is required for KDE lock screen";
    return false;
  }
  if (!run_command({tool, "--file", "kscreenlockerrc", "--group", "Greeter",
                    "--key", "wallpaperPlugin", "org.kde.image"},
                   error)) {
    return false;
  }
  run_command({tool, "--file", "kscreenlockerrc", "--group", "Greeter",
               "--key", "WallpaperPlugin", "org.kde.image"},
              nullptr);
  return run_command({tool, "--file", "kscreenlockerrc", "--group", "Greeter",
                      "--group", "Wallpaper", "--group", "org.kde.image",
                      "--group", "General", "--key", "Image",
                      path_to_file_uri(image_path)},
                     error);
}

inline std::string query_kde_lock_screen(std::string* error) {
  const std::string tool = find_first_command({"kreadconfig6", "kreadconfig5"});
  if (tool.empty()) return "";
  std::string raw;
  if (!capture_command({tool, "--file", "kscreenlockerrc", "--group", "Greeter",
                        "--group", "Wallpaper", "--group", "org.kde.image",
                        "--group", "General", "--key", "Image"},
                       &raw, error)) {
    return "";
  }
  return file_path_from_uri_or_quoted(raw);
}

inline bool set_gsettings_de_wallpaper(const std::string& adapter,
                                       const std::string& image_path,
                                       const std::string& placement,
                                       std::string* error) {
  const std::string uri = path_to_file_uri(image_path);
  const std::string option = gnome_placement(placement);
  if (is_gsettings_gnome_family(adapter)) {
    if (!run_command({"gsettings", "set", "org.gnome.desktop.background",
                      "picture-uri", uri},
                     error)) {
      return false;
    }
    std::string dark_err;
    if (adapter == "linux-gnome" || adapter == "linux-phosh" ||
        gsettings_schema_has_key("org.gnome.desktop.background", "picture-uri-dark")) {
      run_command({"gsettings", "set", "org.gnome.desktop.background",
                   "picture-uri-dark", uri},
                  &dark_err);
    }
    return run_command({"gsettings", "set", "org.gnome.desktop.background",
                        "picture-options", option},
                       error);
  }
  if (adapter == "linux-cinnamon") {
    if (!run_command({"gsettings", "set", "org.cinnamon.desktop.background",
                      "picture-uri", uri},
                     error)) {
      return false;
    }
    return run_command({"gsettings", "set", "org.cinnamon.desktop.background",
                        "picture-options", option},
                       error);
  }
  if (is_gsettings_mate_family(adapter)) {
    if (!run_command({"gsettings", "set", "org.mate.background",
                      "picture-filename", image_path},
                     error)) {
      return false;
    }
    return run_command({"gsettings", "set", "org.mate.background",
                        "picture-options", option},
                       error);
  }
  *error = "Unsupported GSettings adapter: " + adapter;
  return false;
}

inline Json query_gsettings_de_wallpapers(const std::string& adapter,
                                          std::string* error) {
  Json values = json_map();
  std::string output;
  bool ok = false;
  if (is_gsettings_gnome_family(adapter)) {
    std::string scheme, scheme_err;
    const bool prefer_dark =
        gsettings_schema_has_key("org.gnome.desktop.interface", "color-scheme") &&
        capture_command({"gsettings", "get", "org.gnome.desktop.interface", "color-scheme"},
                        &scheme, &scheme_err) &&
        file_path_from_uri_or_quoted(scheme) == "prefer-dark";
    if (prefer_dark &&
        gsettings_schema_has_key("org.gnome.desktop.background", "picture-uri-dark")) {
      std::string dark_out, dark_err;
      if (capture_command({"gsettings", "get", "org.gnome.desktop.background",
                           "picture-uri-dark"},
                          &dark_out, &dark_err)) {
        const std::string dark_path = file_path_from_uri_or_quoted(dark_out);
        if (!dark_path.empty()) {
          json_set(values, "all", json_string(dark_path.c_str()));
          return values;
        }
      }
    }
    ok = capture_command({"gsettings", "get", "org.gnome.desktop.background",
                          "picture-uri"},
                         &output, error);
  } else if (adapter == "linux-cinnamon") {
    ok = capture_command({"gsettings", "get", "org.cinnamon.desktop.background",
                          "picture-uri"},
                         &output, error);
  } else if (is_gsettings_mate_family(adapter)) {
    ok = capture_command({"gsettings", "get", "org.mate.background",
                          "picture-filename"},
                         &output, error);
  }
  if (!ok) {
    if (error != nullptr && error->empty()) {
      *error = "Failed to query desktop background via gsettings";
    }
    return nullptr;
  }
  const std::string path = file_path_from_uri_or_quoted(output);
  if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  return values;
}

}  // namespace linux_driver

#endif  // STILL_LINUX_DE_BACKENDS_H_
