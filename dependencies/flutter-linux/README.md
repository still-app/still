# Pinned Linux Flutter dependency

This directory owns the Linux embedder shutdown dependency. `lock.json` pins
the Flutter framework, matching engine/content revisions, depot_tools and GN
Release configuration. `source-files.json` authenticates the upstream inputs;
`patched-files.json` authenticates the complete modified source files. The
source changes are in `lifecycle.patch`. The regular Flutter SDK is an input
and is never patched in place.

Build on Linux x86_64 with GTK3/GL development dependencies, Git, Python3,
Ninja, binutils and the ordinary matching Flutter SDK installed:

```sh
python3 scripts/build_linux_flutter.py \
  --sdk /opt/flutter --output /tmp/still-gtk-gn --jobs 4
```

The first build synchronizes Chromium/Dart/Skia dependencies using the pinned
depot_tools. Sources, bootstrap tools, caches and output remain under the
separate output directory. Allow several gigabytes of downloads and tens of
gigabytes of free space. `--prepare-only` stops after source preparation.

The result is `overlay/lib/libflutter_linux_gtk.so` plus the matching public
headers and Flutter license. It is the complete monolithic **Release AOT**
engine/GTK library. The build rejects a second engine dependency, a missing
public shutdown symbol, a JIT runtime or mismatching source hashes.
`overlay/verification.json` records revisions, source/artifact SHA256 hashes,
GN arguments and dependency revisions. Debug symbols are kept outside the
distributable overlay, in `symbols/`, for deterministic race verification.

CMake and other consumers can verify a local result without downloading,
preparing sources or compiling anything:

```sh
python3 scripts/build_linux_flutter.py --verify-overlay /tmp/still-gtk-gn/overlay
```

This checks the locked revisions and Release GN arguments, current patch/source
hashes, the complete artifact set and each file's size/SHA256, matching public
headers, exported APIs, direct library dependencies and the actual AOT runtime.
The public read-only `fl_engine_runs_aot_compiled_dart_code()` probe queries the
engine's own proc table before GTK initialization; it loads no second engine.

## Shutdown ownership

The upstream engine's GTK forced disposal could clear a renderer's frame mutex
and task runner while its raster presentation still used them. Retaining only
the `FlView` was insufficient because forced disposal also cleared its renderer
field. The dependency corrects ownership for the whole presentation resource
group: the admitted callback retains its view, the view retains its renderer
through finalization, and the renderer retains its frame/compositor, engine,
task runner and mutex through finalization. The last callback reference is
returned to GTK's main loop so GTK object finalization stays on that thread.
Subsurface unrealize continues to synchronize its surface teardown with the
frame mutex.

Accessibility announcements follow the same renderable ownership contract:
`fl_engine_get_renderable` returns a full reference, released after the
announcement or an early return. Otherwise an announcement retains a disposed
view, its renderer and the final engine reference indefinitely. Native
regressions verify repeated announcements release the view through finalization
and reject non-view renderables without retaining them.

The added public operation is:

```c
gboolean fl_engine_shutdown(FlEngine* engine, GError** error);
```

Call it on the engine's original GTK/platform thread while its views still
exist. It synchronously shuts down and joins the engine, closes the task
runner's admission, and leaves the engine GObject and view-removal bookkeeping
valid for ordinary subsequent GTK disposal. Success is idempotent. A failure
returns `FALSE` and preserves the engine handle; the caller must retain the
views and data-session ownership. This is terminal shutdown, not hot restart.

Runner integration has one ordered ownership path:

1. Successfully drain Dart/application work and close native work producers.
2. Keep the application hold and data-root lease alive.
3. Call `fl_engine_shutdown` for every live engine; on any failure, retain the
   windows/root and report failure without destroying the views.
4. Only after all engines have joined, destroy GTK windows/views.
5. Continue the GTK loop until engine weak notifications complete; only then
   quit the application and release the data-root owner.

Do not call `g_object_run_dispose(engine)` as a substitute, stop the GTK loop
before weak notifications, load a second engine VM, or introduce sleeps as a
shutdown barrier. Runner changes belong to its single integration owner.

## Local accessibility ownership

The GTK view and Flutter semantics root share a process. The upstream
`AtkSocket`/`AtkPlug` connection nevertheless routes plug geometry back through
AT-SPI DBus. On AT-SPI 2.46 a `Component.GetExtents` request waits for another
request on the same GTK thread, blocking the interface for about 25 seconds.
Reading labels alone does not expose this failure.

The same authenticated `lifecycle.patch` replaces that IPC connection with a
local ATK container/root relationship. The container owns its child; the root
holds a weak parent and detaches when the container is destroyed. Geometry
delegates to the real GTK accessible in the requested coordinate space. Hit
testing follows Flutter's hit-test order, independently of reading order.
Semantics, actions and announcements remain enabled. No runner virtual-table
patch or additional engine instance is involved.

Native regressions cover parent/index/role, geometry delegation, overlapping
children in hit-test order, and retained roots after their owner is destroyed.
Run the existing `flutter_linux_unittests` with
`--gtest_filter=FlViewAccessibleTest.*:FlAccessibleNodeTest.*:FlAccessibilityHandlerTest.*`.
Real AT-SPI geometry, mapped-window movement/resizing, and actions require a
live desktop session test on X11 or Wayland.

## Desktop settings fallback

A DBus proxy can be constructed even when no desktop portal owns its service
name. The upstream settings client treated that empty proxy as a working
backend, leaving text scaling at 1.0 instead of reading the desktop's GSettings.
The patch selects the existing GSettings fallback when there is no portal owner
or no supported setting can be read. A working portal with only some optional
keys remains active, including its live setting-change signals.

The isolated-bus regressions exercise absent ownership, failed reads, partial
valid settings, live changes, and receiver destruction, including text-scaling
verification at 1.0× and 2.0× across LTR and RTL interfaces.

## Acceptance

The integrated Release application has been verified against held raster
presentations during Quit, repeated resize/Quit cycles, failed Dart drain with
process/root retention, retry recovery, and clean root reacquisition by a fresh
process after exit. This lock and overlay currently support **Release only**;
matching Debug/Profile overlays are not provided. Preserve the unstripped
build/symbol file in `symbols/` for debugger verification without adding timing
gates to production code.
