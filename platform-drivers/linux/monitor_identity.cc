#include "monitor_identity.h"

#include <gdk/gdkx.h>
#include <gdk/gdkwayland.h>
#include <X11/extensions/Xrandr.h>
#include <wayland-client.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <regex>
#include <sstream>

#include "../common/json_parser.h"
#include "driver_common.h"
#include "xdg-output-client-protocol.h"

namespace {
struct OutputNames {
  zxdg_output_manager_v1* manager = nullptr;
};

void registry_global(void* data, wl_registry* registry, uint32_t name,
                     const char* interface, uint32_t version) {
  auto* names = static_cast<OutputNames*>(data);
  if (std::strcmp(interface, zxdg_output_manager_v1_interface.name) == 0 && version >= 2) {
    names->manager = static_cast<zxdg_output_manager_v1*>(wl_registry_bind(
        registry, name, &zxdg_output_manager_v1_interface, 2));
  }
}
void registry_remove(void*, wl_registry*, uint32_t) {}
void logical_position(void*, zxdg_output_v1*, int32_t, int32_t) {}
void logical_size(void*, zxdg_output_v1*, int32_t, int32_t) {}
void output_done(void*, zxdg_output_v1*) {}
void output_name(void* data, zxdg_output_v1*, const char* name) {
  *static_cast<std::string*>(data) = name;
}
void output_description(void*, zxdg_output_v1*, const char*) {}

void wayland_connectors(GdkDisplay* display, std::vector<std::string>* names) {
  wl_display* connection = gdk_wayland_display_get_wl_display(display);
  if (connection == nullptr) return;
  wl_event_queue* queue = wl_display_create_queue(connection);
  wl_registry* registry = wl_display_get_registry(connection);
  wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(registry), queue);
  OutputNames globals;
  static const wl_registry_listener registry_listener = {registry_global, registry_remove};
  wl_registry_add_listener(registry, &registry_listener, &globals);
  if (wl_display_roundtrip_queue(connection, queue) >= 0 && globals.manager != nullptr) {
    static const zxdg_output_v1_listener listener = {
        logical_position, logical_size, output_done, output_name, output_description};
    std::vector<zxdg_output_v1*> outputs;
    for (size_t index = 0; index < names->size(); ++index) {
      wl_output* output = gdk_wayland_monitor_get_wl_output(
          gdk_display_get_monitor(display, static_cast<gint>(index)));
      if (output == nullptr) continue;
      auto* extended = zxdg_output_manager_v1_get_xdg_output(globals.manager, output);
      zxdg_output_v1_add_listener(extended, &listener, &(*names)[index]);
      outputs.push_back(extended);
    }
    wl_display_roundtrip_queue(connection, queue);
    for (auto* output : outputs) zxdg_output_v1_destroy(output);
  }
  if (globals.manager != nullptr) zxdg_output_manager_v1_destroy(globals.manager);
  wl_registry_destroy(registry);
  wl_event_queue_destroy(queue);
}

double json_number(const Json& node, const char* key, double fallback) {
  const auto& obj = node.object();
  auto it = obj.find(key);
  if (it == obj.end() || !it->second.is_number()) return fallback;
  return it->second.number();
}

int json_int_or(const Json& node, const char* key, int fallback) {
  return static_cast<int>(std::lround(json_number(node, key, static_cast<double>(fallback))));
}

std::string json_string_or(const Json& node, const char* key, const std::string& fallback = "") {
  const auto& obj = node.object();
  auto it = obj.find(key);
  if (it == obj.end() || !it->second.is_string()) return fallback;
  return it->second.string();
}

bool json_bool_or(const Json& node, const char* key, bool fallback) {
  const auto& obj = node.object();
  auto it = obj.find(key);
  if (it == obj.end() || !it->second.is_bool()) return fallback;
  return it->second.boolean();
}

