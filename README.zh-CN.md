<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<h3 align="center">最后一个你需要的桌面壁纸软件。</h3>

<p align="center">
  <a href="https://still.numolen.com/zh/download/">下载</a>
  ·
  <a href="https://still.numolen.com/zh/">官网</a>
  ·
  <a href="https://still.numolen.com/docs/">文档</a>
  ·
  <a href="https://still.numolen.com/docs/reference/translations/">协助翻译</a>
  ·
  <a href="README.md">English</a>
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-1E2226?style=flat-square&labelColor=ECE7DC" /></a>
  <img alt="Platforms: Windows, macOS, Linux" src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux-785C31?style=flat-square&labelColor=ECE7DC" />
  <a href="https://still.numolen.com/docs/reference/translations/"><img alt="Languages: 12" src="https://img.shields.io/badge/languages-12-1E2226?style=flat-square&labelColor=ECE7DC" /></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-desktop-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-desktop-light.png" />
    <img alt="Still 桌面图库与悬浮详情栏" src="assets/readme/hero-desktop-light.png" width="100%" />
  </picture>
</p>

## 简介

Still 是面向 Windows、macOS 与 Linux 的跨平台壁纸引擎，核心由 Rust 编写，桌面界面采用 Flutter。它将多来源图库与本地图片文件夹聚合进同一个快速、低占用的图库，通过 WebAssembly 沙箱隔离扩展插件，并直接调用各系统原生显示驱动完成壁纸设置。

内置来源开箱即用；若在设置中填写你自己的 Unsplash 或 Reddit 等个人凭据，凭据仅保存在本机设备中，不会上传至任何同步服务器。

## 核心特性

- **多来源混排与逐行轮播**：将 Bing、NASA APOD、Unsplash、Wallhaven、Reddit、Google Earth View、ArtStation、MediaRSS 与本地文件夹按权重混排入同一图库，按行顺序播放并过滤重复项。
- **零 WASI 的 WebAssembly 插件沙箱**：16 个内置来源、适配裁剪、超分辨率、故事翻译与桌面小组件插件全部编译为 `wasm32-unknown-unknown`，无 WASI 导入并受能力清单约束，支持通过 [still-plugins](https://github.com/still-app/still-plugins) 更新。
- **分屏适配与精确撤销**：直接调用 Windows `IDesktopWallpaper` COM 与锁屏接口、macOS `NSWorkspace` 与显示器 UUID，以及 Linux Wayland / KDE / GNOME / X11 原生后端，保留基于文件快照的一键回退。
- **硬件超分与定时规则**：集成 Real-CUGAN / Real-ESRGAN 超分辨率放大，支持固定间隔、每日定时、开机、唤醒与外接显示器热插拔触发规则，并提供可关闭的后台更新检查。
- **局域网与可选云同步**：支持基于 mDNS 与 TLS 1.3 六位配对码的局域网设备直连同步，也支持连接自托管或托管 [Still Cloud](https://github.com/still-app/still-cloud) 同步收藏与规则。
- **轻量与便携部署**：Rust 核心配合 SQLite 索引，支持绿色便携目录 `StillData/`（或 Linux XDG 目录）及 `age` 加密备份导出。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/showcase-workspace-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/showcase-workspace-light.png" />
    <img alt="分屏定向应用、原生显示驱动与轮播自动化" src="assets/readme/showcase-workspace-light.png" width="100%" />
  </picture>
</p>

## 下载安装

前往 [still.numolen.com/zh/download/](https://still.numolen.com/zh/download/) 或 [GitHub Releases](https://github.com/still-app/still/releases) 获取 Windows、macOS 与 Linux 安装包或便携压缩包。更新记录见 [CHANGELOG.md](CHANGELOG.md)。内置自动检测更新功能，可在设置中随时关闭。

## 架构概览

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/architecture-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/architecture-light.png" />
    <img alt="Still 工作区系统架构" src="assets/readme/architecture-light.png" width="100%" />
  </picture>
</p>

| 路径 | 职责 |
| --- | --- |
| `apps/wallpaper-flutter` | Windows / macOS / Linux 桌面客户端（[目录说明](apps/wallpaper-flutter/README.md)） |
| `apps/wallpaper-cli` | 无界面命令行工具，用于图库索引、显示器切换与规则测试 |
| `crates/` | Rust 核心工作区（`wallpaper-core`、`wallpaper-storage`、`wallpaper-platform`、`wallpaper-source-host`、`wallpaper-plugin-registry`、`wallpaper-plugin-sdk`、`wallpaper-flutter-bridge`） |
| `plugins/` | 17 个官方 WebAssembly 插件源码（16 个内置 + 1 个界面参考示例）与模板 |
| `platform-drivers/` | 各平台原生壁纸驱动辅助程序与集成测试 |

更多技术文档：[系统架构](docs/ARCHITECTURE.md) · [桌面行为规范](docs/DESKTOP.md) · [平台驱动协议](docs/PLATFORM_DRIVERS.md) · [插件开发指南](docs/PLUGIN_DEVELOPMENT.md) · [同步协议](docs/SYNC.md)。

## 从源码构建

需要安装 Rust（stable 工具链与 `wasm32-unknown-unknown` 目标）、Python 3.11+ 与 Flutter（CI 固定版本为 `3.50.1`，配合 `scripts/prepare_flutter_sdk.py`）。

```bash
# 1. 运行契约检查与 Rust 工作区测试 / Clippy / 格式检查
python scripts/check.py contracts
python scripts/check.py rust

# 2. 构建 Rust FFI 动态库、内置 Wasm 插件与原生驱动
cargo build --locked -p wallpaper-flutter-bridge
python scripts/package_plugins.py
python scripts/package_drivers.py

# 3. 生成多语言代码并启动桌面端
cd apps/wallpaper-flutter
flutter pub get
flutter gen-l10n
flutter run
```

运行命令行工具：

```bash
cargo run --locked -p wallpaper-cli -- --help
```

## 语言与贡献翻译

Still 在桌面客户端、CLI 与文档中支持 12 种语言：English、简体中文、繁體中文、日本語、한국어、Français、Deutsch、Español、Italiano、Português、Русский 与 العربية（RTL）。

界面词条位于 `apps/wallpaper-flutter/lib/l10n/*.arb`。欢迎协助润色现有译文或补充新语言，详情请参阅[翻译贡献指南](https://still.numolen.com/docs/reference/translations/)与 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 参与贡献与安全反馈

- 提交 Pull Request 前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 安全漏洞请按 [SECURITY.md](SECURITY.md) 指引私密报告。
- 请共同控制依赖与产物体积，避免引入不必要的重型运行时依赖。

## 开源许可与商标

本仓库中的桌面端、命令行工具、Rust 核心、平台驱动及内置插件均基于 [MPL-2.0](LICENSE) 许可证开源。`Still` 名称、图标及字标受 [TRADEMARKS.md](TRADEMARKS.md) 约束。
