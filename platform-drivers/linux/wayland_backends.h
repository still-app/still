#ifndef STILL_LINUX_WAYLAND_BACKENDS_H_
#define STILL_LINUX_WAYLAND_BACKENDS_H_

#include <glib.h>
#include <filesystem>
#include <map>
#include <sstream>
#include <string>
#include <vector>
#include "../common/json.h"
#include "../common/json_parser.h"
#include "backend_detection.h"
#include "driver_common.h"
#include "wallpaper_portal.h"

namespace linux_driver {

struct WallpaperDaemonOutput {
  std::string name;
  gint width = 0;
  gint height = 0;
  double scale = 1.0;
  std::string image;
};

inline std::string wallpaper_daemon_command(const std::string& adapter) {
  if (adapter == "linux-awww") return "awww";
  if (adapter == "linux-swww") return "swww";
  return "";
}

inline std::vector<WallpaperDaemonOutput> query_wallpaper_daemon(
    const std::string& adapter, std::string* error) {
  std::vector<WallpaperDaemonOutput> outputs;
  const std::string command = wallpaper_daemon_command(adapter);
  if (command.empty()) return outputs;
  std::string raw;
  if (!capture_command({command, "query"}, &raw, error)) return outputs;

  std::istringstream lines(raw);
  std::string line;
  const std::string display_marker = ", currently displaying: ";
  const std::string scale_marker = ", scale: ";
  while (std::getline(lines, line)) {
    const size_t display_position = line.find(display_marker);
    if (display_position == std::string::npos) continue;
    const std::string prefix = line.substr(0, display_position);
    const size_t scale_position = prefix.rfind(scale_marker);
    if (scale_position == std::string::npos) continue;
    const std::string identity_and_size = prefix.substr(0, scale_position);
    const size_t size_separator = identity_and_size.rfind(": ");
    if (size_separator == std::string::npos) continue;
    std::string identity = identity_and_size.substr(0, size_separator);
    const size_t namespace_separator = identity.find(": ");
    if (namespace_separator != std::string::npos) {
      identity = identity.substr(namespace_separator + 2);
    }
    const std::string size = identity_and_size.substr(size_separator + 2);
    const size_t size_x = size.find('x');
    if (identity.empty() || size_x == std::string::npos) continue;
    WallpaperDaemonOutput output;
    output.name = identity;
    try {
      output.width = std::stoi(size.substr(0, size_x));
      output.height = std::stoi(size.substr(size_x + 1));
      output.scale = std::stod(prefix.substr(scale_position + scale_marker.size()));
    } catch (...) {
      continue;
    }
    const std::string displaying =
        line.substr(display_position + display_marker.size());
    if (displaying.rfind("image: ", 0) == 0) {
      output.image = displaying.substr(7);
    }
    outputs.push_back(output);
  }
  return outputs;
}

inline bool set_swww_wallpaper(const std::string& adapter,
                               const std::string& image_path,
                               const std::string& placement,
                               const std::string& display_id,
                               std::string* error) {
  const std::string executable = wallpaper_daemon_command(adapter);
  std::string resize = "crop";
  if (placement == "fit") resize = "fit";
  else if (placement == "stretch") resize = "stretch";
  else if (placement == "center") resize = "no";
  std::vector<std::string> command = {executable, "img", "--resize", resize};
  if (!display_id.empty() && display_id != "all") {
    command.push_back("--outputs");
    command.push_back(display_id);
  }
  command.push_back(image_path);
  return run_command(command, error);
}

// ---------------- DMS (DankMaterialShell) ----------------

inline std::string extract_ipc_image_path(const std::string& raw) {
  const std::string cleaned = file_path_from_uri_or_quoted(raw);
  if (!cleaned.empty() && g_path_is_absolute(cleaned.c_str())) return cleaned;
  std::istringstream lines(raw);
  std::string line;
  while (std::getline(lines, line)) {
    const std::string candidate = file_path_from_uri_or_quoted(line);
    if (!candidate.empty() && g_path_is_absolute(candidate.c_str())) return candidate;
  }
  return "";
}

inline bool set_dms_wallpaper(const std::string& image_path,
                              const std::string& display_id,
                              std::string* error) {
  std::string out;
  std::vector<std::string> cmd = {"dms", "ipc", "call", "wallpaper"};
  if (!display_id.empty() && display_id != "all") {
    cmd.push_back("setFor");
    cmd.push_back(display_id);
    cmd.push_back(image_path);
  } else {
    cmd.push_back("set");
    cmd.push_back(image_path);
  }
  if (!capture_command(cmd, &out, error)) return false;
  if (!ipc_response_ok(out)) {
    if (error != nullptr) *error = "DMS wallpaper IPC rejected the request: " + trim(out);
    return false;
  }
  return true;
}

inline Json query_dms_wallpapers(const std::vector<std::string>& connectors,
                                 std::string* error) {
  Json values = json_map();
  for (const auto& connector : connectors) {
    if (connector.empty() || connector == "all") continue;
    std::string raw, ignored;
    if (capture_command({"dms", "ipc", "call", "wallpaper", "getFor", connector},
                        &raw, &ignored) &&
        ipc_response_ok(raw)) {
      const std::string path = extract_ipc_image_path(raw);
      if (!path.empty()) json_set(values, connector.c_str(), json_string(path.c_str()));
    }
  }
  if (values.object().empty()) {
    std::string raw;
    if (capture_command({"dms", "ipc", "call", "wallpaper", "get"}, &raw, error) &&
        ipc_response_ok(raw)) {
      const std::string path = extract_ipc_image_path(raw);
      if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
    }
  }
  return values;
}

// ---------------- Noctalia Shell ----------------

inline std::vector<std::string> noctalia_ipc_prefix(NoctaliaIpcKind kind) {
  if (kind == NoctaliaIpcKind::kNoctaliaShellIpc) {
    return {"noctalia-shell", "ipc", "call", "wallpaper"};
  }
  return {"qs", "-c", "noctalia-shell", "ipc", "call", "wallpaper"};
}

inline bool set_noctalia_wallpaper(const std::string& image_path,
                                   const std::string& display_id,
                                   const std::vector<std::string>& connectors,
                                   std::string* error) {
  const NoctaliaIpcKind kind = detect_noctalia_ipc();
  if (kind == NoctaliaIpcKind::kNone) {
    if (error != nullptr) *error = "Noctalia Shell wallpaper IPC is not running";
    return false;
  }
  const bool per_display = !display_id.empty() && display_id != "all";
  std::string out;
  if (kind == NoctaliaIpcKind::kNoctaliaMsg) {
    std::vector<std::string> cmd = {"noctalia", "msg", "wallpaper-set"};
    if (per_display) cmd.push_back(display_id);
    cmd.push_back(image_path);
    if (!capture_command(cmd, &out, error)) return false;
    if (!ipc_response_ok(out)) {
      if (error != nullptr) *error = "Noctalia wallpaper IPC failed: " + trim(out);
      return false;
    }
    return true;
  }
  auto run_qs_set = [&](const std::string& monitor, std::string* err) {
    auto cmd = noctalia_ipc_prefix(kind);
    cmd.push_back("set");
    cmd.push_back(image_path);
    cmd.push_back(monitor);
    std::string reply;
    if (!capture_command(cmd, &reply, err)) return false;
    if (!ipc_response_ok(reply)) {
      if (err != nullptr) *err = "Noctalia wallpaper IPC failed: " + trim(reply);
      return false;
    }
    return true;
  };
  if (per_display) return run_qs_set(display_id, error);
  std::string global_err;
  if (run_qs_set("", &global_err)) return true;
  if (!connectors.empty()) {
    bool applied_any = false;
    for (const auto& connector : connectors) {
      if (connector.empty() || connector == "all") continue;
      if (!run_qs_set(connector, error)) return false;
      applied_any = true;
    }
    if (applied_any) return true;
  }
  if (error != nullptr) *error = global_err;
  return false;
}

inline Json query_noctalia_wallpapers(const std::vector<std::string>& connectors,
                                      std::string* error) {
  Json values = json_map();
  const NoctaliaIpcKind kind = detect_noctalia_ipc();
  if (kind == NoctaliaIpcKind::kNone) return values;
  auto query_one = [&](const std::string& monitor, std::string* err) -> std::string {
    std::vector<std::string> cmd;
    if (kind == NoctaliaIpcKind::kNoctaliaMsg) {
      cmd = {"noctalia", "msg", "wallpaper-get"};
      if (!monitor.empty()) cmd.push_back(monitor);
    } else {
      cmd = noctalia_ipc_prefix(kind);
      cmd.push_back("get");
      if (!monitor.empty()) cmd.push_back(monitor);
    }
    std::string raw;
    if (!capture_command(cmd, &raw, err) || !ipc_response_ok(raw)) return "";
    return extract_ipc_image_path(raw);
  };
  for (const auto& connector : connectors) {
    if (connector.empty() || connector == "all") continue;
    std::string ignored;
    const std::string path = query_one(connector, &ignored);
    if (!path.empty()) json_set(values, connector.c_str(), json_string(path.c_str()));
  }
  if (values.object().empty()) {
    const std::string path = query_one("", error);
    if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  }
  return values;
}

// ---------------- hyprpaper ----------------

inline bool run_hyprctl_ipc(const std::vector<std::string>& args, std::string* error) {
  std::string out;
  if (!capture_command(args, &out, error)) return false;
  if (!ipc_response_ok(out)) {
    if (error != nullptr) *error = "hyprctl IPC error: " + trim(out);
    return false;
  }
  return true;
}

inline bool set_hyprpaper_wallpaper(const std::string& image_path,
                                    const std::string& placement,
                                    const std::string& display_id,
                                    const std::vector<std::string>& connectors,
                                    std::string* error) {
  std::string loaded, ignored;
  const bool legacy = capture_command({"hyprctl", "hyprpaper", "listloaded"}, &loaded, &ignored) &&
                      ipc_response_ok(loaded);
  if (legacy && !run_hyprctl_ipc({"hyprctl", "hyprpaper", "preload", image_path}, error)) return false;
  std::string mode_prefix;
  if (placement == "fit") mode_prefix = "contain:";
  else if (placement == "tile") mode_prefix = "tile:";
  const std::string mode = placement == "fit" ? "contain" : placement == "tile" ? "tile" : "cover";
  std::vector<std::string> targets;
  if (!display_id.empty() && display_id != "all") targets.push_back(display_id);
  else for (const auto& connector : connectors) if (!connector.empty()) targets.push_back(connector);
  if (targets.empty()) {
    *error = "Cannot resolve Hyprland outputs; an empty monitor only changes the fallback wallpaper";
    return false;
  }
  for (const auto& target : targets) {
    const auto arguments = legacy ? target + "," + mode_prefix + image_path
                                  : target + "," + image_path + "," + mode;
    std::string wp_err;
    if (run_hyprctl_ipc({"hyprctl", "hyprpaper", "wallpaper", arguments}, &wp_err)) continue;
    // hyprpaper v0.7+ also exposes atomic single-step `reload monitor,[mode:]path`.
    std::string reload_err;
    const auto reload_args = target + "," + mode_prefix + image_path;
    if (run_hyprctl_ipc({"hyprctl", "hyprpaper", "reload", reload_args}, &reload_err)) continue;
    if (!mode_prefix.empty() &&
        run_hyprctl_ipc({"hyprctl", "hyprpaper", "reload", target + "," + image_path}, &reload_err)) {
      continue;
    }
    if (error != nullptr) *error = !wp_err.empty() ? wp_err : reload_err;
    return false;
  }
  if (legacy) run_command({"hyprctl", "hyprpaper", "unload", "unused"}, nullptr);
  return true;
}

inline Json query_hyprpaper_wallpapers(std::string* error) {
  Json values = json_map();
  std::string raw;
  if (!capture_command({"hyprctl", "hyprpaper", "listactive"}, &raw, error)) {
    return nullptr;
  }
  std::istringstream lines(raw);
  std::string line;
  while (std::getline(lines, line)) {
    const size_t eq_pos = line.find(" = ");
    const size_t col_pos = line.find(": ");
    size_t sep = std::string::npos;
    size_t width = 0;
    if (eq_pos != std::string::npos && (col_pos == std::string::npos || eq_pos < col_pos)) {
      sep = eq_pos; width = 3;
    } else if (col_pos != std::string::npos) {
      sep = col_pos; width = 2;
    }
    if (sep == std::string::npos) continue;
    const std::string disp = trim(line.substr(0, sep));
    const std::string path = trim(line.substr(sep + width));
    if (!disp.empty() && !path.empty() && g_path_is_absolute(path.c_str())) {
      json_set(values, disp.c_str(), json_string(path.c_str()));
    }
  }
  return values;
}

// ---------------- swaymsg & scrollmsg ----------------

inline std::string sway_bg_mode(const std::string& placement) {
  if (placement == "fit") return "fit";
  if (placement == "stretch") return "stretch";
  if (placement == "center") return "center";
  if (placement == "tile") return "tile";
  return "fill";
}

inline bool set_sway_ipc_wallpaper(const std::string& ipc_cmd,
                                   const std::string& image_path,
                                   const std::string& placement,
                                   const std::string& display_id,
                                   std::string* error) {
  const std::string output =
      (display_id.empty() || display_id == "all") ? "*" : display_id;
  return run_command({ipc_cmd, "output", escape_quoted_string(output), "bg",
                      escape_quoted_string(image_path), sway_bg_mode(placement)},
                     error);
}

inline bool set_swaymsg_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  const std::string& display_id,
                                  std::string* error) {
  return set_sway_ipc_wallpaper("swaymsg", image_path, placement, display_id, error);
}

