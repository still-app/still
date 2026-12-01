#ifndef STILL_LINUX_X11_BACKENDS_H_
#define STILL_LINUX_X11_BACKENDS_H_

#include <glib.h>
#include <algorithm>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>
#include "../common/json.h"
#include "driver_common.h"

namespace linux_driver {

inline std::string feh_flag(const std::string& placement) {
  if (placement == "fit") return "--bg-max";
  if (placement == "stretch") return "--bg-scale";
  if (placement == "center") return "--bg-center";
  if (placement == "tile") return "--bg-tile";
  return "--bg-fill";
}

inline std::string xwallpaper_flag(const std::string& placement) {
  if (placement == "fit") return "--maximize";
  if (placement == "stretch") return "--stretch";
  if (placement == "center") return "--center";
  if (placement == "tile") return "--tile";
  return "--zoom";
}

inline std::string nitrogen_flag(const std::string& placement) {
  if (placement == "fit") return "--set-auto";
  if (placement == "stretch") return "--set-scaled";
  if (placement == "center") return "--set-centered";
  if (placement == "tile") return "--set-tiled";
  return "--set-zoom-fill";
}

inline std::string hsetroot_flag(const std::string& placement) {
  if (placement == "fit") return "-full";
  if (placement == "stretch") return "-fill";
  if (placement == "center") return "-center";
  if (placement == "tile") return "-tile";
  return "-cover";
}

inline std::string wmsetbg_flag(const std::string& placement) {
  if (placement == "fit") return "-e";
  if (placement == "stretch") return "-s";
  if (placement == "center") return "-c";
  if (placement == "tile") return "-t";
  return "-a";
}

inline std::string fbsetbg_flag(const std::string& placement) {
  if (placement == "fit") return "-a";
  if (placement == "center") return "-c";
  if (placement == "tile") return "-t";
  return "-f";  // fill / stretch -> fullscreen
}

inline std::string bsetbg_flag(const std::string& placement) {
  if (placement == "fit") return "-aspect";
  if (placement == "center") return "-center";
  if (placement == "tile") return "-tile";
  return "-full";
}

inline bool set_icewmbg_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  std::string* error) {
  const std::string scaled = (placement == "center" || placement == "tile") ? "0" : "1";
  const std::string centered = (placement == "center") ? "1" : "0";
  const std::string home = env_or_empty("HOME");
  if (!home.empty() && g_path_is_absolute(home.c_str())) {
    const std::vector<std::pair<std::string, std::string>> entries = {
        {"DesktopBackgroundImage", escape_quoted_string(image_path)},
        {"DesktopBackgroundScaled", scaled},
        {"DesktopBackgroundCenter", centered},
    };
    std::string write_err;
    upsert_ini_section_keys(std::filesystem::path(home) / ".icewm/preferences", "", entries,
                            &write_err, "=");
    upsert_ini_section_keys(std::filesystem::path(home) / ".icewm/prefoverride", "", entries,
                            &write_err, "=");
  }
  // `icewmbg -p` (--replace) replaces any running icewmbg daemon and applies
  // the explicit image/scaling/centering immediately (overriding themes).
  // Never run synchronously because icewmbg stays resident in the foreground.
  std::vector<std::string> cmd = {"icewmbg", "-p", "-a", scaled, "-e", centered, "-i", image_path};
  return spawn_detached_managed("icewmbg", cmd, "all", error, true, true);
}

inline bool set_awesome_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  const std::string& display_id,
                                  std::string* error) {
  const std::string escaped_path = escape_lua_string(image_path);
  std::string call = "gears.wallpaper.maximized(" + escaped_path + ", s, true)";
  if (placement == "fit") call = "gears.wallpaper.fit(" + escaped_path + ", s)";
  else if (placement == "center") call = "gears.wallpaper.centered(" + escaped_path + ", s)";
  else if (placement == "tile") call = "gears.wallpaper.tiled(" + escaped_path + ", s)";

  std::string lua = "local gears = require('gears'); local applied = false; for s in screen do ";
  if (!display_id.empty() && display_id != "all") {
    lua += "if s.outputs and s.outputs[" + escape_lua_string(display_id) + "] then " + call +
           "; applied = true end ";
  } else {
    lua += call + "; applied = true ";
  }
  lua += "end; if not applied then error('The selected display is unavailable') end";
  return run_command({"awesome-client", lua}, error);
}

