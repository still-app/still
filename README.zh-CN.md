<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<p align="center">
  <strong>最后一个你需要的壁纸软件 — 多源聚合、Wasm 沙箱扩展、原生极速运行、极低系统占用。</strong>
</p>

<p align="center">
  <a href="https://still.numolen.com/zh">官网</a>
  ·
  <a href="https://still.numolen.com/zh/download">下载</a>
  ·
  <a href="https://still.numolen.com/docs/zh-cn/">文档</a>
  ·
  <a href="https://still.numolen.com/docs/zh-cn/reference/translations/">帮助翻译 Still</a>
  ·
  <a href="https://github.com/still-app/still-cloud">Still Cloud</a>
  ·
  <a href="CONTRIBUTING.md">参与贡献</a>
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文
</p>

<p align="center">
  <a href="https://still.numolen.com/zh/experience">
    <img src="assets/screenshots/library.webp" alt="Still 桌面画廊" width="100%" />
  </a>
</p>

---

## 简介

Still 致力于成为最后一个你需要的壁纸软件——在统一画廊中聚合全球在线壁纸源与本地收藏，由 Flutter 界面、Rust 核心引擎、原生多屏驱动以及无 WASI 的 WebAssembly 插件沙箱强力驱动。

兼顾原生极速响应与极低内存及磁盘占用，开箱即用 Bing、NASA APOD、Unsplash 等精选源，并可通过 Wasm 插件自由扩展数据源与画质增强；所有数据保存在便携目录（`StillData/`）或标准 XDG 路径中，无需强制账号、支持精确撤销恢复。

## 核心特性

- **多源混排聚合**：在统一画廊中自然混排 Bing 每日一图、NASA APOD、Unsplash、Wallhaven、Reddit、Google Earth View、ArtStation、Media RSS 与本地文件夹。
- **Wasm 沙箱自由扩展**：内置 17 个独立 `wasm32-unknown-unknown` 插件，覆盖来源、多模式图像适配、画质增强超分、故事翻译、来源权重、桌面小组件与跨设备壁纸同步，安全可扩展。
- **极速与低资源占用**：轻量 Rust + SQLite 核心、增量加载、可控缓存上限以及精确的壁纸状态撤销恢复。
- **全平台原生多屏驱动与精确撤销**：
  - **Windows 10/11**：原生 `IDesktopWallpaper` COM 逐屏驱动、锁屏设置与 PerMonitorV2 DPI 适配。
  - **macOS 12+**：原生 AppKit `NSWorkspace` 驱动，支持 CoreGraphics 显示器 UUID 绑定与缩放/填充色精确还原。
  - **Linux（Wayland & X11）**：原生驱动覆盖 Hyprland、Niri、Sway、COSMIC、Wayfire、GNOME、KDE Plasma 5/6、Xfce、Cinnamon、MATE、Budgie、LXQt/LXDE 及自定义工具（`awww`/`swww`、`swaybg`、`feh`、`xwallpaper`、`nitrogen` 等）。
- **Wasm 沙箱插件生态**：内置 17 个独立 `wasm32-unknown-unknown` 插件，涵盖 Bing 每日一图、NASA APOD、Google Earth View、Unsplash、Wallhaven、Reddit、ArtStation、Media RSS、本地文件夹、多模式图像适配、画质增强超分、故事翻译、来源权重、桌面小组件与跨设备壁纸同步。
- **逐屏画面适配与硬件加速超分**：提供 5 种适配模式（默认智能虚化背景，避免低清图片在 4K/5K 屏上糊边），并支持开箱即用的多核 SIMD CPU、Vulkan/DirectML 显卡及 Apple Silicon Metal/CoreML 超分辨率。
- **加密局域网直连与可选云同步**：局域网内通过 mDNS 发现、6 位配对码与 TLS 1.3 直连同步；也可接入自托管的 [Still Cloud](https://github.com/still-app/still-cloud)（`AGPL-3.0-only`）。
- **内置 12 种界面语言（含官网）**：完整覆盖中、英、日、韩、德、法、西、葡、意、俄与阿拉伯语（含 RTL 排版）。欢迎通过[翻译指南](https://still.numolen.com/docs/zh-cn/reference/translations/)贡献或完善译文。

## 生态仓库

| 仓库 | 说明 | 协议 |
| --- | --- | --- |
| [**`still-app/still`**](https://github.com/still-app/still) | 桌面客户端、Rust 核心、CLI、原生平台驱动、Wasm SDK 与内置插件 | MPL-2.0 |
| [**`still-app/still-cloud`**](https://github.com/still-app/still-cloud) | 可自托管的 Rust + PostgreSQL 同步服务端 | AGPL-3.0-only |
| [**`still-plugins`**](https://github.com/zjhv4/still-plugins) | 官方 HTTPS 插件更新频道（`catalog.json` + SHA-256 校验） | MPL-2.0 |

## 从源码构建

完整构建步骤、架构文档与开发规范请查阅英文主文档 [README.md](README.md#building-from-source) 及 [docs/](docs/ARCHITECTURE.md)。

## 许可与社区

- **贡献指南**：[CONTRIBUTING.md](CONTRIBUTING.md) · [行为准则](CODE_OF_CONDUCT.md)
- **安全反馈**：[SECURITY.md](SECURITY.md)
- **商标规范**：[TRADEMARKS.md](TRADEMARKS.md)
- **开源协议**：桌面端、SDK、平台驱动与内置插件采用 [MPL-2.0](LICENSE)。