inline bool set_scrollmsg_wallpaper(const std::string& image_path,
                                    const std::string& placement,
                                    const std::string& display_id,
                                    std::string* error) {
  return set_sway_ipc_wallpaper("scrollmsg", image_path, placement, display_id, error);
}

// ---------------- Managed detached daemons (swaybg, wbg, mpvpaper, wl-wallpaper) ----------------

inline Json query_managed_daemon_wallpapers(const std::string& program) {
  Json values = json_map();
  const auto dir = runtime_state_dir();
  const std::string prefix = "still-" + program + "-";
  std::error_code ec;
  for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
    const std::string name = entry.path().filename().string();
    if (name.rfind(prefix, 0) != 0 || name.size() <= prefix.size() + 4 ||
        name.substr(name.size() - 4) != ".pid") {
      continue;
    }
    const std::string key = name.substr(prefix.size(), name.size() - prefix.size() - 4);
    std::string raw;
    if (!read_small_file(entry.path(), &raw)) continue;
    pid_t pid = 0;
    std::istringstream(raw) >> pid;
    if (!pid_matches_program(pid, program)) continue;
    const auto args = read_proc_cmdline(pid);
    std::string image;
    if (program == "swaybg") {
      for (size_t i = 0; i + 1 < args.size(); ++i) {
        if (args[i] == "-i") { image = args[i + 1]; break; }
      }
    } else if (!args.empty()) {
      for (auto it = args.rbegin(); it != args.rend(); ++it) {
        if (g_path_is_absolute(it->c_str())) { image = *it; break; }
      }
    }
    if (!image.empty()) json_set(values, key.c_str(), json_string(image.c_str()));
  }
  return values;
}

