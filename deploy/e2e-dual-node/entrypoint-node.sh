#!/usr/bin/env bash
set -euo pipefail
inside_bus=0
if [[ ${1:-} == --inside-bus ]]; then
  inside_bus=1
  shift
fi

if [[ $inside_bus == 0 ]]; then
  mkdir -p /work/data /work/config /work/cache /work/state /work/run \
           /work/node-agent-data /work/gui-data
  chmod 0700 /work/run
  export XDG_CONFIG_HOME=/work/config
  export XDG_DATA_HOME=/work/data
  export XDG_CACHE_HOME=/work/cache
  export XDG_STATE_HOME=/work/state
  export XDG_RUNTIME_DIR=/work/run
  export LANG=C.UTF-8 LC_ALL=C.UTF-8
  export LIBGL_ALWAYS_SOFTWARE=1
  export NO_AT_BRIDGE=0
  exec dbus-run-session -- bash "$0" --inside-bus
fi

export XDG_SESSION_TYPE=x11 XDG_CURRENT_DESKTOP=XFCE GDK_BACKEND=x11
Xvfb :99 -screen 0 1280x800x24 -dpi 96 -nolisten tcp >/work/xvfb.log 2>&1 &
XVFB_PID=$!
export DISPLAY=:99

for _ in $(seq 1 50); do
  if xdpyinfo >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done

xfwm4 --compositor=off >/work/xfwm4.log 2>&1 &
xfdesktop --disable-wm-check >/work/xfdesktop.log 2>&1 &

for _ in $(seq 1 50); do
  if gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.NameHasOwner org.xfce.xfdesktop 2>/dev/null | grep -q true; then
    break
  fi
  sleep 0.1
done

cat >/work/session.env <<EOF
export DISPLAY=$DISPLAY
export XDG_CONFIG_HOME=$XDG_CONFIG_HOME
export XDG_DATA_HOME=$XDG_DATA_HOME
export XDG_CACHE_HOME=$XDG_CACHE_HOME
export XDG_STATE_HOME=$XDG_STATE_HOME
export XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR
export DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=XFCE
export GDK_BACKEND=x11
export LIBGL_ALWAYS_SOFTWARE=1
EOF

dbus-update-activation-environment DISPLAY XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME XDG_RUNTIME_DIR XDG_SESSION_TYPE XDG_CURRENT_DESKTOP GDK_BACKEND LIBGL_ALWAYS_SOFTWARE || true
touch /work/ready
echo "E2E_NODE_SESSION_READY hostname=$(hostname) ip=$(hostname -i)"
exec tail -f /dev/null
