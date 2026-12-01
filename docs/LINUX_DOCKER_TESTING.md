# Linux Container Testing Guide

This guide describes how to test Still's Linux builds, X11/Wayland platform drivers, and session behavior inside isolated Debian Bookworm (`linux/amd64`) containers from Windows, macOS, or Linux hosts.

## 1. Test Layers

| Layer | What It Verifies | Requires Physical / VM Testing |
| --- | --- | --- |
| Rust, Dart & protocol unit tests | Core logic, SQLite storage, plugin ABI, driver contracts | Windowing, GPU rendering, desktop compositors |
| Xvfb + `xfwm4` + `xfdesktop` | X11 windowing, Xfce wallpaper set/query/restore, tray exit | Full login session, multi-monitor hotplug, real GPU |
| Headless Sway (`pixman`) | Wayland / Sway IPC, `layer-shell`, GTK Wayland windows | Physical outputs, hardware acceleration |
| Headless Weston | Wayland protocol negotiation and unsupported-backend feedback | Hardware outputs |

## 2. Launching the Test Container

Build the test image and copy a Linux release archive into the container:

```sh
docker build --platform linux/amd64 -f deploy/linux-test/Dockerfile -t still-linux-test:bookworm .
docker volume create still-linux-test-work
docker run -d --init --platform linux/amd64 --name still-linux-test --shm-size=1g \
  -p 127.0.0.1:6080:6080 \
  --mount type=volume,source=still-linux-test-work,target=/work \
  still-linux-test:bookworm
docker exec --user root still-linux-test chown still:still /work
docker cp /path/to/still-linux-x64.tar.gz still-linux-test:/tmp/still-bundle.tar.gz
docker exec --user root still-linux-test bash -lc 'install -d /opt/still; tar -xzf /tmp/still-bundle.tar.gz -C /opt/still; chmod a+rx /opt/still/still_desktop'
docker cp deploy/linux-test/session.sh still-linux-test:/tmp/still-test-session.sh
docker exec still-linux-test bash -lc 'ldd /opt/still/still_desktop; ldd /opt/still/lib/libflutter_linux_gtk.so; ldd /opt/still/lib/libwallpaper_flutter_bridge.so'
```

Confirm `ldd` reports no `not found` entries. The test image (`deploy/linux-test/Dockerfile`) exposes noVNC strictly on `127.0.0.1:6080` and requires no `--privileged` flags or host socket mounts.

## 3. Running X11 & Wayland Sessions

### X11 (Xfce + noVNC)

```sh
docker exec -it still-linux-test bash /tmp/still-test-session.sh x11 /opt/still
```

Open `http://localhost:6080/vnc.html` to interact with the isolated X11 desktop. To inspect the active session from a second terminal inside the container:

```bash
case_dir=$(cat /work/last-session)
source "$case_dir/session.env"
tail -n 60 "$CASE_DIR/app.log"
xfconf-query -c xfce4-desktop -lv > "$CASE_DIR/xfce-properties.txt"
```

### Direct Platform Driver Verification

With `session.env` sourced inside the container:

```bash
driver=$(python3 - <<'PY'
import json, pathlib
base = pathlib.Path('/opt/still/data/flutter_assets/assets/bundled-drivers')
entry, = json.loads((base / 'catalog.json').read_text())['drivers']
print(base / (entry['assetPrefix'] + entry['executable']))
PY
)
install -m 700 "$driver" "$CASE_DIR/platform-driver"
"$CASE_DIR/platform-driver" probe > "$CASE_DIR/probe.json"
"$CASE_DIR/platform-driver" listDisplays > "$CASE_DIR/displays.json"
"$CASE_DIR/platform-driver" currentDesktopState > "$CASE_DIR/before.json"
chmod 600 "$CASE_DIR/before.json"
"$CASE_DIR/platform-driver" setDesktop /work/input.png fill all
"$CASE_DIR/platform-driver" currentDesktopWallpapers
"$CASE_DIR/platform-driver" restoreDesktopState "$CASE_DIR/before.json"
```

Snapshot restore files must be regular files with absolute paths and `0600` permissions. See [Platform Driver Protocol](PLATFORM_DRIVERS.md) and [Linux Wallpaper Commands](../platform-drivers/linux/COMMANDS.md) for backend details.

### Headless Sway (Wayland) & Weston

```sh
# Headless Sway (pixman, XWayland disabled)
docker exec -it still-linux-test bash /tmp/still-test-session.sh sway /opt/still

# Inspect outputs and capture Wayland framebuffer from a second container shell:
# case_dir=$(cat /work/last-session); source "$case_dir/session.env"
# swaymsg -t get_outputs && grim "$CASE_DIR/screen.png"

# Headless Weston (verifies clean error reporting when layer-shell is unavailable)
docker exec -it still-linux-test bash /tmp/still-test-session.sh weston /opt/still
```

## 4. Building from Source Inside Linux

Use a clean Linux source copy (never reuse Windows `build/`, `target/`, or `ephemeral/` artifacts):

```bash
/work/flutter-upstream/bin/flutter --no-version-check precache --linux
python3 scripts/prepare_flutter_sdk.py --sdk /work/flutter-upstream --output /work/flutter-still
export PATH="/work/flutter-still/bin:/usr/local/cargo/bin:$PATH"

cmake -S platform-drivers -B /work/driver-build -DBUILD_TESTING=ON
cmake --build /work/driver-build -j 4
ctest --test-dir /work/driver-build --output-on-failure
python3 scripts/package_drivers.py --platform linux --linux /work/driver-build/still-platform-driver

cargo build --locked --release -p wallpaper-flutter-bridge
python3 scripts/build_linux_flutter.py --sdk /work/flutter-upstream --output /work/engine-build --jobs 4
export STILL_FLUTTER_LINUX_OVERLAY=/work/engine-build/overlay

cd apps/wallpaper-flutter
flutter --no-version-check pub get --enforce-lockfile
flutter --no-version-check gen-l10n
flutter --no-version-check build linux --release
```

See [dependencies/flutter-linux/README.md](../dependencies/flutter-linux/README.md) for details on the pinned Release AOT engine overlay. To run Flutter widget and bridge tests against the built native library:

```bash
export STILL_TEST_CORE_LIBRARY=/work/Still/target/release/libwallpaper_flutter_bridge.so
cd apps/wallpaper-flutter && flutter --no-version-check test
```

## 5. Cleanup

```sh
docker stop still-linux-test
docker rm still-linux-test
```

Remove the named volume only when no longer needed: `docker volume rm still-linux-test-work`.
