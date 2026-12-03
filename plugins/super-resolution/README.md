# Still Super Resolution

Optional API 1.6 image-enhancement plugin (`org.wallpaper.processor.super-resolution`). Configure **Plugins → Still Super Resolution**, run a backend compatibility check, and enable the plugin to expose enhancement modes in display adaptation and automation rules.

## Execution Backends

- **CPU spatial algorithms**: Multi-core Rust edge-adaptive scaling and sharpening (`spatial`, `illustration`, and `texture-preserving` modes; compatible with legacy `fsr1`/`anime4k`/`cas` preset IDs). Works offline out of the box with no model downloads. Performs algorithmic scaling rather than neural restoration or generative outpainting.
- **Online Real-ESRGAN NCNN models**: Downloads verified pinned [Real-ESRGAN NCNN 20220424](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0) archives (45–52 MB) for Windows x64, Linux x64, or macOS Intel with photo and illustration `x4` models. Local NCNN inference requires a working Vulkan device and driver; unsupported hosts fall back cleanly without failing.
- **Local NCNN model import**: Import matching Real-ESRGAN `x4` NCNN `.param` and `.bin` pairs. Still validates headers, file bounds, and SHA-256 fingerprints before testing inference. (`ONNX`, `.pth`, and `.safetensors` weights require an external compatible runtime or API backend.)
- **AUTOMATIC1111 API**: Connect to an explicit local, LAN (private/RFC1918/`.local` HTTP allowed), or HTTPS AUTOMATIC1111 instance with optional `Basic` or `Bearer` credentials stored in Still's encrypted/private credential table. Inspects `/sdapi/v1/upscalers`, `/sdapi/v1/sd-models`, and `/openapi.json` without following redirects.

### Outpainting & Composition

- **Enhance with blurred background**: Upscales undersized foreground images before composing at each display's native pixel dimensions. Images already meeting target dimensions skip neural upscaling.
- **Enhance and AI outpaint**: Available only when connected to an API backend with an explicitly selected inpainting checkpoint via `/sdapi/v1/img2img` and a true missing-region mask. Still never substitutes stretched or mirrored margins for generative outpainting.

## Caching & Resource Limits

- Original images and source metadata are never modified.
- Enhanced results are cached under the resolved cache directory (`enhanced/<plugin-id>`) keyed by content hash, backend/model, runtime fingerprint, target dimensions, and mode.
- Downloaded models and runtimes live under `models/<plugin-id>` and `runtimes/<plugin-id>/<archive-sha256>` in Still's resolved data root, verified by SHA-256 before extraction.
- Bounds: up to `32 MP` / `16384 px` per edge, `x4` single-pass scale, tiled NCNN execution with bounded worker/OpenMP threads and below-normal Windows process priority. Cancelling terminates local child processes cleanly and releases GPU/model memory immediately; disabled plugins never download or run inference.

## Hardware & Platform Support

| Backend | Windows | Linux | macOS | Notes |
| --- | --- | --- | --- | --- |
| CPU spatial scaling | Native Rust (`x86_64`, `arm64`) | Native Rust (`x86_64`, `arm64`) | Native Rust (`Intel`, `Apple Silicon`) | Zero-config default on all targets |
| Portable neural runtimes | `StillData/runtimes/*` | `StillData/runtimes/*` | `StillData/runtimes/*` | Extensible GPU / Apple Silicon / CPU slots (NCNN, ONNX Runtime, OpenVINO, CoreML) |
| NCNN Vulkan package | `x86_64` | `x86_64` | `Intel` (`Rosetta 2` on Apple Silicon) | Requires working Vulkan device; tested before activation |
| Remote API | Explicit service | Explicit service | Explicit service | Required for generative outpainting checkpoints |

In `Auto` mode, Still selects the highest-capability verified local backend (GPU → CPU) and falls back to the built-in multi-core Rust spatial engine so enhancement works on every machine without external setup.

## Upstream Licenses & References

- [Real-ESRGAN Release v0.2.5.0](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0) ([BSD-3-Clause](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE))
- [Real-ESRGAN NCNN Vulkan](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan) & [Tencent NCNN](https://github.com/Tencent/ncnn/blob/master/LICENSE.txt) (BSD-3-Clause)
- [AUTOMATIC1111 API Models](https://github.com/AUTOMATIC1111/stable-diffusion-webui/blob/master/modules/api/models.py)

Retain upstream notices when redistributing optional native runtime packages.