inline bool set_qtile_wallpaper(const std::string& image_path,
                                const std::string& placement,
                                const std::string& display_id,
                                const std::vector<std::string>& connectors,
                                std::string* error) {
  const std::string mode = (placement == "stretch") ? "stretch" : "fill";
  if (!display_id.empty() && display_id != "all") {
    int idx = -1;
    for (size_t i = 0; i < connectors.size(); ++i) {
      if (connectors[i] == display_id) { idx = static_cast<int>(i); break; }
    }
    if (idx < 0) {
      *error = "The selected display is unavailable for Qtile: " + display_id;
      return false;
    }
    return run_command({"qtile", "cmd-obj", "-o", "screen", std::to_string(idx),
                        "-f", "set_wallpaper", "-a", image_path, mode},
                       error);
  }
  const size_t count = std::max<size_t>(1, connectors.size());
  for (size_t i = 0; i < count; ++i) {
    if (!run_command({"qtile", "cmd-obj", "-o", "screen", std::to_string(i),
                      "-f", "set_wallpaper", "-a", image_path, mode},
                     error)) {
      if (i == 0) return false;
      break;
    }
  }
  return true;
}

inline bool set_fvwm_root_wallpaper(const std::string& image_path,
                                    const std::string& placement,
                                    const std::string& display_id,
                                    const std::vector<std::string>& connectors,
                                    std::string* error);

