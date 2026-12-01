#ifndef STILL_LINUX_COSMIC_BACKEND_H_
#define STILL_LINUX_COSMIC_BACKEND_H_

#include <filesystem>
#include <set>
#include <string>
#include "../common/json.h"
#include "../common/json_parser.h"
#include "driver_common.h"

namespace linux_driver {

// ---------------- COSMIC (cosmic-bg config files) ----------------

inline std::filesystem::path cosmic_config_dir() {
  const auto config_home = xdg_config_home();
  if (config_home.empty()) return {};
  const auto cosmic = config_home / "cosmic";
  const auto dark = cosmic / "com.system76.CosmicBackground.Dark/v1";
  const auto light = cosmic / "com.system76.CosmicBackground.Light/v1";
  // cosmic-bg moved to per-theme contexts in November 2026. Use the contexts
  // actually prepared by the installed daemon, retaining older shared configs.
  if (std::filesystem::exists(dark) || std::filesystem::exists(light)) {
    std::string is_dark;
    read_small_file(cosmic / "com.system76.CosmicTheme.Mode/v1/is_dark", &is_dark);
    return trim(is_dark) == "false" ? light : dark;
  }
  const auto shared = cosmic / "com.system76.CosmicBackground/v1";
  return std::filesystem::exists(shared) ? shared : std::filesystem::path{};
}

inline std::string cosmic_ron_entry(const std::string& output_name,
                                    const std::string& image_path,
                                    const std::string& placement) {
  return "(\n"
         "    output: " + escape_quoted_string(output_name) + ",\n"
         "    source: Path(" + escape_quoted_string(image_path) + "),\n"
         "    filter_by_theme: false,\n"
         "    rotation_frequency: 300,\n"
         "    filter_method: Lanczos,\n"
         "    scaling_mode: " +
             (placement == "fit" ? std::string("Fit((0.0, 0.0, 0.0))")
                                  : cosmic_scaling_mode(placement)) + ",\n"
         "    sampling_method: Alphanumeric,\n"
         ")\n";
}

inline std::string parse_cosmic_path(const std::string& content) {
  const std::string marker = "Path(\"";
  const size_t pos = content.find(marker);
  if (pos == std::string::npos) return "";
  const auto start = pos + marker.size() - 1;
  for (size_t i = pos + marker.size(); i < content.size(); ++i) {
    if (content[i] == '\\' && i + 1 < content.size()) {
      ++i;
    } else if (content[i] == '"') {
      try {
        return JsonParser(content.substr(start, i - start + 1)).parse().string();
      } catch (...) {
        return "";
      }
    }
  }
  return "";
}

inline bool set_cosmic_wallpaper(const std::string& image_path,
                                 const std::string& placement,
                                 const std::string& display_id,
                                 std::string* error) {
  const auto dir = cosmic_config_dir();
  if (dir.empty()) {
    *error = "Cannot locate COSMIC configuration directory";
    return false;
  }
  const bool per_output = !display_id.empty() && display_id != "all";
  if (!per_output) {
    if (!atomic_write_file(dir / "same-on-all", "true\n", error)) return false;
    return atomic_write_file(dir / "all",
                             cosmic_ron_entry("all", image_path, placement), error);
  }
  if (!atomic_write_file(dir / "same-on-all", "false\n", error)) return false;
  if (!atomic_write_file(dir / ("output." + display_id),
                         cosmic_ron_entry(display_id, image_path, placement), error)) {
    return false;
  }
  // Keep `backgrounds` list synchronized with existing output.* entries.
  std::set<std::string> outputs{display_id};
  std::error_code ec;
  for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
    const std::string name = entry.path().filename().string();
    if (name.rfind("output.", 0) == 0 && name.size() > 7) {
      outputs.insert(name.substr(7));
    }
  }
  std::string list = "[\n";
  for (const auto& out : outputs) {
    list += "    " + escape_quoted_string(out) + ",\n";
  }
  list += "]\n";
  return atomic_write_file(dir / "backgrounds", list, error);
}

inline Json query_cosmic_wallpapers() {
  Json values = json_map();
  const auto dir = cosmic_config_dir();
  if (dir.empty()) return values;
  std::string same_on_all;
  const bool per_output =
      read_small_file(dir / "same-on-all", &same_on_all) &&
      trim(same_on_all) == "false";
  if (per_output) {
    std::error_code ec;
    for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
      const std::string name = entry.path().filename().string();
      if (name.rfind("output.", 0) != 0 || name.size() <= 7) continue;
      std::string content;
      if (read_small_file(entry.path(), &content)) {
        const std::string path = parse_cosmic_path(content);
        if (!path.empty()) {
          const std::string output_id = name.substr(7);
          json_set(values, output_id.c_str(), json_string(path.c_str()));
        }
      }
    }
    if (!values.object().empty()) return values;
  }
  std::string all_content;
  if (read_small_file(dir / "all", &all_content)) {
    const std::string path = parse_cosmic_path(all_content);
    if (!path.empty()) json_set(values, "all", json_string(path.c_str()));
  }
  return values;
}

}  // namespace linux_driver

#endif
