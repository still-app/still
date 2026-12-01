# Still Super Resolution

In a source checkout, the 2026-11-24 local enhancement research is documented in
`RESEARCH.zh-CN.md` and `DESIGN.zh-CN.md` alongside this file. These source-only
documents and `research/` developer tools are not included in the installed
package and are not a registered or accepted replacement backend.
GPT Image is a visual reference only. Current neural quality remains experimental.

Optional image enhancement plugin, API 1.6. Install the package directory from
`dist/plugins/org.wallpaper.processor.super-resolution` on the Plugins page.
It ships without models or a native inference runtime. Configure **Plugins →
Still Super Resolution**, test the selected backend, then turn on the plugin on
the Plugins page. Its available modes appear in screen adaptation and rotation
rules.

## Execution paths

- **CPU spatial algorithms:** pure Rust interpolation, edge-adaptive scaling and
  sharpening, without models, GPU inference or generated scene detail. This is
  ready for explicit activation without a download. It is algorithmic scaling,
  not neural restoration or generative outpainting. No local backend currently
  supplies a generative outpainting model; unsupported modes stay hidden and
  direct requests fail instead of synthesizing blurred/warped texture margins.
  Settings use the generic names spatial, illustration and texture-preserving
  enhancement. Historical saved IDs containing `fsr1`, `anime4k` and `cas` remain
  compatible; these custom CPU pipelines do not claim equivalence with complete
  upstream FSR, Anime4K or CAS implementations.

- **Online models:** explicitly download the pinned Real-ESRGAN NCNN 20220424
  archive (45–52 MB), including photo and illustration x4 models. Windows x64,
  Linux x64 and macOS Intel archives are declared. Local inference requires a
  working Vulkan device and drivers. The compatibility test runs the selected
  model on a synthetic image; installing an archive alone does not prove GPU
  compatibility. ARM and CPU inference are not provided by these archives.
- **Local model:** import matching Real-ESRGAN x4 NCNN text `.param` and `.bin`
  files. The host checks the NCNN header, file limits, and fingerprints, copies
  both into portable storage, and tests real inference before enabling. The
  runtime still needs preparation. ONNX, PTH and Safetensors are unsupported.
- **API:** explicitly choose a local, LAN or HTTPS AUTOMATIC1111 service,
  its neural upscaler, and optionally an Authorization header (`Basic …` or
  `Bearer …`). HTTP is restricted to local/private IPs and `.local` hosts.
  The capability test reads `/sdapi/v1/upscalers`, `/sdapi/v1/sd-models` and
  `/openapi.json`. Requests do not follow redirects. Credentials live in the
  portable plugin credential table and are never returned by inspection.
  For outpainting, explicitly select a checkpoint advertised as inpainting in
  the returned model list. Its title is sent as a per-request model override.
  A generic img2img route alone does not enable the mode.

**Enhance with blurred background** restores an undersized foreground before
composing a backdrop at each display's native pixel dimensions. Already adequate
originals skip neural upscaling. **Enhance and AI outpaint** additionally uses
`/sdapi/v1/img2img` with a real missing-region mask and an inpainting model.
This mode is exposed only for API execution with outpainting explicitly enabled.
It never substitutes mirrored, stretched or blurred margins for generation.
Generation quality, seams, model suitability and server memory depend on the
selected model; test representative images before using automatic rotation.

Original image files and source metadata remain unchanged. Derived images and
their processing records use the resolved cache category's `enhanced/<plugin-id>`;
composition outputs use its `processed` directory. The cache identity includes
original content, selected model/backend, plugin resources, target and mode.
The preview's Original/Processed switch compares actual source and output files.

The default execution path is CPU spatial enhancement. Existing saved backend
and model choices are preserved. On neural paths the default strength mixes
25% neural restoration with 75% source sampling.
It adds no synthetic grain, but the NASA comparison showed that this setting
retains compression artifacts. It has not passed the requested visual quality
standard; the research design evaluates models and texture behavior separately.
Strength is adjustable during setup; zero skips neural upscaling entirely.
Outpainting instructions request the source's own lighting, color and texture,
with a feathered overlap around the protected source. Actual continuity and
texture retention require visual acceptance with the selected model.