std::vector<ResolvedMonitor> query_hyprctl_monitors() {
  if (!linux_driver::command_exists("hyprctl")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"hyprctl", "monitors", "-j"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  try {
    const auto parsed = JsonParser(raw).parse();
    for (size_t i = 0; i < parsed.array().size(); ++i) {
      const auto& entry = parsed.array()[i];
      if (json_bool_or(entry, "disabled", false)) continue;
      ResolvedMonitor m;
      m.id = json_string_or(entry, "name");
      if (m.id.empty()) continue;
      const std::string desc = json_string_or(entry, "description");
      const std::string model = json_string_or(entry, "model");
      m.name = !model.empty() ? model : (!desc.empty() ? desc : m.id);
      m.width = json_int_or(entry, "width", 0);
      m.height = json_int_or(entry, "height", 0);
      m.scale = std::max(0.5, json_number(entry, "scale", 1.0));
      m.is_primary = json_bool_or(entry, "focused", i == 0);
      out.push_back(std::move(m));
    }
  } catch (...) {
    return {};
  }
  return out;
}

std::vector<ResolvedMonitor> query_sway_ipc_monitors(const char* cmd) {
  if (!linux_driver::command_exists(cmd)) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({cmd, "-t", "get_outputs", "-r"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  try {
    const auto parsed = JsonParser(raw).parse();
    for (size_t i = 0; i < parsed.array().size(); ++i) {
      const auto& entry = parsed.array()[i];
      if (!json_bool_or(entry, "active", true)) continue;
      ResolvedMonitor m;
      m.id = json_string_or(entry, "name");
      if (m.id.empty()) continue;
      const std::string model = json_string_or(entry, "model");
      m.name = model.empty() ? m.id : model;
      m.scale = std::max(0.5, json_number(entry, "scale", 1.0));
      const auto& obj = entry.object();
      auto mode_it = obj.find("current_mode");
      if (mode_it != obj.end() && mode_it->second.is_object()) {
        m.width = json_int_or(mode_it->second, "width", 0);
        m.height = json_int_or(mode_it->second, "height", 0);
      }
      if (m.width <= 0 || m.height <= 0) {
        auto rect_it = obj.find("rect");
        if (rect_it != obj.end() && rect_it->second.is_object()) {
          m.width = static_cast<int>(std::lround(json_number(rect_it->second, "width", 0) * m.scale));
          m.height = static_cast<int>(std::lround(json_number(rect_it->second, "height", 0) * m.scale));
        }
      }
      m.is_primary = json_bool_or(entry, "primary", i == 0);
      out.push_back(std::move(m));
    }
  } catch (...) {
    return {};
  }
  return out;
}

std::vector<ResolvedMonitor> query_niri_monitors() {
  if (!linux_driver::command_exists("niri")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"niri", "msg", "-j", "outputs"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  try {
    const auto parsed = JsonParser(raw).parse();
    size_t idx = 0;
    for (const auto& kv : parsed.object()) {
      const auto& entry = kv.second;
      if (!entry.is_object()) continue;
      ResolvedMonitor m;
      m.id = json_string_or(entry, "name", kv.first);
      if (m.id.empty()) continue;
      const std::string model = json_string_or(entry, "model");
      m.name = model.empty() ? m.id : model;
      const auto& obj = entry.object();
      auto logical_it = obj.find("logical");
      if (logical_it != obj.end() && logical_it->second.is_null()) continue;
      if (logical_it != obj.end() && logical_it->second.is_object()) {
        m.scale = std::max(0.5, json_number(logical_it->second, "scale", 1.0));
        m.width = static_cast<int>(std::lround(json_number(logical_it->second, "width", 0) * m.scale));
        m.height = static_cast<int>(std::lround(json_number(logical_it->second, "height", 0) * m.scale));
      }
      if (m.width <= 0 || m.height <= 0) {
        auto modes_it = obj.find("modes");
        auto cur_it = obj.find("current_mode");
        if (modes_it != obj.end() && modes_it->second.is_array() &&
            cur_it != obj.end() && cur_it->second.is_number()) {
          const int mode_idx = static_cast<int>(cur_it->second.number());
          if (mode_idx >= 0 && static_cast<size_t>(mode_idx) < modes_it->second.array().size()) {
            const auto& mode = modes_it->second.array()[static_cast<size_t>(mode_idx)];
            m.width = json_int_or(mode, "width", 0);
            m.height = json_int_or(mode, "height", 0);
          }
        }
      }
      m.is_primary = (idx++ == 0);
      out.push_back(std::move(m));
    }
  } catch (...) {
    return {};
  }
  return out;
}

std::vector<ResolvedMonitor> query_wlr_randr_monitors() {
  if (!linux_driver::command_exists("wlr-randr")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"wlr-randr", "--json"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  try {
    const auto parsed = JsonParser(raw).parse();
    for (size_t i = 0; i < parsed.array().size(); ++i) {
      const auto& entry = parsed.array()[i];
      if (!json_bool_or(entry, "enabled", true)) continue;
      ResolvedMonitor m;
      m.id = json_string_or(entry, "name");
      if (m.id.empty()) continue;
      const std::string model = json_string_or(entry, "model");
      const std::string desc = json_string_or(entry, "description");
      m.name = !model.empty() ? model : (!desc.empty() ? desc : m.id);
      m.scale = std::max(0.5, json_number(entry, "scale", 1.0));
      const auto& obj = entry.object();
      auto modes_it = obj.find("modes");
      if (modes_it != obj.end() && modes_it->second.is_array()) {
        for (const auto& mode : modes_it->second.array()) {
          if (json_bool_or(mode, "current", false)) {
            m.width = json_int_or(mode, "width", 0);
            m.height = json_int_or(mode, "height", 0);
            break;
          }
        }
      }
      m.is_primary = (out.empty());
      out.push_back(std::move(m));
    }
  } catch (...) {
    return {};
  }
  return out;
}

std::vector<ResolvedMonitor> query_kscreen_doctor_monitors() {
  if (!linux_driver::command_exists("kscreen-doctor")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"kscreen-doctor", "-j"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  try {
    const auto parsed = JsonParser(raw).parse();
    const auto& outputs = parsed.at("outputs").array();
    for (const auto& entry : outputs) {
      if (!json_bool_or(entry, "enabled", false)) continue;
      ResolvedMonitor m;
      m.id = json_string_or(entry, "name");
      if (m.id.empty()) continue;
      m.name = m.id;
      m.scale = std::max(0.5, json_number(entry, "scale", 1.0));
      const auto& obj = entry.object();
      auto size_it = obj.find("size");
      if (size_it != obj.end() && size_it->second.is_object()) {
        m.width = json_int_or(size_it->second, "width", 0);
        m.height = json_int_or(size_it->second, "height", 0);
      }
      m.is_primary = json_int_or(entry, "priority", 0) == 1;
      out.push_back(std::move(m));
    }
    if (!out.empty() &&
        std::none_of(out.begin(), out.end(), [](const ResolvedMonitor& m) { return m.is_primary; })) {
      out.front().is_primary = true;
    }
  } catch (...) {
    return {};
  }
  return out;
}

std::vector<ResolvedMonitor> query_gnome_randr_monitors() {
  if (!linux_driver::command_exists("gnome-randr")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"gnome-randr"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  std::istringstream lines(raw);
  std::string line;
  const std::regex header_re(R"(^([A-Za-z0-9._-]+)\s+\S+)");
  const std::regex mode_re(R"((\d+)x(\d+)@\S+.*\*current)");
  ResolvedMonitor current;
  bool active = false;
  auto flush = [&]() {
    if (active && !current.id.empty()) {
      if (current.name.empty()) current.name = current.id;
      current.is_primary = out.empty();
      out.push_back(current);
    }
    current = {};
    active = false;
  };
  while (std::getline(lines, line)) {
    if (!line.empty() && !g_ascii_isspace(line.front())) {
      flush();
      std::smatch m;
      if (std::regex_search(line, m, header_re)) {
        const std::string id = m[1].str();
        if (id != "supports-mirroring:" && id != "layout-mode:" && id != "logical") {
          current.id = id;
          active = true;
        }
      }
    } else if (active) {
      std::smatch m;
      if (std::regex_search(line, m, mode_re)) {
        try {
          current.width = std::stoi(m[1].str());
          current.height = std::stoi(m[2].str());
        } catch (...) {}
      }
    }
  }
  flush();
  return out;
}

std::vector<ResolvedMonitor> query_xrandr_monitors() {
  if (linux_driver::is_wayland_session() || !linux_driver::is_x11_session()) return {};
  if (!linux_driver::command_exists("xrandr")) return {};
  std::string raw, err;
  if (!linux_driver::capture_command({"xrandr", "--query"}, &raw, &err)) return {};
  std::vector<ResolvedMonitor> out;
  std::istringstream lines(raw);
  std::string line;
  const std::regex conn_re(R"(^(\S+)\s+connected\s+(primary\s+)?(\d+)x(\d+)\+(-?\d+)\+(-?\d+))");
  while (std::getline(lines, line)) {
    std::smatch m;
    if (!std::regex_search(line, m, conn_re)) continue;
    ResolvedMonitor mon;
    mon.id = m[1].str();
    mon.name = mon.id;
    mon.is_primary = m[2].matched;
    try {
      mon.width = std::stoi(m[3].str());
      mon.height = std::stoi(m[4].str());
    } catch (...) {
      continue;
    }
    mon.scale = 1.0;
    out.push_back(std::move(mon));
  }
  if (!out.empty() &&
      std::none_of(out.begin(), out.end(), [](const ResolvedMonitor& m) { return m.is_primary; })) {
    out.front().is_primary = true;
  }
  return out;
}

}  // namespace

std::vector<std::string> monitor_connectors(GdkDisplay* display) {
  if (display == nullptr) return {};
  std::vector<std::string> names(gdk_display_get_n_monitors(display));
  if (GDK_IS_WAYLAND_DISPLAY(display)) {
    wayland_connectors(display, &names);
  } else if (GDK_IS_X11_DISPLAY(display)) {
    // Under Wayland, an X11 GDK display sees synthetic XWAYLAND* outputs rather
    // than real compositor connector names; leave empty so callers fall through
    // to native compositor IPC (hyprctl, swaymsg, niri, wlr-randr, kscreen-doctor).
    if (linux_driver::is_wayland_session()) return {};
    Display* connection = gdk_x11_display_get_xdisplay(display);
    XRRScreenResources* resources = XRRGetScreenResourcesCurrent(
        connection, gdk_x11_window_get_xid(gdk_get_default_root_window()));
    if (resources != nullptr) {
      for (size_t index = 0; index < names.size(); ++index) {
        const RROutput output = gdk_x11_monitor_get_output(
            gdk_display_get_monitor(display, static_cast<gint>(index)));
        XRROutputInfo* info = XRRGetOutputInfo(connection, resources, output);
        if (info != nullptr) {
          std::string connector(info->name, info->nameLen);
          XRRFreeOutputInfo(info);
          if (connector.rfind("XWAYLAND", 0) != 0) {
            names[index] = std::move(connector);
          }
        }
      }
      XRRFreeScreenResources(resources);
    }
  }
  return names;
}

std::vector<ResolvedMonitor> query_compositor_monitors() {
  const auto tokens = linux_driver::desktop_tokens();
  bool tried_hypr = false;
  bool tried_sway = false;
  bool tried_scroll = false;
  bool tried_niri = false;
  bool tried_kde = false;
  if (!linux_driver::env_or_empty("HYPRLAND_INSTANCE_SIGNATURE").empty() ||
      linux_driver::has_desktop_token(tokens, "hyprland")) {
    tried_hypr = true;
    if (auto mons = query_hyprctl_monitors(); !mons.empty()) return mons;
  }
  if (!linux_driver::env_or_empty("SWAYSOCK").empty() ||
      linux_driver::has_desktop_token(tokens, "sway")) {
    tried_sway = true;
    if (auto mons = query_sway_ipc_monitors("swaymsg"); !mons.empty()) return mons;
  }
  if (!linux_driver::env_or_empty("SCROLLSOCK").empty() ||
      linux_driver::has_desktop_token(tokens, "scroll")) {
    tried_scroll = true;
    if (auto mons = query_sway_ipc_monitors("scrollmsg"); !mons.empty()) return mons;
  }
  if (!linux_driver::env_or_empty("NIRI_SOCKET").empty() ||
      linux_driver::has_desktop_token(tokens, "niri")) {
    tried_niri = true;
    if (auto mons = query_niri_monitors(); !mons.empty()) return mons;
  }
  if (linux_driver::has_desktop_token(tokens, "kde") ||
      linux_driver::has_desktop_token(tokens, "plasma") ||
      !linux_driver::env_or_empty("KDE_FULL_SESSION").empty()) {
    tried_kde = true;
    if (auto mons = query_kscreen_doctor_monitors(); !mons.empty()) return mons;
  }
  if (linux_driver::is_wayland_session()) {
    if (auto mons = query_wlr_randr_monitors(); !mons.empty()) return mons;
    if (!tried_hypr) {
      if (auto mons = query_hyprctl_monitors(); !mons.empty()) return mons;
    }
    if (!tried_sway) {
      if (auto mons = query_sway_ipc_monitors("swaymsg"); !mons.empty()) return mons;
    }
    if (!tried_scroll) {
      if (auto mons = query_sway_ipc_monitors("scrollmsg"); !mons.empty()) return mons;
    }
    if (!tried_niri) {
      if (auto mons = query_niri_monitors(); !mons.empty()) return mons;
    }
    if (!tried_kde) {
      if (auto mons = query_kscreen_doctor_monitors(); !mons.empty()) return mons;
    }
    if (auto mons = query_gnome_randr_monitors(); !mons.empty()) return mons;
  }
  return query_xrandr_monitors();
}

std::vector<std::string> resolve_monitor_connector_ids(GdkDisplay* display) {
  auto connectors = monitor_connectors(display);
  const bool complete = !connectors.empty() &&
      std::all_of(connectors.begin(), connectors.end(),
                  [](const std::string& id) { return !id.empty() && id != "all"; });
  if (complete) return connectors;
  const auto compositor = query_compositor_monitors();
  if (!compositor.empty()) {
    std::vector<std::string> ids;
    ids.reserve(compositor.size());
    for (const auto& mon : compositor) {
      if (!mon.id.empty() && mon.id != "all") ids.push_back(mon.id);
    }
    if (!ids.empty()) return ids;
  }
  return connectors;
}
