#include <gtk/gtk.h>
#include <algorithm>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <iostream>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>
#include "../common/json.h"
#include "capabilities.h"
#include "custom_command.h"
#include "desktop_state.h"
#include "monitor_identity.h"

namespace {

Json list_displays(bool native_only = false) {
  Json values = json_list();
  GdkDisplay* display = gdk_display_get_default();
  const std::string adapter = linux_driver::detect_linux_adapter();
  std::string daemon_error;
  const std::vector<linux_driver::WallpaperDaemonOutput> daemon_outputs =
      native_only ? std::vector<linux_driver::WallpaperDaemonOutput>{}
                  : linux_driver::query_wallpaper_daemon(adapter, &daemon_error);
  if (!native_only && (adapter == "linux-awww" || adapter == "linux-swww") &&
      !daemon_outputs.empty()) {
    // The daemon's connectors and GTK monitors are independent enumerations.
    // XWayland can expose only one monitor, or list them in another order.
    std::set<std::string> seen;
    for (size_t index = 0; index < daemon_outputs.size(); ++index) {
      const auto& output = daemon_outputs[index];
      if (output.name.empty() || !seen.insert(output.name).second) continue;
      Json item = json_map();
      json_set(item, "id", json_string(output.name.c_str()));
      json_set(item, "name", json_string(output.name.c_str()));
      json_set(item, "width", json_int(output.width));
      json_set(item, "height", json_int(output.height));
      json_set(item, "scale", json_float(output.scale));
      json_set(item, "isPrimary", json_bool(index == 0));
      json_append(values, item);
    }
    return values;
  }
  const auto connectors = display != nullptr ? monitor_connectors(display)
                                             : std::vector<std::string>{};
  const bool identified = linux_driver::connector_ids_available(connectors);
  if (!identified) {
    const auto compositor_monitors = query_compositor_monitors();
    if (!compositor_monitors.empty()) {
      std::set<std::string> seen;
      for (size_t index = 0; index < compositor_monitors.size(); ++index) {
        const auto& mon = compositor_monitors[index];
        if (mon.id.empty() || !seen.insert(mon.id).second) continue;
        Json item = json_map();
        json_set(item, "id", json_string(mon.id.c_str()));
        json_set(item, "name", json_string(mon.name.empty() ? mon.id.c_str() : mon.name.c_str()));
        Json aliases = json_list();
        json_append(aliases, json_string(std::to_string(index).c_str()));
        json_set(item, "legacyIds", aliases);
        if (mon.width > 0) json_set(item, "width", json_int(mon.width));
        if (mon.height > 0) json_set(item, "height", json_int(mon.height));
        json_set(item, "scale", json_float(mon.scale > 0.0 ? mon.scale : 1.0));
        json_set(item, "isPrimary", json_bool(mon.is_primary));
        json_append(values, item);
      }
      return values;
    }
  }
  if (display == nullptr) return values;
  const gint count = gdk_display_get_n_monitors(display);
  GdkMonitor* primary = gdk_display_get_primary_monitor(display);
  // A server without connector identities can still accept a global wallpaper.
  // Do not persist per-screen preferences under unstable enumeration indices.
  std::set<std::string> seen;
  for (gint index = 0; index < (identified ? count : std::min(count, 1)); index++) {
    GdkMonitor* monitor = !identified && primary != nullptr
                              ? primary
                              : gdk_display_get_monitor(display, index);
    GdkRectangle geometry{};
    gdk_monitor_get_geometry(monitor, &geometry);
    const gchar* model = gdk_monitor_get_model(monitor);
    const std::string id = identified ? connectors[index] : "all";
    if (id.empty() || !seen.insert(id).second) continue;
    Json item = json_map();
    const gint monitor_scale = gdk_monitor_get_scale_factor(monitor);
    const std::string name =
        !identified ? "All displays"
                    : (model == nullptr || std::strlen(model) == 0 ? id : model);
    json_set(item, "id", json_string(id.c_str()));
    json_set(item, "name", json_string(name.c_str()));
    if (identified) {
      Json aliases = json_list();
      json_append(aliases, json_string(std::to_string(index).c_str()));
      json_set(item, "legacyIds", aliases);
    }
    json_set(item, "width", json_int(geometry.width * monitor_scale));
    json_set(item, "height", json_int(geometry.height * monitor_scale));
    json_set(item, "scale", json_float(monitor_scale));
    json_set(item, "isPrimary", json_bool(!identified || monitor == primary));
    json_append(values, item);
  }
  return values;
}

Json custom_capabilities(const custom_wallpaper::Configuration& configuration) {
  const auto displays = list_displays(true);
  bool identified = !displays.array().empty();
  for (const auto& display : displays.array()) {
    identified = identified && display.at("id").string() != "all";
  }
  const bool command_available = custom_wallpaper::executable_available(configuration.command);
  const bool query_available =
      !configuration.query || custom_wallpaper::executable_available(*configuration.query);
  const bool graphical = gdk_display_get_default() != nullptr;
  const bool desktop =
      graphical && command_available && query_available && (!configuration.per_display || identified);
  Json result = json_map(), placements = json_list();
  if (desktop) {
    for (const auto& placement : configuration.placements) placements.append(placement);
  }
  result["adapter"] = "linux-command";
  result["desktop"] = desktop;
  result["lockScreen"] = false;
  result["perDisplay"] = desktop && configuration.per_display;
  result["placements"] = placements;
  result["queryDesktop"] = desktop && configuration.query.has_value();
  result["undo"] = configuration.query ? "image_only" : "unavailable";
  if (!graphical) {
    result["limitation"] = "A graphical session is required to run this wallpaper command.";
  } else if (!command_available) {
    result["limitation"] = "The configured wallpaper program is not installed or executable.";
  } else if (!query_available) {
    result["limitation"] = "The configured current-wallpaper query program is unavailable.";
  } else if (configuration.per_display && !identified) {
    result["limitation"] =
        "This session does not expose stable display identifiers for a per-display command.";
  } else if (!configuration.query) {
    result["limitation"] =
        "This command cannot query the current desktop; reliable Undo is unavailable.";
  } else {
    result["limitation"] =
        "Undo restores queried image paths only, not external desktop appearance options.";
  }
  return result;
}

Json custom_current_images(const custom_wallpaper::Configuration& configuration) {
  Json result = json_map();
  if (!configuration.query) return result;
  std::string output = custom_wallpaper::run(*configuration.query, {});
  if (configuration.query_format == "path") {
    if (configuration.per_display) {
      throw std::runtime_error("Per-display queries must return a path_map");
    }
    if (!output.empty() && output.back() == '\n') output.pop_back();
    if (!output.empty() && output.back() == '\r') output.pop_back();
    if (output.empty()) return result;
    result["all"] = output;
  } else {
    result = JsonParser(output).parse();
  }
  std::set<std::string> allowed;
  if (configuration.per_display) {
    const auto displays = list_displays(true);
    for (const auto& display : displays.array()) allowed.insert(display.at("id").string());
  } else {
    allowed.insert("all");
  }
  try {
    for (const auto& entry : result.object()) {
      const auto& image = entry.second.string();
      if (allowed.count(entry.first) == 0 || image.find('\0') != std::string::npos ||
          !g_path_is_absolute(image.c_str()) || !g_file_test(image.c_str(), G_FILE_TEST_IS_REGULAR)) {
        throw std::runtime_error(
            "Current wallpaper query must return existing absolute images under current display IDs");
      }
    }
  } catch (const std::bad_variant_access&) {
    throw std::runtime_error(
        "Current wallpaper query must return a JSON object of display IDs to image paths");
  }
  return result;
}

Json dispatch_custom(int argc, char** argv, const custom_wallpaper::Configuration& configuration) {
  const std::string operation = argv[1];
  if (operation == "probe" && argc == 2) return custom_capabilities(configuration);
  if (operation == "listDisplays" && argc == 2) return list_displays(true);
  if (operation == "currentLockScreenWallpaper" && argc == 2) return nullptr;
  if (operation == "currentDesktopWallpapers" && argc == 2) {
    return custom_current_images(configuration);
  }
  if (operation == "currentDesktopState" && argc == 2) {
    Json state = json_map(), displays = json_list();
    const auto images = custom_current_images(configuration);
    for (const auto& image : images.object()) {
      Json display = json_map();
      display["id"] = image.first;
      display["imagePath"] = image.second;
      display["options"] = json_map();
      displays.append(display);
    }
    state["schemaVersion"] = int64_t{1};
    state["adapter"] = "linux-command";
    state["restoration"] = "image_only";
    state["scope"] = configuration.per_display ? "per_display" : "all";
    state["displays"] = displays;
    state["sharedOptions"] = json_map();
    return state;
  }
  if (operation == "restoreDesktopState") {
    throw std::runtime_error(
        "Custom commands cannot restore exact native appearance; only queried images can be restored.");
  }
  if (operation == "setLockScreen") {
    throw std::runtime_error("Custom wallpaper commands do not expose an independent lock-screen API.");
  }
  if (operation != "setDesktop" || argc != 5) {
    throw std::runtime_error("Unsupported custom wallpaper operation or arguments");
  }
  const auto capabilities = custom_capabilities(configuration);
  if (!capabilities.at("desktop").boolean()) {
    throw std::runtime_error(capabilities.at("limitation").string());
  }
  const std::string image = argv[2], placement = argv[3], display = argv[4];
  if (!g_path_is_absolute(image.c_str()) || !g_file_test(image.c_str(), G_FILE_TEST_IS_REGULAR)) {
    throw std::runtime_error("Wallpaper path must be an existing absolute image file");
  }
  if (std::find(configuration.placements.begin(), configuration.placements.end(), placement) ==
      configuration.placements.end()) {
    throw std::runtime_error("The custom command does not support this placement");
  }
  std::vector<std::string> targets;
  if (configuration.per_display) {
    const auto monitors = list_displays(true);
    for (const auto& monitor : monitors.array()) {
      const auto& id = monitor.at("id").string();
      if (display.empty() || display == "all" || display == id) targets.push_back(id);
    }
    if (targets.empty()) throw std::runtime_error("The selected display is unavailable");
  } else {
    if (!display.empty() && display != "all") {
      throw std::runtime_error("This custom command sets all displays together");
    }
    targets.push_back("");
  }
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(configuration.command.timeout_seconds);
  for (const auto& target : targets) {
    custom_wallpaper::run(configuration.command,
                          {{"image", image}, {"placement", placement}, {"display", target}},
                          deadline);
  }
  return nullptr;
}

Json image_only_snapshot(const std::string& adapter) {
  std::string error;
  const auto images = linux_driver::current_desktop_wallpapers(&error);
  if (!error.empty()) throw std::runtime_error(error);
  Json state = json_map(), displays = json_list();
  if (images.is_object()) {
    for (const auto& image : images.object()) {
      Json display = json_map();
      display["id"] = image.first;
      display["imagePath"] = image.second;
      display["options"] = json_map();
      displays.append(display);
    }
  }
  state["schemaVersion"] = int64_t{1};
  state["adapter"] = adapter;
  state["restoration"] = "image_only";
  state["scope"] = "per_display";
  state["displays"] = displays;
  state["sharedOptions"] = json_map();
  return state;
}

Json dispatch(int argc, char** argv) {
  if (argc < 2) throw std::runtime_error("Expected a driver operation");
  if (const auto configuration = custom_wallpaper::load()) {
    return dispatch_custom(argc, argv, *configuration);
  }
  const std::string operation = argv[1];
  if (operation == "probe") return linux_driver::platform_capabilities();
  if (operation == "listDisplays") return list_displays();
  if (operation == "currentDesktopState" && argc == 2) {
    const auto adapter = linux_driver::detect_linux_adapter();
    if (linux_driver::supports_exact_snapshot(adapter)) {
      try {
        return desktop_snapshot::capture(adapter);
      } catch (const std::exception&) {
        return image_only_snapshot(adapter);
      }
    }
    return image_only_snapshot(adapter);
  }
  if (operation == "restoreDesktopState" && argc == 3) {
    return desktop_snapshot::restore(linux_driver::detect_linux_adapter(),
                                     read_snapshot_file(std::filesystem::path(argv[2])));
  }
  std::string error;
  if (operation == "currentDesktopWallpapers") {
    Json value = linux_driver::current_desktop_wallpapers(&error);
    if (!error.empty()) throw std::runtime_error(error);
    return value;
  }
  if (operation == "currentLockScreenWallpaper") {
    const std::string value = linux_driver::current_lock_screen_wallpaper(&error);
    if (!error.empty()) throw std::runtime_error(error);
    return value.empty() ? Json(nullptr) : Json(value);
  }
  if ((operation != "setDesktop" || argc != 5) &&
      (operation != "setLockScreen" || argc != 3)) {
    throw std::runtime_error("Unsupported driver operation or arguments");
  }
  if (!g_file_test(argv[2], G_FILE_TEST_IS_REGULAR)) {
    throw std::runtime_error("Wallpaper image does not exist");
  }
  const bool result = operation == "setDesktop"
                          ? linux_driver::set_linux_wallpaper(argv[2], argv[3], argv[4], &error)
                          : linux_driver::set_linux_lock_screen(argv[2], &error);
  if (!result) throw std::runtime_error(error);
  return nullptr;
}

}  // namespace

int main(int argc, char** argv) {
  gtk_init_check(nullptr, nullptr);
  try {
    std::cout << dispatch(argc, argv).encode() << '\n';
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
