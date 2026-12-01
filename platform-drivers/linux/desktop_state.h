#ifndef STILL_LINUX_DESKTOP_STATE_H_
#define STILL_LINUX_DESKTOP_STATE_H_

#include <gio/gio.h>
#include <algorithm>
#include <filesystem>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>
#include "../common/json_parser.h"
#include "backend_detection.h"
#include "de_backends.h"
#include "de_extra_backends.h"
#include "driver_common.h"
#include "wayland_backends.h"

namespace desktop_snapshot {
using Variant = std::unique_ptr<GVariant, decltype(&g_variant_unref)>;
using Settings = std::unique_ptr<GSettings, decltype(&g_object_unref)>;
using Schema = std::unique_ptr<GSettingsSchema, decltype(&g_settings_schema_unref)>;

inline std::string gsettings_schema_name(const std::string& adapter) {
  if (linux_driver::is_gsettings_gnome_family(adapter)) return "org.gnome.desktop.background";
  if (adapter == "linux-cinnamon") return "org.cinnamon.desktop.background";
  if (linux_driver::is_gsettings_mate_family(adapter)) return "org.mate.background";
  return "";
}

inline bool uses_plain_path_key(const std::string& adapter) {
  return linux_driver::is_gsettings_mate_family(adapter);
}

inline Schema schema_for(const std::string& adapter) {
  const std::string name = gsettings_schema_name(adapter);
  if (name.empty()) throw std::runtime_error("This backend cannot capture exact native appearance");
  auto* source = g_settings_schema_source_get_default();
  auto* schema = source == nullptr ? nullptr : g_settings_schema_source_lookup(source, name.c_str(), true);
  if (schema == nullptr) throw std::runtime_error("Desktop background schema is unavailable");
  return Schema(schema, g_settings_schema_unref);
}

inline std::vector<std::string> keys_for(GSettingsSchema* schema, bool plain_path) {
  std::vector<std::string> keys;
  const char* image_key = plain_path ? "picture-filename" : "picture-uri";
  for (const auto* name : {image_key, "picture-uri-dark", "picture-options",
                           "primary-color", "secondary-color", "color-shading-type"}) {
    if (g_settings_schema_has_key(schema, name)) keys.emplace_back(name);
  }
  if (std::find(keys.begin(), keys.end(), image_key) == keys.end() ||
      std::find(keys.begin(), keys.end(), "picture-options") == keys.end()) {
    throw std::runtime_error("Desktop background schema lacks required keys");
  }
  return keys;
}

inline std::string print_variant(GVariant* value) {
  g_autofree gchar* text = g_variant_print(value, true);
  return text;
}

inline void validate_local_image(const std::string& path_or_uri, bool plain_path) {
  if (path_or_uri.empty()) return;
  std::string path = path_or_uri;
  if (!plain_path) {
    g_autofree gchar* host = nullptr;
    g_autofree gchar* resolved = g_filename_from_uri(path_or_uri.c_str(), &host, nullptr);
    if (resolved == nullptr ||
        (host != nullptr && *host != '\0' && std::string(host) != "localhost")) {
      throw std::runtime_error("Snapshot wallpaper is not an available local file");
    }
    path = resolved;
  }
  if (!g_path_is_absolute(path.c_str()) || !g_file_test(path.c_str(), G_FILE_TEST_IS_REGULAR)) {
    throw std::runtime_error("Snapshot wallpaper is not an available local file");
  }
}

inline Json capture_gsettings(const std::string& adapter) {
  const bool plain_path = uses_plain_path_key(adapter);
  const char* image_key = plain_path ? "picture-filename" : "picture-uri";
  const auto schema = schema_for(adapter);
  const Settings settings(g_settings_new_full(schema.get(), nullptr, nullptr), g_object_unref);
  Json state = json_map(), shared = json_map(), values = json_map(), displays = json_list();
  for (const auto& key : keys_for(schema.get(), plain_path)) {
    const Variant value(g_settings_get_value(settings.get(), key.c_str()), g_variant_unref);
    const Variant user(g_settings_get_user_value(settings.get(), key.c_str()), g_variant_unref);
    Json option = json_map();
    option["type"] = g_variant_get_type_string(value.get());
    option["value"] = print_variant(value.get());
    option["userValue"] = user == nullptr ? Json(nullptr) : Json(print_variant(user.get()));
    values[key] = option;
  }
  shared["schema"] = gsettings_schema_name(adapter);
  shared["values"] = values;
  g_autofree gchar* raw_img = g_settings_get_string(settings.get(), image_key);
  std::string path;
  if (raw_img != nullptr) {
    if (plain_path) {
      path = raw_img;
    } else {
      g_autofree gchar* resolved = g_filename_from_uri(raw_img, nullptr, nullptr);
      path = resolved == nullptr ? "" : resolved;
    }
  }
  Json display = json_map();
  display["id"] = "all";
  display["imagePath"] = path;
  display["options"] = json_map();
  displays.append(display);
  state["schemaVersion"] = int64_t{1};
  state["adapter"] = adapter;
  state["restoration"] = "exact";
  state["scope"] = "all";
  state["displays"] = displays;
  state["sharedOptions"] = shared;
  return state;
}

inline Variant parse_gvariant(const Json& raw, GSettingsSchemaKey* key) {
  const auto& text = raw.string();
  if (text.find('\0') != std::string::npos) throw std::runtime_error("Invalid snapshot native value");
  g_autoptr(GError) error = nullptr;
  auto* parsed = g_variant_parse(g_settings_schema_key_get_value_type(key),
                                 text.c_str(), text.c_str() + text.size(), nullptr, &error);
  if (parsed == nullptr) throw std::runtime_error("Snapshot native value has an invalid type");
  Variant value(g_variant_ref_sink(parsed), g_variant_unref);
  if (!g_settings_schema_key_range_check(key, value.get())) {
    throw std::runtime_error("Snapshot native value is outside the schema range");
  }
  return value;
}

inline Json restore_gsettings(const std::string& adapter, const Json& state) {
  const bool plain_path = uses_plain_path_key(adapter);
  const std::string image_key = plain_path ? "picture-filename" : "picture-uri";
  if (state.object().size() != 6 || state.at("schemaVersion").integer() != 1 ||
      state.at("adapter").string() != adapter || state.at("restoration").string() != "exact" ||
      state.at("scope").string() != "all") {
    throw std::runtime_error("Unsupported desktop snapshot");
  }
  const auto& displays = state.at("displays").array();
  if (displays.size() != 1 || displays.front().object().size() != 3 ||
      displays.front().at("id").string() != "all" ||
      !displays.front().at("options").object().empty()) {
    throw std::runtime_error("Invalid global desktop scope");
  }
  const auto schema = schema_for(adapter);
  const Settings settings(g_settings_new_full(schema.get(), nullptr, nullptr), g_object_unref);
  const auto keys = keys_for(schema.get(), plain_path);
  const auto& shared = state.at("sharedOptions");
  const auto& values = shared.at("values").object();
  if (shared.object().size() != 2 || shared.at("schema").string() != gsettings_schema_name(adapter) ||
      values.size() != keys.size()) {
    throw std::runtime_error("Snapshot desktop schema does not match this session");
  }
  struct Change { std::string key; Variant effective; Variant user; };
  std::vector<Change> changes;
  for (const auto& key : keys) {
    const auto& option = values.at(key);
    if (option.object().size() != 3) throw std::runtime_error("Unknown native snapshot field");
    g_autoptr(GSettingsSchemaKey) definition = g_settings_schema_get_key(schema.get(), key.c_str());
    if (option.at("type").string() !=
        g_variant_type_peek_string(g_settings_schema_key_get_value_type(definition))) {
      throw std::runtime_error("Snapshot native type does not match this session");
    }
    auto effective = parse_gvariant(option.at("value"), definition);
    Variant user(nullptr, g_variant_unref);
    if (!option.at("userValue").is_null()) {
      user = parse_gvariant(option.at("userValue"), definition);
      if (!g_variant_equal(user.get(), effective.get())) {
        throw std::runtime_error("Inconsistent snapshot user value");
      }
    } else {
      const Variant current_default(g_settings_get_default_value(settings.get(), key.c_str()),
                                    g_variant_unref);
      if (current_default == nullptr || !g_variant_equal(current_default.get(), effective.get())) {
        throw std::runtime_error("Desktop defaults changed since the snapshot");
      }
    }
    if (key == image_key || key == "picture-uri-dark") {
      if (!g_variant_is_of_type(effective.get(), G_VARIANT_TYPE_STRING)) {
        throw std::runtime_error("Wallpaper value must be a string");
      }
      const std::string raw = g_variant_get_string(effective.get(), nullptr);
      validate_local_image(raw, plain_path);
      if (key == image_key) {
        std::string expected_path = raw;
        if (!plain_path) {
          g_autofree gchar* resolved = g_filename_from_uri(raw.c_str(), nullptr, nullptr);
          expected_path = resolved == nullptr ? "" : resolved;
        }
        if (displays.front().at("imagePath").string() != expected_path) {
          throw std::runtime_error("Snapshot image and native URI are inconsistent");
        }
      }
    }
    if (!g_settings_is_writable(settings.get(), key.c_str())) {
      throw std::runtime_error("A desktop appearance key is read-only");
    }
    changes.push_back({key, std::move(effective), std::move(user)});
  }
  g_settings_delay(settings.get());
  for (const auto& change : changes) {
    if (change.user == nullptr) {
      g_settings_reset(settings.get(), change.key.c_str());
    } else if (!g_settings_set_value(settings.get(), change.key.c_str(), change.user.get())) {
      g_settings_revert(settings.get());
      throw std::runtime_error("Could not prepare desktop restore");
    }
  }
  g_settings_apply(settings.get());
  g_settings_sync();
  if (capture_gsettings(adapter).encode() != state.encode()) {
    throw std::runtime_error("Restored desktop appearance did not match the snapshot");
  }
  return nullptr;
}

// ---------------- Xfce exact snapshot & restore ----------------

inline bool is_safe_xfce_property(const std::string& prop) {
  if (prop.rfind("/backdrop/screen", 0) != 0 || prop.size() > 256 ||
      prop.find("..") != std::string::npos) {
    return false;
  }
  for (unsigned char ch : prop) {
    if (ch < 0x20 || ch == 0x7f) return false;
  }
  return true;
}

inline Json capture_xfce() {
  std::string err;
  const auto props = linux_driver::enumerate_xfce_image_properties(&err);
  if (!err.empty()) throw std::runtime_error(err);
  if (props.empty()) throw std::runtime_error("No Xfce desktop properties available");
  Json prop_map = json_map(), displays = json_list();
  std::map<std::string, std::string> mon_images;
  for (const auto& item : props) {
    std::string raw, perr;
    if (!linux_driver::capture_command(
            {"xfconf-query", "-c", "xfce4-desktop", "-p", item.property}, &raw, &perr)) {
      continue;
    }
    const std::string img = linux_driver::file_path_from_uri_or_quoted(raw);
    Json entry = json_map();
    entry["type"] = "string";
    entry["value"] = img;
    prop_map[item.property] = entry;
    if (mon_images.count(item.monitor) == 0 || item.workspace == "workspace0") {
      mon_images[item.monitor] = img;
    }
    const std::string style_prop = linux_driver::xfce_style_property_for(item.property);
    std::string style_raw;
    if (!style_prop.empty() &&
        linux_driver::capture_command(
            {"xfconf-query", "-c", "xfce4-desktop", "-p", style_prop}, &style_raw, &perr)) {
      Json style_entry = json_map();
      style_entry["type"] = "int";
      style_entry["value"] = linux_driver::trim(style_raw);
      prop_map[style_prop] = style_entry;
    }
  }
  for (const auto& mon : mon_images) {
    Json disp = json_map();
    disp["id"] = (mon_images.size() == 1 && mon.first == "0") ? "all" : mon.first;
    disp["imagePath"] = mon.second;
    disp["options"] = json_map();
    displays.append(disp);
  }
  Json state = json_map(), shared = json_map();
  shared["properties"] = prop_map;
  state["schemaVersion"] = int64_t{1};
  state["adapter"] = "linux-xfce";
  state["restoration"] = "exact";
  state["scope"] = "per_display";
  state["displays"] = displays;
  state["sharedOptions"] = shared;
  return state;
}

inline Json restore_xfce(const Json& state) {
  if (state.at("schemaVersion").integer() != 1 || state.at("adapter").string() != "linux-xfce" ||
      state.at("restoration").string() != "exact") {
    throw std::runtime_error("Unsupported Xfce desktop snapshot");
  }
  const auto& props = state.at("sharedOptions").at("properties").object();
  if (props.empty()) throw std::runtime_error("Empty Xfce snapshot");
  for (const auto& entry : props) {
    if (!is_safe_xfce_property(entry.first)) throw std::runtime_error("Invalid Xfce property path");
    const std::string& type = entry.second.at("type").string();
    const std::string& value = entry.second.at("value").string();
    if (type != "string" && type != "int") throw std::runtime_error("Invalid Xfce property type");
    if (type == "string") validate_local_image(value, true);
  }
  std::string err;
  for (const auto& entry : props) {
    if (!linux_driver::run_command(
            {"xfconf-query", "-c", "xfce4-desktop", "-p", entry.first, "-n",
             "-t", entry.second.at("type").string(), "-s",
             entry.second.at("value").string()},
            &err)) {
      throw std::runtime_error("Failed to restore Xfce property: " + err);
    }
  }
  return nullptr;
}

// ---------------- COSMIC & wpaperd exact snapshot & restore ----------------

inline Json capture_cosmic() {
  const auto dir = linux_driver::cosmic_config_dir();
  if (dir.empty()) throw std::runtime_error("COSMIC config directory unavailable");
  Json files = json_map();
  for (const char* name : {"same-on-all", "all", "backgrounds"}) {
    std::string content;
    if (linux_driver::read_small_file(dir / name, &content)) files[name] = content;
  }
  std::error_code ec;
  for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
    const std::string name = entry.path().filename().string();
    if (name.rfind("output.", 0) == 0) {
      std::string content;
      if (linux_driver::read_small_file(entry.path(), &content)) files[name] = content;
    }
  }
  const auto queried = linux_driver::query_cosmic_wallpapers();
  Json displays = json_list();
  for (const auto& kv : queried.object()) {
    Json disp = json_map();
    disp["id"] = kv.first;
    disp["imagePath"] = kv.second;
    disp["options"] = json_map();
    displays.append(disp);
  }
  if (displays.array().empty()) {
    Json disp = json_map();
    disp["id"] = "all";
    disp["imagePath"] = "";
    disp["options"] = json_map();
    displays.append(disp);
  }
  Json state = json_map(), shared = json_map();
  shared["files"] = files;
  shared["context"] = dir.parent_path().filename().string();
  state["schemaVersion"] = int64_t{1};
  state["adapter"] = "linux-cosmic";
  state["restoration"] = "exact";
  state["scope"] = (displays.array().size() == 1 && displays.array().front().at("id").string() == "all")
                       ? "all"
                       : "per_display";
  state["displays"] = displays;
  state["sharedOptions"] = shared;
  return state;
}

