# Native desktop widget regressions

Run against a disposable X11 display with a real window manager and the verified
Release Flutter overlay. The test opens two temporary GTK windows, exercises the
production Cairo/GTK implementation, checks actual X11 stacking/input regions,
and closes its windows on normal exit. It does not start the Still app or change
the desktop wallpaper.

From the repository root, for an existing isolated i3 session without compositing:

```sh
python3 scripts/test_linux_widgets.py --display :33 --composited 0 --overlay /work/flutter-overlay
```

Use `--composited 1` only for a session with a running compositing manager. Required
build packages are Clang, pkg-config, GTK3, X11 and Xext development headers. A
missing display or non-X11 backend exits 77; it is not a passing integration run.

The checks include real compositor capability reporting, transparent rounded
Cairo corners and explicit opacity, the intentional opaque fallback, desktop
stacking below normal windows, transitions between all three layer settings,
and click-through input regions. The Cairo checks establish tint and alpha,
not backdrop blur, physical monitor behavior or support for every window manager.