inline bool set_x11_wallpaper(const std::string& adapter,
                              const std::string& image_path,
                              const std::string& placement,
                              const std::string& display_id,
                              const std::vector<std::string>& connectors,
                              std::string* error) {
  const bool per_display = !display_id.empty() && display_id != "all";

  if (adapter == "linux-awesome") {
    return set_awesome_wallpaper(image_path, placement, display_id, error);
  }

  if (adapter == "linux-qtile") {
    return set_qtile_wallpaper(image_path, placement, display_id, connectors, error);
  }

  if (adapter == "linux-xwallpaper") {
    std::vector<std::string> cmd = {"xwallpaper"};
    if (per_display) {
      cmd.push_back("--output");
      cmd.push_back(display_id);
    }
    cmd.push_back(xwallpaper_flag(placement));
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-feh") {
    return run_command({"feh", feh_flag(placement), image_path}, error);
  }

  if (adapter == "linux-nitrogen") {
    std::vector<std::string> cmd = {"nitrogen"};
    if (per_display) {
      int head_index = -1;
      for (size_t i = 0; i < connectors.size(); ++i) {
        if (connectors[i] == display_id) {
          head_index = static_cast<int>(i);
          break;
        }
      }
      if (head_index < 0) {
        *error = "The selected display is unavailable for nitrogen: " + display_id;
        return false;
      }
      cmd.push_back("--head=" + std::to_string(head_index));
    }
    cmd.push_back(nitrogen_flag(placement));
    cmd.push_back("--save");
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-hsetroot") {
    return run_command({"hsetroot", hsetroot_flag(placement), image_path}, error);
  }

  if (adapter == "linux-imlibsetroot") {
    std::string flag = "-s";
    if (placement == "fit") flag = "-a";
    else if (placement == "center") flag = "-c";
    else if (placement == "tile") flag = "-t";
    return run_command({"imlibsetroot", flag, image_path}, error);
  }

  if (adapter == "linux-wmsetbg") {
    const auto tokens = desktop_tokens();
    std::vector<std::string> cmd = {"wmsetbg"};
    if (has_desktop_token(tokens, "wmaker") || has_desktop_token(tokens, "windowmaker")) {
      cmd.push_back("-u");
    }
    cmd.push_back(wmsetbg_flag(placement));
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-fbsetbg") {
    return run_command({"fbsetbg", fbsetbg_flag(placement), image_path}, error);
  }

  if (adapter == "linux-bsetbg") {
    return run_command({"bsetbg", bsetbg_flag(placement), image_path}, error);
  }

  if (adapter == "linux-icewmbg") {
    return set_icewmbg_wallpaper(image_path, placement, error);
  }

  if (adapter == "linux-esetroot") {
    const std::string bin = find_first_command({"Esetroot", "esetroot"});
    if (bin.empty()) {
      *error = "Esetroot is unavailable";
      return false;
    }
    std::vector<std::string> cmd = {bin};
    if (placement == "fit") cmd.push_back("-fit");
    else if (placement == "center") cmd.push_back("-center");
    else if (placement != "tile") cmd.push_back("-scale");
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-habak") {
    std::string flag = "-ms";
    if (placement == "stretch") flag = "-mS";
    else if (placement == "center") flag = "-mC";
    return run_command({"habak", flag, image_path}, error);
  }

  if (adapter == "linux-xsri") {
    std::vector<std::string> cmd = {"xsri"};
    if (placement == "stretch") {
      cmd.push_back("--scale-width=100");
      cmd.push_back("--scale-height=100");
    } else if (placement == "center") {
      cmd.push_back("--center-x");
      cmd.push_back("--center-y");
    } else if (placement == "tile") {
      cmd.push_back("--tile");
    } else {
      cmd.push_back("--keep-aspect");
      cmd.push_back("--scale-width=100");
      cmd.push_back("--scale-height=100");
    }
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-pcmanfm-qt") {
    return run_command({"pcmanfm-qt", "--set-wallpaper=" + image_path,
                        "--wallpaper-mode=" + pcmanfm_mode(placement)},
                       error);
  }

  if (adapter == "linux-pcmanfm") {
    return run_command({"pcmanfm", "--set-wallpaper=" + image_path,
                        "--wallpaper-mode=" + pcmanfm_mode(placement)},
                       error);
  }

  if (adapter == "linux-fvwm-root") {
    return set_fvwm_root_wallpaper(image_path, placement, display_id, connectors, error);
  }

  if (adapter == "linux-xsetbg") {
    const std::string bin = find_first_command({"xsetbg", "xli"});
    if (bin.empty()) {
      *error = "xsetbg or xli is unavailable";
      return false;
    }
    std::vector<std::string> cmd = {bin};
    if (bin == "xli") cmd.push_back("-onroot");
    if (placement == "stretch") cmd.push_back("-fullscreen");
    else if (placement == "center") cmd.push_back("-center");
    else if (placement != "tile") cmd.push_back("-maxpect");
    cmd.push_back(image_path);
    return run_command(cmd, error);
  }

  if (adapter == "linux-imagemagick") {
    return run_command({"display", "-window", "root", image_path}, error);
  }

  *error = "Unsupported X11 wallpaper adapter: " + adapter;
  return false;
}

inline bool set_fvwm_root_wallpaper(const std::string& image_path,
                                    const std::string& placement,
                                    const std::string& display_id,
                                    const std::vector<std::string>& connectors,
                                    std::string* error) {
  const std::string ext = to_lower(std::filesystem::path(image_path).extension().string());
  if (ext == ".png" || ext == ".xpm") {
    return run_command({"fvwm-root", "-r", image_path}, error);
  }
  // fvwm-root only decodes PNG and XPM natively; fall back to another X11 setter cleanly.
  const std::vector<std::pair<const char*, const char*>> fallbacks = {
      {"xwallpaper", "linux-xwallpaper"},
      {"feh", "linux-feh"},
      {"nitrogen", "linux-nitrogen"},
      {"hsetroot", "linux-hsetroot"},
      {"imlibsetroot", "linux-imlibsetroot"},
      {"Esetroot", "linux-esetroot"},
      {"esetroot", "linux-esetroot"},
      {"display", "linux-imagemagick"},
  };
  for (const auto& entry : fallbacks) {
    if (command_exists(entry.first)) {
      return set_x11_wallpaper(entry.second, image_path, placement, display_id, connectors, error);
    }
  }
  *error = "fvwm-root only supports PNG and XPM images; install feh or xwallpaper for other formats";
  return false;
}

