#!/usr/bin/env bash
# Private display, bus and XDG directories for a frozen Linux application bundle.
set -euo pipefail
inside_bus=0
if [[ ${1:-} == --inside-bus ]]; then inside_bus=1; shift; fi
mode=${1:-x11}
bundle=${2:-/opt/still}
[[ $mode == x11 || $mode == sway || $mode == weston ]] || {
  echo 'Usage: session.sh {x11|sway|weston} [/absolute/bundle]' >&2; exit 2;
}
[[ $(id -u) != 0 ]] || { echo 'Run as the ordinary still user.' >&2; exit 2; }
bundle=$(realpath "$bundle")
[[ -x $bundle/still_desktop ]] || { echo "Missing executable: $bundle/still_desktop" >&2; exit 2; }
if [[ $inside_bus == 0 ]]; then
  mkdir -p /work/runs
  umask 077
  CASE_DIR=$(mktemp -d "/work/runs/${mode}-XXXXXX")
  export CASE_DIR
  for category in config data cache state run; do mkdir "$CASE_DIR/$category"; done
  export XDG_CONFIG_HOME="$CASE_DIR/config" XDG_DATA_HOME="$CASE_DIR/data"
  export XDG_CACHE_HOME="$CASE_DIR/cache" XDG_STATE_HOME="$CASE_DIR/state"
  export XDG_RUNTIME_DIR="$CASE_DIR/run" LANG=C.UTF-8 LC_ALL=C.UTF-8
  export LIBGL_ALWAYS_SOFTWARE=${LIBGL_ALWAYS_SOFTWARE:-1} NO_AT_BRIDGE=0
  unset STILL_DATA_DIR STILL_STORAGE_MODE DISPLAY WAYLAND_DISPLAY SWAYSOCK HYPRLAND_INSTANCE_SIGNATURE
  # Activated services must inherit the private XDG paths too.
  exec dbus-run-session -- bash "$0" --inside-bus "$@"
fi
umask 077
pids=()
cleanup() {
  local i
  for ((i=${#pids[@]}-1; i>=0; i--)); do
    if kill -0 "${pids[i]}" 2>/dev/null; then kill "${pids[i]}" 2>/dev/null || true; fi
  done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

case $mode in
  x11)
    export XDG_SESSION_TYPE=x11 XDG_CURRENT_DESKTOP=XFCE GDK_BACKEND=x11
    Xvfb -displayfd 3 -screen 0 1280x800x24 -dpi 96 -nolisten tcp \
      3>"$CASE_DIR/display-number" >"$CASE_DIR/xvfb.log" 2>&1 & pids+=("$!")
    for ((n=0; n<100; n++)); do
      if [[ -s $CASE_DIR/display-number ]]; then
        export DISPLAY=":$(cat "$CASE_DIR/display-number")"
        if xdpyinfo >/dev/null 2>&1; then break; fi
      fi
      sleep .1
    done
    xdpyinfo >"$CASE_DIR/display.txt"
    xfwm4 --compositor=off >"$CASE_DIR/wm.log" 2>&1 & pids+=("$!")
    xfdesktop --disable-wm-check >"$CASE_DIR/desktop.log" 2>&1 & pids+=("$!")
    xfce4-panel >"$CASE_DIR/panel.log" 2>&1 & pids+=("$!")
    for ((n=0; n<100; n++)); do
      if gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.NameHasOwner org.xfce.xfdesktop | grep -q true; then break; fi
      sleep .1
    done
    gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
      --method org.freedesktop.DBus.NameHasOwner org.xfce.xfdesktop | grep -q true
    x11vnc -display "$DISPLAY" -listen 127.0.0.1 -rfbport 5900 -nopw -forever -shared \
      >"$CASE_DIR/vnc.log" 2>&1 & pids+=("$!")
    websockify --web=/usr/share/novnc 0.0.0.0:6080 127.0.0.1:5900 \
      >"$CASE_DIR/websockify.log" 2>&1 & pids+=("$!")
    ;;
  sway)
    export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway GDK_BACKEND=wayland
    export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 WLR_HEADLESS_OUTPUTS=1
    printf '%s\n' 'xwayland disable' 'output HEADLESS-1 resolution 1280x800' \
      'seat * fallback true' 'default_border none' >"$CASE_DIR/sway.conf"
    sway -c "$CASE_DIR/sway.conf" >"$CASE_DIR/compositor.log" 2>&1 & pids+=("$!")
    shopt -s nullglob
    for ((n=0; n<100; n++)); do
      for candidate in "$XDG_RUNTIME_DIR"/sway-ipc.*.sock; do
        [[ -S $candidate ]] && export SWAYSOCK="$candidate"
      done
      for candidate in "$XDG_RUNTIME_DIR"/wayland-*; do
        [[ -S $candidate ]] && export WAYLAND_DISPLAY="${candidate##*/}"
      done
      if [[ -n ${SWAYSOCK:-} && -n ${WAYLAND_DISPLAY:-} ]]; then break; fi
      sleep .1
    done
    [[ -n ${SWAYSOCK:-} && -n ${WAYLAND_DISPLAY:-} ]]
    swaymsg -t get_outputs >"$CASE_DIR/outputs.json"
    wayland-info >"$CASE_DIR/protocols.txt"
    ;;
  weston)
    export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=weston GDK_BACKEND=wayland
    export WAYLAND_DISPLAY=wayland-still-test
    weston --backend=headless-backend.so --use-pixman --socket="$WAYLAND_DISPLAY" \
      --no-config --idle-time=0 >"$CASE_DIR/compositor.log" 2>&1 & pids+=("$!")
    for ((n=0; n<100; n++)); do
      [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] && break
      sleep .1
    done
    [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]]
    wayland-info >"$CASE_DIR/protocols.txt"
    ;;
esac

printf 'umask 077\n' >"$CASE_DIR/session.env"
activation_environment=()
for name in CASE_DIR XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME \
    XDG_RUNTIME_DIR XDG_SESSION_TYPE XDG_CURRENT_DESKTOP GDK_BACKEND DISPLAY \
    WAYLAND_DISPLAY SWAYSOCK DBUS_SESSION_BUS_ADDRESS LANG LC_ALL LIBGL_ALWAYS_SOFTWARE NO_AT_BRIDGE; do
  if [[ -v $name ]]; then
    printf 'export %s=%q\n' "$name" "${!name}" >>"$CASE_DIR/session.env"
    activation_environment+=("$name")
  fi
done
dbus-update-activation-environment "${activation_environment[@]}"
printf '%s\n' "$CASE_DIR" > /work/last-session
printf 'Session: %s\n' "$CASE_DIR"
printf 'X11 viewer: host port mapped to container 6080, path /vnc.html (only mode=x11)\n'
set +e
"$bundle/still_desktop" --storage-mode=installed >"$CASE_DIR/app.log" 2>&1 &
app_pid=$!
pids+=("$app_pid")
printf '%s\n' "$app_pid" >"$CASE_DIR/app.pid"
wait "$app_pid"
status=$?
printf '%s\n' "$status" >"$CASE_DIR/app.exit"
printf 'Application exit: %s; evidence: %s\n' "$status" "$CASE_DIR"
exit "$status"
