#!/bin/sh
set -eu

workspace_root="$(cd "$PROJECT_DIR/../../.." && pwd)"
profile="debug"
cargo_flags=""
if [ "$CONFIGURATION" = "Release" ] || [ "$CONFIGURATION" = "Profile" ]; then
  profile="release"
  cargo_flags="--release"
fi

cd "$workspace_root"
frameworks_dir="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$frameworks_dir"
target_dir="${CARGO_TARGET_DIR:-$workspace_root/target}"
case "$target_dir" in
  /*) ;;
  *) target_dir="$workspace_root/$target_dir" ;;
esac
host_arch="$(uname -m)"
architectures="${ARCHS:-$host_arch}"
unset CARGO_BUILD_TARGET
set --
arch_count=0
for architecture in $architectures; do
  arch_count=$((arch_count + 1))
done
if [ "$arch_count" -gt 1 ]; then
  target_flags=""
  for architecture in $architectures; do
    case "$architecture" in
      x86_64) rust_target="x86_64-apple-darwin" ;;
      arm64) rust_target="aarch64-apple-darwin" ;;
      *) printf 'Unsupported macOS Rust bridge architecture: %s\n' "$architecture" >&2; exit 1 ;;
    esac
    target_flags="$target_flags --target $rust_target"
  done
  cargo build --locked --target-dir "$target_dir" $target_flags \
    -p wallpaper-flutter-bridge $cargo_flags
  for architecture in $architectures; do
    case "$architecture" in
      x86_64) rust_target="x86_64-apple-darwin" ;;
      arm64) rust_target="aarch64-apple-darwin" ;;
    esac
    set -- "$@" "$target_dir/$rust_target/$profile/libwallpaper_flutter_bridge.dylib"
  done
else
  for architecture in $architectures; do
    case "$architecture" in
      x86_64) rust_target="x86_64-apple-darwin" ;;
      arm64) rust_target="aarch64-apple-darwin" ;;
      *) printf 'Unsupported macOS Rust bridge architecture: %s\n' "$architecture" >&2; exit 1 ;;
    esac
    if [ "$architecture" = "$host_arch" ]; then
      cargo build --locked --target-dir "$target_dir" -p wallpaper-flutter-bridge $cargo_flags
      library="$target_dir/$profile/libwallpaper_flutter_bridge.dylib"
    else
      cargo build --locked --target-dir "$target_dir" --target "$rust_target" \
        -p wallpaper-flutter-bridge $cargo_flags
      library="$target_dir/$rust_target/$profile/libwallpaper_flutter_bridge.dylib"
    fi
    set -- "$@" "$library"
  done
fi
bridge="$frameworks_dir/libwallpaper_flutter_bridge.dylib"
if [ "$#" -eq 1 ]; then
  cp "$1" "$bridge"
else
  /usr/bin/lipo -create "$@" -output "$bridge"
fi

# Stage notices inside the signed application, beside its other resources.
resources_dir="$TARGET_BUILD_DIR/${UNLOCALIZED_RESOURCES_FOLDER_PATH:-$CONTENTS_FOLDER_PATH/Resources}"
mkdir -p "$resources_dir"
cp "$workspace_root/LICENSE" "$workspace_root/THIRD_PARTY_NOTICES.txt" "$resources_dir/"

if [ "${CODE_SIGNING_ALLOWED:-YES}" != "NO" ]; then
  signing_identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
  timestamp_option="--timestamp"
  if [ "$signing_identity" = "-" ]; then
    timestamp_option="--timestamp=none"
  fi
  /usr/bin/codesign --force --sign "$signing_identity" "$timestamp_option" \
    "$bridge"
fi
