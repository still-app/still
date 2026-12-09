#include <filesystem>
#include <iostream>
#include <stdexcept>
#include "../cosmic_backend.h"
#include "../desktop_state.h"

void require(bool value, const char* message) {
  if (!value) throw std::runtime_error(message);
}

void executable(const std::filesystem::path& path, const std::string& script) {
  std::string error;
  require(linux_driver::atomic_write_file(path, "#!/bin/sh\n" + script, &error), "Write command fixture");
  require(chmod(path.c_str(), 0700) == 0, "Make command fixture executable");
}

int main(int argc, char** argv) {
  try {
    if (argc != 2 && argc != 3) throw std::runtime_error("Expected isolated config root and optional local image");
    const auto root = std::filesystem::path(argv[1]) / ("run-" + std::to_string(getpid()));
    const std::string image = argc == 3 ? argv[2] : (root / "fixture.png").string();
    if (argc == 2) {
      gsize size = 0;
      g_autofree guchar* bytes = g_base64_decode(
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5yoAAAAASUVORK5CYII=", &size);
      std::string error;
      require(linux_driver::atomic_write_file(image,
              std::string(reinterpret_cast<const char*>(bytes), size), &error), "Local image fixture");
    }
    g_setenv("XDG_CONFIG_HOME", root.c_str(), TRUE);
    const auto legacy = root / "cosmic/com.system76.CosmicBackground/v1";
    std::filesystem::create_directories(legacy);
    std::string error, contents;
    require(linux_driver::set_cosmic_wallpaper(image, "fit", "all", &error), "COSMIC fit write");
    require(linux_driver::read_small_file(legacy / "all", &contents), "COSMIC fit file");
    require(contents.find("Fit((0.0, 0.0, 0.0))") != std::string::npos, "COSMIC Fit requires RGB tuple");
    require(linux_driver::parse_cosmic_path(contents) == image, "COSMIC image path round trip");
    const auto before = desktop_snapshot::capture_cosmic();
    require(linux_driver::set_cosmic_wallpaper(image, "fill", "HDMI-A-1", &error), "COSMIC output write");
    require(std::filesystem::exists(legacy / "output.HDMI-A-1"), "COSMIC output created");
    desktop_snapshot::restore_cosmic(before);
    require(!std::filesystem::exists(legacy / "output.HDMI-A-1"), "Exact restore removes new output");
    std::string restored;
    require(linux_driver::read_small_file(legacy / "all", &restored) && restored == contents,
            "Exact restore preserves original bytes");

    const auto dark = root / "cosmic/com.system76.CosmicBackground.Dark/v1";
    const auto light = root / "cosmic/com.system76.CosmicBackground.Light/v1";
    const auto theme = root / "cosmic/com.system76.CosmicTheme.Mode/v1/is_dark";
    std::filesystem::create_directories(dark);
    std::filesystem::create_directories(light);
    require(linux_driver::atomic_write_file(theme, "false", &error), "Light theme fixture");
    require(linux_driver::cosmic_config_dir() == light, "Select active light context");
    require(linux_driver::set_cosmic_wallpaper(image, "fill", "all", &error), "Light wallpaper write");
    const auto light_before = desktop_snapshot::capture_cosmic();
    require(linux_driver::atomic_write_file(theme, "true", &error), "Dark theme fixture");
    require(linux_driver::cosmic_config_dir() == dark, "Select active dark context");
    bool refused = false;
    try { desktop_snapshot::restore_cosmic(light_before); }
    catch (const std::exception&) { refused = true; }
    require(refused, "Theme change must not restore into another context");
    std::cout << "COSMIC schema/context/exact-absence regressions passed\n";

    // Protocol fixtures are deliberately distinct from real DE/session tests.
    const auto bin = root / "bin";
    const auto calls = root / "calls.txt";
    std::filesystem::create_directories(bin);
    const auto original_path = linux_driver::env_or_empty("PATH");
    g_setenv("PATH", (bin.string() + ":" + original_path).c_str(), TRUE);
    g_setenv("AUDIT_CALLS", calls.c_str(), TRUE);
    g_setenv("AUDIT_IMAGE", image.c_str(), TRUE);
    executable(bin / "hyprctl", "exit 1\n");
    require(!linux_driver::hyprpaper_ready(), "Installed CLI without daemon is not ready");
    executable(bin / "hyprctl", "echo 'invalid command'\nexit 0\n");
    require(!linux_driver::hyprpaper_ready(), "An IPC error string is not successful readiness");
    executable(bin / "hyprctl",
        "case \"$2\" in\n"
        "listactive) printf 'DP-1: %s\\n' \"$AUDIT_IMAGE\";;\n"
        "listloaded) exit 1;;\n"
        "wallpaper) printf '%s\\n' \"$3\" >>\"$AUDIT_CALLS\";;\n"
        "*) exit 2;; esac\n");
    require(linux_driver::hyprpaper_ready(), "Current hyprpaper IPC is ready");
    require(linux_driver::set_hyprpaper_wallpaper(image, "fit", "all", {"DP-1", "HDMI-A-1"}, &error),
            "Current hyprpaper applies every actual output");
    require(linux_driver::read_small_file(calls, &contents), "Read current hyprpaper calls");
    require(contents == "DP-1," + image + ",contain\nHDMI-A-1," + image + ",contain\n",
            "Current hyprpaper uses mode argument and never empty fallback for ALL");
    require(linux_driver::query_hyprpaper_wallpapers(&error).at("DP-1").string() == image,
            "Current hyprpaper colon output parsing");
    std::filesystem::remove(calls);
    executable(bin / "hyprctl",
        "case \"$2\" in\n"
        "listactive) printf 'DP-1 = %s\\n' \"$AUDIT_IMAGE\";;\n"
        "listloaded) exit 0;;\n"
        "preload|unload) exit 0;;\n"
        "wallpaper) printf '%s\\n' \"$3\" >>\"$AUDIT_CALLS\";;\n"
        "*) exit 2;; esac\n");
    require(linux_driver::set_hyprpaper_wallpaper(image, "fit", "DP-1", {}, &error),
            "Legacy hyprpaper preload protocol remains available");
    require(linux_driver::query_hyprpaper_wallpapers(&error).at("DP-1").string() == image,
            "Legacy hyprpaper equals output parsing");

    // Hyprpaper v0.7+ reload fallback when wallpaper command returns IPC error text.
    std::filesystem::remove(calls);
    executable(bin / "hyprctl",
        "case \"$2\" in\n"
        "listactive) printf '';;\n"
        "listloaded) exit 1;;\n"
        "wallpaper) printf 'invalid command\\n'; exit 0;;\n"
        "reload) printf 'reload:%s\\n' \"$3\" >>\"$AUDIT_CALLS\"; printf 'ok\\n';;\n"
        "*) exit 2;; esac\n");
    require(linux_driver::hyprpaper_ready(), "Empty listactive is still a live hyprpaper daemon");
    require(linux_driver::set_hyprpaper_wallpaper(image, "fill", "DP-1", {}, &error),
            "Hyprpaper falls back to reload IPC when wallpaper fails");
    require(linux_driver::read_small_file(calls, &contents) &&
            contents == "reload:DP-1," + image + "\n",
            "Hyprpaper reload fallback sends monitor,image");

    // DMS (DankMaterialShell) live IPC detection, priority, global & per-display apply/query.
    std::filesystem::remove(calls);
    executable(bin / "dms", "echo 'Error: dms not running'; exit 1\n");
    require(!linux_driver::dms_ready(), "Installed dms CLI without live shell is not ready");
    executable(bin / "dms",
        "if [ \"$1\" = ipc ] && [ \"$2\" = call ] && [ \"$3\" = wallpaper ]; then\n"
        "  case \"$4\" in\n"
        "    get) printf '%s\\n' \"$AUDIT_IMAGE\";;\n"
        "    getFor) printf '%s\\n' \"$AUDIT_IMAGE\";;\n"
        "    set) printf 'set:%s\\n' \"$5\" >>\"$AUDIT_CALLS\";;\n"
        "    setFor) printf 'setFor:%s:%s\\n' \"$5\" \"$6\" >>\"$AUDIT_CALLS\";;\n"
        "    *) exit 2;;\n"
        "  esac\n"
        "else exit 2; fi\n");
    require(linux_driver::dms_ready(), "Live DMS wallpaper IPC is ready");
    require(linux_driver::detect_wayland_setter({"hyprland"}) == "linux-dms",
            "Live DMS takes priority over hyprpaper on Hyprland");
    require(linux_driver::set_dms_wallpaper(image, "all", &error), "DMS global set");
    require(linux_driver::set_dms_wallpaper(image, "DP-1", &error), "DMS per-display setFor");
    require(linux_driver::read_small_file(calls, &contents) &&
            contents == "set:" + image + "\nsetFor:DP-1:" + image + "\n",
            "DMS uses set for global and setFor for per-display");
    require(linux_driver::query_dms_wallpapers({"DP-1"}, &error).at("DP-1").string() == image,
            "DMS per-display getFor query");
    require(linux_driver::query_dms_wallpapers({}, &error).at("all").string() == image,
            "DMS global get query");
    std::filesystem::remove(bin / "dms");

    // Noctalia Shell live IPC detection (both `noctalia msg` and `qs -c noctalia-shell`).
    std::filesystem::remove(calls);
    executable(bin / "qs",
        "if [ \"$1\" = -c ] && [ \"$2\" = noctalia-shell ] && [ \"$3\" = ipc ] && [ \"$4\" = call ] && [ \"$5\" = wallpaper ]; then\n"
        "  case \"$6\" in\n"
        "    get) printf '%s\\n' \"$AUDIT_IMAGE\";;\n"
        "    set) printf 'qs:%s:%s\\n' \"$7\" \"$8\" >>\"$AUDIT_CALLS\";;\n"
        "    *) exit 2;;\n"
        "  esac\n"
        "else exit 2; fi\n");
    require(linux_driver::noctalia_ready(), "Live Noctalia qs IPC is ready");
    require(linux_driver::detect_wayland_setter({"niri"}) == "linux-noctalia",
            "Live Noctalia takes priority on Niri");
    require(linux_driver::set_noctalia_wallpaper(image, "all", {"eDP-1"}, &error), "Noctalia qs global set");
    require(linux_driver::set_noctalia_wallpaper(image, "eDP-1", {"eDP-1"}, &error), "Noctalia qs per-display set");
    require(linux_driver::read_small_file(calls, &contents) &&
            contents == "qs:" + image + ":\nqs:" + image + ":eDP-1\n",
            "Noctalia qs passes path then monitor");
    require(linux_driver::query_noctalia_wallpapers({"eDP-1"}, &error).at("eDP-1").string() == image,
            "Noctalia qs per-display query");
    std::filesystem::remove(calls);
    executable(bin / "noctalia",
        "if [ \"$1\" = msg ]; then\n"
        "  case \"$2\" in\n"
        "    wallpaper-get) printf '%s\\n' \"$AUDIT_IMAGE\";;\n"
        "    wallpaper-set) printf 'msg:%s:%s\\n' \"$3\" \"$4\" >>\"$AUDIT_CALLS\";;\n"
        "    *) exit 2;;\n"
        "  esac\n"
        "else exit 2; fi\n");
    require(linux_driver::set_noctalia_wallpaper(image, "DP-2", {"DP-2"}, &error),
            "Noctalia msg CLI per-display set");
    require(linux_driver::read_small_file(calls, &contents) &&
            contents == "msg:DP-2:" + image + "\n",
            "Noctalia msg passes connector then path");
    std::filesystem::remove(bin / "noctalia");
    std::filesystem::remove(bin / "qs");

    executable(bin / "wpaperctl",
        "case \"$1\" in\n"
        "set) exit 0;;\n"
        "all-wallpapers) printf '[{\"display\":\"DP-1\",\"path\":\"%s\"}]\\n' \"$AUDIT_IMAGE\";;\n"
        "*) exit 1;; esac\n");
    require(linux_driver::wpaperd_ready(), "wpaperd needs live IPC and supported set command");
    const auto config = root / "wpaperd/config.toml";
    std::filesystem::create_directories(config.parent_path());
    const std::string complex_toml = "# retain user formatting\n[DP-1]\npath = '/old'\ntransition = [\n  'fade',\n]\n";
    require(linux_driver::atomic_write_file(config, complex_toml, &error), "wpaperd config fixture");
    require(linux_driver::set_wpaperd_wallpaper(image, "fill", "all", &error), "wpaperd sets through IPC");
    require(linux_driver::read_small_file(config, &contents) && contents == complex_toml,
            "wpaperd must not rewrite user TOML");
    require(linux_driver::query_wpaperd_wallpapers(&error).at("DP-1").string() == image,
            "wpaperd reports live wallpaper rather than configured intention");
    executable(bin / "feh", "exit 0\n");
    g_setenv("PATH", bin.c_str(), TRUE);
    g_setenv("DISPLAY", ":999", TRUE);
    g_setenv("XDG_SESSION_TYPE", "wayland", TRUE);
    g_setenv("WAYLAND_DISPLAY", "audit-not-connected", TRUE);
    require(linux_driver::detect_x11_setter({"enlightenment"}).empty(),
            "Desktop-specific fallback cannot select XWayland root setter");
    require(linux_driver::detect_x11_setter({"sugar"}).empty(),
            "Sugar fallback cannot select XWayland root setter");
    g_setenv("XDG_SESSION_TYPE", "x11", TRUE);
    g_unsetenv("WAYLAND_DISPLAY");
    g_unsetenv("HYPRLAND_INSTANCE_SIGNATURE");
    g_unsetenv("SWAYSOCK");
    g_unsetenv("NIRI_SOCKET");
    require(linux_driver::detect_x11_setter({"enlightenment"}) == "linux-feh",
            "Actual X11 session retains root-setter fallback");
    std::cout << "Desktop fallback display-protocol boundaries passed\n";
    std::cout << "Daemon IPC negotiation and configuration preservation fixtures passed\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
  }
}