inline bool set_swaybg_wallpaper(const std::string& image_path,
                                 const std::string& placement,
                                 const std::string& display_id,
                                 const std::vector<std::string>& connectors,
                                 std::string* error) {
  const std::string key =
      (display_id.empty() || display_id == "all") ? "all" : display_id;
  // When transitioning from a global `still-swaybg-all.pid` daemon to a single
  // output, preserve the previous image on sibling outputs before replacing `all`
  // so other monitors are never blanked.
  if (key != "all") {
    const auto dir = runtime_state_dir();
    const auto all_pid_file = dir / "still-swaybg-all.pid";
    std::string raw;
    if (read_small_file(all_pid_file, &raw)) {
      pid_t all_pid = 0;
      std::istringstream(raw) >> all_pid;
      if (pid_matches_program(all_pid, "swaybg")) {
        const auto args = read_proc_cmdline(all_pid);
        std::string prev_img, prev_mode = "fill";
        for (size_t i = 0; i + 1 < args.size(); ++i) {
          if (args[i] == "-i") prev_img = args[i + 1];
          else if (args[i] == "-m") prev_mode = args[i + 1];
        }
        if (!prev_img.empty() && g_file_test(prev_img.c_str(), G_FILE_TEST_IS_REGULAR)) {
          for (const auto& other : connectors) {
            if (other.empty() || other == "all" || other == key) continue;
            std::string other_raw;
            pid_t other_pid = 0;
            const bool other_alive =
                read_small_file(dir / ("still-swaybg-" + other + ".pid"), &other_raw) &&
                (std::istringstream(other_raw) >> other_pid) &&
                pid_matches_program(other_pid, "swaybg");
            if (!other_alive) {
              std::string ignored;
              spawn_detached_managed("swaybg",
                                     {"swaybg", "-o", other, "-i", prev_img, "-m", prev_mode},
                                     other, &ignored, /*kill_all_pid=*/false);
            }
          }
        }
      }
    }
  }
  std::vector<std::string> cmd = {"swaybg"};
  if (key != "all") {
    cmd.push_back("-o");
    cmd.push_back(key);
  }
  cmd.push_back("-i");
  cmd.push_back(image_path);
  cmd.push_back("-m");
  cmd.push_back(sway_bg_mode(placement));
  return spawn_detached_managed("swaybg", cmd, key, error, /*kill_all_pid=*/true);
}