inline Json restore_cosmic(const Json& state) {
  if (state.at("schemaVersion").integer() != 1 || state.at("adapter").string() != "linux-cosmic" ||
      state.at("restoration").string() != "exact") {
    throw std::runtime_error("Unsupported COSMIC desktop snapshot");
  }
  const auto dir = linux_driver::cosmic_config_dir();
  if (dir.empty()) throw std::runtime_error("COSMIC config directory unavailable");
  const auto& shared = state.at("sharedOptions").object();
  const auto context = shared.find("context");
  if ((context == shared.end() &&
       dir.parent_path().filename() != "com.system76.CosmicBackground") ||
      (context != shared.end() &&
       context->second.string() != dir.parent_path().filename().string())) {
    throw std::runtime_error("The active COSMIC theme context changed since capture");
  }
  const auto& files = state.at("sharedOptions").at("files").object();
  for (const auto& entry : files) {
    const std::string& name = entry.first;
    const bool valid = name == "same-on-all" || name == "all" || name == "backgrounds" ||
                       (name.rfind("output.", 0) == 0 && name.size() > 7 &&
                        name.find('/') == std::string::npos && name.find("..") == std::string::npos);
    if (!valid) throw std::runtime_error("Invalid COSMIC snapshot filename");
    if (name == "all" || name.rfind("output.", 0) == 0) {
      const std::string img = linux_driver::parse_cosmic_path(entry.second.string());
      validate_local_image(img, true);
    }
  }
  std::string err;
  // Exact undo includes absence: remove output entries created by the action,
  // rather than leaving a new per-output wallpaper active after restoration.
  std::error_code ec;
  for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
    const auto name = entry.path().filename().string();
    const bool owned = name == "all" || name == "same-on-all" || name == "backgrounds" ||
                       name.rfind("output.", 0) == 0;
    if (owned && files.count(name) == 0) {
      std::filesystem::remove(entry.path(), ec);
      if (ec) throw std::runtime_error("Cannot restore COSMIC file absence: " + ec.message());
    }
  }
  for (const auto& entry : files) {
    if (!linux_driver::atomic_write_file(dir / entry.first, entry.second.string(), &err)) {
      throw std::runtime_error(err);
    }
  }
  return nullptr;
}

