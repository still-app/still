# Still Source Frequency

Adjust how often each configured source appears in the mixed home gallery.
Weights range from 1 to 10; 4:1 yields approximately four pictures from the
first source for every one from the second when both have buffered pictures.
Sources without a custom weight use 1. Temporarily exhausted sources are
skipped, so the gallery continues to load from available sources.

An image may belong to several real source instances, for example when the
same file is also indexed by a local folder. It participates in each member
source's queue but appears only once in the gallery. Removing a membership
removes that source's influence on the image; image identity and original
source information remain unchanged. Membership lists take precedence over
the older single-source field. Hosts that send only that field remain
compatible.

The plugin runs entirely in isolated Wasm, with no network or filesystem
access. It orders existing candidates and keeps smooth weighted round-robin
credits between appended batches. It does not copy images, repeat downloads,
or move pictures already displayed. Disabling it restores the basic gallery
mix and preserves saved weights.

Only sources with remaining buffered images keep scheduling credits. A
source that runs out releases its turn immediately and rejoins without old
scheduling debt when more images arrive. Equivalent input and continuation
produce the same order, including when membership lists contain duplicates
or use a different order.

Scope: mixed home gallery only. Filtered galleries and wallpaper rotation do
not use these weights in this version. Source availability and download rules
remain controlled by each source and the host.

Enable the plugin from its card in Plugins, then adjust instance weights in
the Sources page. The instance list follows the current library automatically;
disabled sources remain visible with their saved weights. Configuration,
activation and conflict detection use the same capability store as existing
installations. Upgrading preserves previous weights and activation.

Package: `plugin.toml`, `plugin.wasm`, `logo.png`, `README.md`; API 1.11.0.