inline bool wbg_supports_stretch() {
  std::string out, err;
  capture_command({"wbg", "--help"}, &out, &err);
  const std::string combined = out + "\n" + err;
  return combined.find("-s") != std::string::npos ||
         combined.find("--stretch") != std::string::npos;
}

inline bool set_wbg_wallpaper(const std::string& image_path,
                              const std::string& placement,
                              std::string* error) {
  std::vector<std::string> cmd = {"wbg"};
  if (placement == "stretch" && wbg_supports_stretch()) cmd.push_back("-s");
  cmd.push_back(image_path);
  return spawn_detached_managed("wbg", cmd, "all", error);
}

inline bool set_mpvpaper_wallpaper(const std::string& image_path,
                                   const std::string& placement,
                                   const std::string& display_id,
                                   std::string* error) {
  std::string mpv_opts = "no-audio --loop-file=inf --image-display-duration=inf --panscan=1.0";
  if (placement == "fit") {
    mpv_opts = "no-audio --loop-file=inf --image-display-duration=inf --keepaspect=yes";
  } else if (placement == "stretch") {
    mpv_opts = "no-audio --loop-file=inf --image-display-duration=inf --keepaspect=no";
  } else if (placement == "center") {
    mpv_opts = "no-audio --loop-file=inf --image-display-duration=inf --video-unscaled=yes";
  }
  const std::string key =
      (display_id.empty() || display_id == "all") ? "all" : display_id;
  const std::string target = key == "all" ? "ALL" : key;
  return spawn_detached_managed("mpvpaper",
                                {"mpvpaper", "-o", mpv_opts, target, image_path},
                                key, error);
}