## Lifetime and resources

Models are in the resolved data directory under `models/<plugin-id>`; native
resources use `runtimes/<plugin-id>/<archive-sha256>`. Portable mode keeps these
in its data root; system mode respects the resolved platform data/cache paths.
Downloads verify SHA-256 before bounded, traversal-safe extraction and atomic
installation. Runtime files are checked against the checksum-pinned original
archive before execution; a mutable integrity record is not the authority. Native commands receive arguments directly, without
a shell, and use overlapping tiles to bound allocations. Input/output is limited
to 32 megapixels and 16384 pixels per edge. A single pass enhances up to x4;
remaining space uses the selected composition mode.

Tasks run away from the UI, report stage/progress where the backend provides it,
and can be cancelled. Local cancellation kills and waits for the child process.
Each task releases its model/GPU memory by exiting; disabling the plugin cancels
active work and prevents queued renders from starting. Disabled plugins never
download or start inference. Preparing a disabled plugin is an explicit user
action. Cancelling an API request closes the connection; the remote server may
continue its computation. Still does not interrupt other users' shared jobs.
There is no automatic local-to-cloud fallback.
Native inference uses one processing worker, bounded tiles, an OpenMP thread
limit and below-normal Windows process priority. Adequate originals skip
restoration, and the same prepared result is reused by preview and application.

## Upstream and validation

Runtime and model provenance: [Real-ESRGAN release v0.2.5.0](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.2.5.0),
[NCNN CLI source](https://github.com/xinntao/Real-ESRGAN-ncnn-vulkan),
[Real-ESRGAN BSD-3-Clause license](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE),
[NCNN BSD-3-Clause license](https://github.com/Tencent/ncnn/blob/master/LICENSE.txt).
Retain upstream notices when redistributing native resources. This package
downloads original archives from their publisher instead of redistributing them.
API payloads follow [AUTOMATIC1111 API models](https://github.com/AUTOMATIC1111/stable-diffusion-webui/blob/master/modules/api/models.py).

The plugin is experimental pending representative AMD, Linux,
macOS and physical multi-display acceptance. Windows Intel integrated and NVIDIA
discrete GPU execution have been exercised. Repository audit records distinguish
real backend execution from fixture tests and environments awaiting validation.


## Backend and hardware boundaries

| Execution | Windows | Linux | macOS | Compute / generation |
| --- | --- | --- | --- | --- |
| CPU spatial algorithms | Native Rust (x86_64 & ARM64) | Native Rust (x86_64 & ARM64) | Native Rust (Intel & Apple Silicon) | Multi-core CPU threads; zero-config fallback; no generative outpainting |
| Portable neural runtimes | `StillData/runtimes/*` | `StillData/runtimes/*` | `StillData/runtimes/*` | Extensible Desktop GPU / Apple Silicon / CPU runtimes (NCNN, ONNX Runtime, OpenVINO, CoreML) with automatic fallback |
| Downloaded/imported NCNN | x86_64 package | x86_64 package | Intel & Apple Silicon (Rosetta 2) | Requires a working Vulkan GPU; model probe must succeed |
| Configured API | Explicit service | Explicit service | Explicit service | Service-managed hardware; inpaint checkpoint plus declared route required for generation |

Hardware discovery enumerates local CPU, Desktop GPU (NVIDIA/AMD/Intel), and
Apple Silicon capabilities across Windows, Linux, and macOS (`x86_64` and `arm64`)
without failing when Vulkan or specialized accelerators are absent. In `Auto`
accelerator mode, Still prefers the highest-capability verified portable runtime
matching GPU → CPU and falls back cleanly to the built-in multi-core Rust spatial
engine so local enhancement works out of the box on every device. API capability
detection and HTTP fixtures do not establish the image quality of a user's remote
service.
