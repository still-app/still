# Still Brand Identity Guide

The Still identity pairs a single-stroke italic *Still* wordmark with four
straight terminal stroke extensions (`S` left baseline, `l` right baseline,
`t` ascender, `l` descender) on a deep graphite squircle (`#1E2328`) and quiet
light or dark surfaces.

## Asset Selection

| Placement | Asset | Usage |
| --- | --- | --- |
| Desktop launcher, download card, large identity | `still-app-icon.png` | Deep graphite squircle with warm alabaster italic *Still* at 96 px and above (master up to 1024 px) |
| Web header, footer, login, light app navigation | `still-wordmark-light.png` | 96 px wide minimum; prefer 120–150 px; preserve `1248:713` ratio |
| Dark Dock, dark navigation, dark documentation | `still-wordmark-dark.png` | Explicit dark-surface variant; full-bleed `BoxFit.cover` inside the idle Dock |
| Favicon, title bar, small launcher, Windows tray | `still-micro.svg` or generated 16–64 px PNGs | Optical italic `S` with horizontal baseline extension on a `#1E2328` tile |
| macOS menu bar and symbolic Linux tray | `still-symbolic.svg` / native template assets | Single host-supplied color; no tile background |
| Social previews | `share-en.png`, `share-zh.png` | `1200 × 630` localized Open Graph cards |

The `native/` directory contains multi-resolution Windows `.ico` and macOS `.icns`
containers; `icons/` provides standard PNG sizes for Linux and web manifests.

## Palette

| Role | Hex |
| --- | --- |
| Alabaster (dark-surface ink) | `#F6F3EC` |
| Charcoal (light-surface ink) | `#1E2226` |
| Graphite (app icon & Dock surface) | `#1E2328` |
| Gallery paper (light surface) | `#F5F2EB` |
| Warm accent | `#785C31` |

## Exporting & Verifying Assets

From the repository root:

```bash
node scripts/prepare_brand.mjs
node scripts/prepare_brand.mjs --check
python scripts/check_brand_resources.py
```

The exporter writes web assets, Flutter assets, Windows ICO frames, macOS
icon-set PNGs/ICNS and template tray assets, Linux icons, documentation logos,
and Keycloak theme assets, recording SHA-256 checksums in `manifest.json`.
