# Still Image Fit

Bundled offline image-adaptation plugin (`org.wallpaper.processor.image-fit`, API `1.4.0`). Runs inside Still's zero-WASI WebAssembly sandbox with no network, filesystem, or OS process access.

## Adaptation Modes

Declares five per-display and fallback fit modes executed by the host's native image compositor:

- **Blurred Backdrop** *(default)*: Centers the sharp foreground at up to the display's native pixel resolution (scaling down cleanly if larger, never blindly upscaling smaller subjects) and fills remaining canvas space with a soft blurred copy of the same image. When an opaque foreground already covers the display, only the sharp layer is rendered; transparent images preserve the blurred layer underneath.
- **Fill**: Scales uniformly to cover the display completely, cropping overflow.
- **Fit**: Scales uniformly so the entire image remains visible inside the display bounds.
- **Stretch**: Stretches independently across width and height to match the display aspect ratio.
- **Original Size**: Renders at native pixel dimensions without scaling.

Original source assets and metadata remain untouched; composed outputs are stored in Still's portable `processed/` cache. Disabling or swapping custom `image_processor` implementations preserves saved per-display mode selections.

## Packaging

```bash
python scripts/package_plugins.py image-fit
```

See [Plugin Development](../../docs/PLUGIN_DEVELOPMENT.md) for the API 1.4 `ImageProcessor` specification.
