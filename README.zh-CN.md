<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/system/still-wordmark-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/system/still-wordmark-light.png" />
    <img alt="Still" src="assets/brand/system/still-wordmark-light.png" width="240" />
  </picture>
</p>

<p align="center">
  面向 Windows、macOS 与 Linux 的跨平台桌面壁纸应用。
</p>

<p align="center">
  <a href="#下载安装">下载安装</a>
  ·
  <a href="https://still.numolen.com/docs/">文档</a>
  ·
  <a href="CHANGELOG.md">发行说明</a>
  ·
  <a href="CONTRIBUTING.md">参与贡献</a>
  ·
  <a href="README.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/still-app/still/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/still-app/still?style=flat-square&color=1f2328&labelColor=f6f8fa" /></a>
  <a href="LICENSE"><img alt="License: MPL-2.0" src="https://img.shields.io/badge/license-MPL--2.0-1f2328?style=flat-square&labelColor=f6f8fa" /></a>
  <img alt="Platforms: Windows, macOS, Linux" src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux-1f2328?style=flat-square&labelColor=f6f8fa" />
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hero-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/hero-light.webp" />
    <img alt="Still desktop gallery and floating detail dock" src="assets/readme/hero-light.webp" width="100%" />
  </picture>
</p>

## 概述

Still 基于 Rust 与 Flutter 构建，将本地文件夹整理、在线图源订阅、多显示器独立配置与定时轮换统一在一个简洁的桌面应用中。

在线图源与扩展插件运行在受权限约束的沙箱内，仅在声明的目录与缓存范围内工作；个人 API 凭据始终保存在本机设备中。

## 核心功能

### 检索与筛选

聚合本地图片文件夹以及 Bing、Unsplash、Wallhaven、NASA APOD、Reddit、Google Earth View、ArtStation 等在线来源，支持按关键词、分辨率、版式与主色调实时筛选。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-search-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-search-light.webp" />
    <img alt="Still search bar and palette filtering across curated feeds" src="assets/readme/feature-search-light.webp" width="100%" />
  </picture>
</p>

### 多显示器控制

分别管理每台连接显示器的当前壁纸、分辨率缩放与填充方式，并在切换后保留一键恢复上一状态的记录。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-displays-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-displays-light.webp" />
    <img alt="Still per-display wallpaper targets and placement settings" src="assets/readme/feature-displays-light.webp" width="100%" />
  </picture>
</p>

### 定时与触发轮播

按显示器配置固定间隔、每日时刻、开机与唤醒触发规则，并通过单个总开关统一启停。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-automation-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-automation-light.webp" />
    <img alt="Still automation rules and rotation interval configuration" src="assets/readme/feature-automation-light.webp" width="100%" />
  </picture>
</p>

### 设置与便携数据

在同一双栏视图中管理开机启动、仅限 Wi-Fi 下载、缩略图缓存上限、12 种界面语言、加密便携备份与可选的多设备同步。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/feature-settings-dark.webp" />
    <source media="(prefers-color-scheme: light)" srcset="assets/readme/feature-settings-light.webp" />
    <img alt="Still two-column settings and portable cache controls" src="assets/readme/feature-settings-light.webp" width="100%" />
  </picture>
</p>

## 下载安装

前往 [still.numolen.com/zh/download/](https://still.numolen.com/zh/download/) 或 [GitHub Releases](https://github.com/still-app/still/releases) 下载对应平台的预编译安装包或便携版本，更新记录见 [CHANGELOG.md](CHANGELOG.md)。

| Windows | macOS | Linux |
| --- | --- | --- |
| Windows 10 / 11 (x64)<br />安装程序 `.exe` 与便携 `.zip` | macOS 12+ (Apple Silicon & Intel)<br />通用 `.dmg` 与 `.tar.xz` | x64 Desktop<br />`.AppImage`、`.deb` 与便携 `.tar.xz` |

---

<details>
<summary>仓库结构与技术文档</summary>

| 路径 | 职责 |
| --- | --- |
| `apps/wallpaper-flutter` | 跨平台桌面客户端（[目录说明](apps/wallpaper-flutter/README.md)） |
| `apps/wallpaper-cli` | 无界面命令行工具，用于图库索引、显示器切换与规则控制 |
| `crates/` | Rust 核心工作区（存储、平台驱动、插件宿主与 FFI 桥接） |
| `plugins/` | 17 个官方插件源码与模板（16 个内置插件与 1 个界面示例） |
| `platform-drivers/` | 各平台原生壁纸驱动辅助程序与集成测试 |

更多技术文档：[系统架构](docs/ARCHITECTURE.md) · [桌面行为规范](docs/DESKTOP.md) · [平台驱动协议](docs/PLATFORM_DRIVERS.md) · [插件开发指南](docs/PLUGIN_DEVELOPMENT.md) · [同步协议](docs/SYNC.md)。

</details>

<details>
<summary>从源码构建</summary>

需要 Rust、Python 3.11+ 与 Flutter（CI 通过 `scripts/prepare_flutter_sdk.py` 固定为 `3.50.1`）。

```bash
# 1. 运行契约检查与 Rust 工作区检查
python scripts/check.py contracts
python scripts/check.py rust

# 2. 构建 Rust FFI 动态库、内置插件与原生驱动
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

</details>

---

<p align="center">
  <a href="CONTRIBUTING.md">参与贡献</a>
  ·
  <a href="SECURITY.md">安全反馈</a>
  ·
  <a href="LICENSE">MPL-2.0 许可证</a>
  ·
  <a href="TRADEMARKS.md">商标声明</a>
</p>

<p align="center">
  <img alt="for Vespera" src="assets/readme/for-vespera.webp" width="100%" />
</p>