inline bool set_wl_wallpaper(const std::string& image_path, std::string* error) {
  return spawn_detached_managed("wl-wallpaper", {"wl-wallpaper", image_path}, "all", error);
}

// ---------------- oguri (ogurictl) ----------------

inline bool set_oguri_wallpaper(const std::string& image_path,
                                const std::string& placement,
                                const std::string& display_id,
                                std::string* error) {
  const std::string target =
      (display_id.empty() || display_id == "all") ? "*" : display_id;
  std::string mode = "fill";
  if (placement == "fit") mode = "fit";
  else if (placement == "stretch") mode = "stretch";
  else if (placement == "center") mode = "center";
  else if (placement == "tile") mode = "tile";
  return run_command({"ogurictl", "output", target, "--image", image_path,
                      "--scaling-mode", mode},
                     error);
}

// ---------------- Wayfire (wf-background via wayfire.ini) ----------------

inline bool set_wayfire_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  const std::string& display_id,
                                  std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for Wayfire";
    return false;
  }
  const auto ini = config_home / "wayfire.ini";
  const std::string section =
      (!display_id.empty() && display_id != "all") ? ("background:" + display_id) : "background";
  const std::string preserve_aspect = (placement == "stretch") ? "false" : "true";
  return upsert_ini_section_keys(
      ini, section, {{"image", image_path}, {"preserve_aspect", preserve_aspect}}, error, " = ");
}

