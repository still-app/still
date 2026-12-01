# Test environment, not a Still release image. SDK and models are not bundled.
FROM rust:1.97-bookworm

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git unzip xz-utils python3 python3-gi python3-pil \
    python3-xlib gir1.2-gtk-3.0 gir1.2-atspi-2.0 at-spi2-core \
    clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
    libxrandr-dev libwayland-dev wayland-protocols \
    dbus-x11 dbus-user-session libglib2.0-bin \
    xvfb x11-utils xdotool xfwm4 xfdesktop4 xfce4-panel xfconf \
    x11vnc novnc websockify \
    sway swaybg grim wayland-utils weston \
    libgl1-mesa-dri libegl1-mesa mesa-utils \
    fonts-noto-core fonts-noto-cjk \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --uid 1000 --shell /bin/bash still \
    && install -d -o still -g still /work
ENV CARGO_HOME=/home/still/.cargo \
    FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true
USER still
WORKDIR /work
CMD ["sleep", "infinity"]