inline Json query_feh_wallpapers() {
  Json values = json_map();
  const std::string home = env_or_empty("HOME");
  if (home.empty()) return values;
  std::string content;
  if (!read_small_file(std::filesystem::path(home) / ".fehbg", &content)) {
    return values;
  }
  std::istringstream lines(content);
  std::string line;
  while (std::getline(lines, line)) {
    line = trim(line);
    if (line.empty() || line.front() == '#') continue;
    std::string found;
    for (size_t i = 0; i < line.size();) {
      if (line[i] == '\'' || line[i] == '"') {
        const char q = line[i++];
        std::string token;
        while (i < line.size()) {
          if (q == '\'' && line[i] == '\'') {
            if (i + 3 < line.size() && line.compare(i, 4, "'\\''") == 0) {
              token += '\'';
              i += 4;
              continue;
            }
            ++i;
            break;
          }
          if (q == '"' && line[i] == '"') {
            ++i;
            break;
          }
          if (q == '"' && line[i] == '\\' && i + 1 < line.size()) {
            token += line[++i];
          } else {
            token += line[i];
          }
          ++i;
        }
        if (!token.empty() && g_path_is_absolute(token.c_str())) found = token;
      } else {
        ++i;
      }
    }
    if (!found.empty()) json_set(values, "all", json_string(found.c_str()));
  }
  return values;
}

inline Json query_icewm_wallpapers() {
  Json values = json_map();
  const std::string home = env_or_empty("HOME");
  if (home.empty()) return values;
  const std::string path = read_ini_section_key(
      std::filesystem::path(home) / ".icewm/preferences", "", "DesktopBackgroundImage");
  if (!path.empty() && g_path_is_absolute(path.c_str())) {
    json_set(values, "all", json_string(path.c_str()));
  }
  return values;
}

inline Json query_nitrogen_wallpapers(const std::vector<std::string>& connectors) {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  std::string content;
  if (!read_small_file(config_home / "nitrogen/bg-saved.cfg", &content)) {
    return values;
  }
  std::istringstream lines(content);
  std::string line, current_key;
  while (std::getline(lines, line)) {
    line = trim(line);
    if (line.size() >= 2 && line.front() == '[' && line.back() == ']') {
      const std::string sec = line.substr(1, line.size() - 2);
      if (sec == "xin_-1" || sec == ":0.0") {
        current_key = "all";
      } else if (sec.rfind("xin_", 0) == 0) {
        try {
          const int idx = std::stoi(sec.substr(4));
          if (idx >= 0 && static_cast<size_t>(idx) < connectors.size() &&
              !connectors[static_cast<size_t>(idx)].empty()) {
            current_key = connectors[static_cast<size_t>(idx)];
          } else {
            current_key = std::to_string(idx);
          }
        } catch (...) {
          current_key.clear();
        }
      } else {
        current_key.clear();
      }
    } else if (!current_key.empty() && line.rfind("file=", 0) == 0) {
      const std::string path = trim(line.substr(5));
      if (!path.empty()) {
        json_set(values, current_key.c_str(), json_string(path.c_str()));
      }
    }
  }
  return values;
}

inline bool is_x11_adapter(const std::string& adapter) {
  return adapter == "linux-awesome" || adapter == "linux-qtile" ||
         adapter == "linux-xwallpaper" || adapter == "linux-feh" ||
         adapter == "linux-nitrogen" || adapter == "linux-hsetroot" ||
         adapter == "linux-imlibsetroot" || adapter == "linux-wmsetbg" ||
         adapter == "linux-fbsetbg" || adapter == "linux-bsetbg" ||
         adapter == "linux-icewmbg" || adapter == "linux-esetroot" ||
         adapter == "linux-habak" || adapter == "linux-xsri" ||
         adapter == "linux-pcmanfm-qt" || adapter == "linux-pcmanfm" ||
         adapter == "linux-fvwm-root" || adapter == "linux-xsetbg" ||
         adapter == "linux-imagemagick";
}

}  // namespace linux_driver

#endif  // STILL_LINUX_X11_BACKENDS_H_