inline Json query_wayfire_wallpapers() {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  const std::string img = read_ini_section_key(config_home / "wayfire.ini", "background", "image");
  if (!img.empty()) json_set(values, "all", json_string(img.c_str()));
  return values;
}

// ---------------- Weston (weston.ini) ----------------

inline bool set_weston_wallpaper(const std::string& image_path,
                                 const std::string& placement,
                                 std::string* error) {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) {
    *error = "Cannot resolve XDG_CONFIG_HOME for Weston";
    return false;
  }
  std::string bg_type = "scale-crop";
  if (placement == "stretch") bg_type = "scale";
  else if (placement == "center") bg_type = "centered";
  else if (placement == "tile") bg_type = "tile";
  return upsert_ini_section_keys(
      config_home / "weston.ini", "shell",
      {{"background-image", image_path}, {"background-type", bg_type}}, error, "=");
}

inline Json query_weston_wallpapers() {
  Json values = json_map();
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return values;
  const std::string img =
      read_ini_section_key(config_home / "weston.ini", "shell", "background-image");
  if (!img.empty()) json_set(values, "all", json_string(img.c_str()));
  return values;
}

// ---------------- wpaperd ----------------

inline std::filesystem::path wpaperd_config_path() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return {};
  return config_home / "wpaperd/wallpaper.toml";
}

inline std::map<std::string, std::map<std::string, std::string>> parse_wpaperd_toml(
    const std::string& contents) {
  std::map<std::string, std::map<std::string, std::string>> sections;
  std::istringstream lines(contents);
  std::string line, current;
  while (std::getline(lines, line)) {
    line = trim(line);
    if (line.empty() || line.front() == '#') continue;
    if (line.front() == '[' && line.back() == ']') {
      current = trim(line.substr(1, line.size() - 2));
      if (current.size() >= 2 && current.front() == '"' && current.back() == '"') {
        current = current.substr(1, current.size() - 2);
      }
      sections[current];
      continue;
    }
    const size_t eq = line.find('=');
    if (eq == std::string::npos || current.empty()) continue;
    const std::string k = trim(line.substr(0, eq));
    const std::string v = trim(line.substr(eq + 1));
    sections[current][k] = v;
  }
  return sections;
}

inline bool set_wpaperd_wallpaper(const std::string& image_path,
                                  const std::string& placement,
                                  const std::string& display_id,
                                  std::string* error) {
  if (placement != "fill") {
    *error = "wpaperd image adaptation is provided by the image processing plugin";
    return false;
  }
  std::vector<std::string> command = {"wpaperctl", "set", image_path};
  if (!display_id.empty() && display_id != "all") command.push_back(display_id);
  return run_command(command, error);
}

inline Json query_wpaperd_wallpapers(std::string* error = nullptr) {
  Json values = json_map();
  std::string raw;
  if (!capture_command({"wpaperctl", "all-wallpapers", "--json"}, &raw, error)) return values;
  try {
    const auto entries = JsonParser(raw).parse();
    for (const auto& entry : entries.array()) {
      const auto& name = entry.at("display").string();
      const auto& path = entry.at("path").string();
      if (!name.empty() && g_path_is_absolute(path.c_str())) values[name] = path;
    }
  } catch (...) {
    if (error != nullptr) *error = "wpaperctl returned an invalid wallpaper list";
  }
  return values;
}

}  // namespace linux_driver

#endif  // STILL_LINUX_WAYLAND_BACKENDS_H_