inline Json restore_wpaperd(const Json& state) {
  if (state.at("schemaVersion").integer() != 1 || state.at("adapter").string() != "linux-wpaperd" ||
      state.at("restoration").string() != "exact") {
    throw std::runtime_error("Unsupported wpaperd desktop snapshot");
  }
  const auto path = linux_driver::wpaperd_config_path();
  if (path.empty()) throw std::runtime_error("wpaperd config directory unavailable");
  const std::string& toml = state.at("sharedOptions").at("toml").string();
  for (const auto& sec : linux_driver::parse_wpaperd_toml(toml)) {
    const auto it = sec.second.find("path");
    if (it != sec.second.end()) {
      validate_local_image(linux_driver::file_path_from_uri_or_quoted(it->second), true);
    }
  }
  std::string err;
  if (!linux_driver::atomic_write_file(path, toml, &err)) throw std::runtime_error(err);
  if (linux_driver::command_exists("wpaperctl")) {
    linux_driver::run_command({"wpaperctl", "reload"}, nullptr);
  }
  return nullptr;
}

inline Json capture(const std::string& adapter) {
  if (!gsettings_schema_name(adapter).empty()) return capture_gsettings(adapter);
  if (adapter == "linux-xfce") return capture_xfce();
  if (adapter == "linux-cosmic") return capture_cosmic();
  throw std::runtime_error("This backend cannot capture exact native appearance");
}

inline Json restore(const std::string& adapter, const Json& state) {
  if (!gsettings_schema_name(adapter).empty()) return restore_gsettings(adapter, state);
  if (adapter == "linux-xfce") return restore_xfce(state);
  if (adapter == "linux-cosmic") return restore_cosmic(state);
  if (adapter == "linux-wpaperd") return restore_wpaperd(state);
  throw std::runtime_error("This backend cannot restore exact native appearance");
}

}  // namespace desktop_snapshot

#endif  // STILL_LINUX_DESKTOP_STATE_H_
