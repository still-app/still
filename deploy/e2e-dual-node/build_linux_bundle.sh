#!/usr/bin/env bash
set -euo pipefail

SRC_RO="/src"
BUILD_SRC="/tmp/still-src"
OUT_ROOT="/out"

rm -rf "$BUILD_SRC"
mkdir -p "$BUILD_SRC"
tar -C "$SRC_RO" \
  --exclude='.git' \
  --exclude='.tools' \
  --exclude='target' \
  --exclude='dist' \
  --exclude='export-repos' \
  --exclude='node_modules' \
  --exclude='apps/wallpaper-flutter/build' \
  --exclude='apps/wallpaper-flutter/.dart_tool' \
  -cf - . | tar -C "$BUILD_SRC" -xf -

cd "$BUILD_SRC"
export PATH="/mp/flutter-still/bin:/usr/local/cargo/bin:$PATH"
export PUB_CACHE="/mp/pub-cache"
export STILL_FLUTTER_LINUX_OVERLAY="/mp/flutter-overlay"
export FLUTTER_SUPPRESS_ANALYTICS=true
export CI=true

# Build & stage Linux platform driver cleanly into the isolated Linux build tree.
cmake -S platform-drivers -B /tmp/driver-build -DCMAKE_BUILD_TYPE=Release
cmake --build /tmp/driver-build --config Release --parallel
python3 scripts/package_drivers.py --platform linux --linux /tmp/driver-build/still-platform-driver

# Ensure bundled Wasm plugins exist if absent in snapshot.
if [[ ! -f apps/wallpaper-flutter/assets/bundled-plugins/catalog.json ]]; then
  python3 scripts/package_plugins.py
fi

cd "$BUILD_SRC/apps/wallpaper-flutter"
flutter pub get --offline || flutter pub get
flutter build linux --release --no-pub --dart-define=STILL_CLOUD_BASE_URL=http://cloud.local:8080

rm -rf "$OUT_ROOT/still" "$OUT_ROOT/flutter-app"
mkdir -p "$OUT_ROOT/still" "$OUT_ROOT/flutter-app"
cp -a "$BUILD_SRC/apps/wallpaper-flutter/build/linux/x64/release/bundle/." "$OUT_ROOT/still/"
tar -C "$BUILD_SRC/apps/wallpaper-flutter" -cf - . | tar -C "$OUT_ROOT/flutter-app" -xf -
chmod -R a+rX "$OUT_ROOT"
echo "E2E_LINUX_BUNDLE_READY=$OUT_ROOT/still/still_desktop"
