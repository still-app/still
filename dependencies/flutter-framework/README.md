# Pinned Flutter framework dependency

This is a backport of upstream Flutter PR [193372](https://github.com/flutter/flutter/pull/193372)
onto the exact SDK in `lock.json`. It prevents serialization of detached
OverlayPortal traversal subtrees and synchronizes their dirty updates. It does
not replace the engine or repair an already corrupted native accessibility tree.
Application validation and remaining platform coverage are tracked in the
[implementation audit](../../docs/AUDIT.md).

Supply an already installed, unpatched Flutter 3.50.1 SDK with its matching
engine and Dart cache. Preparation is offline and requires Python 3.11+ and Git:

```powershell
python scripts/prepare_flutter_sdk.py --sdk C:/SDK/flutter --output C:/SDK/still-flutter
$env:PATH = "C:/SDK/still-flutter/bin;" + $env:PATH
flutter --version
python scripts/prepare_flutter_sdk.py --verify C:/SDK/still-flutter
```

On Linux/macOS use `python3` and `export PATH=/path/to/still-flutter/bin:$PATH`.
The same preparation command verifies and reuses an existing matching output.
Use the prepared SDK consistently for tests and application builds.
The first Flutter invocation can resolve the tool's own pub dependencies using
the normal Flutter cache and network configuration.

The script never patches the input SDK. It checks the fixed Git revision,
framework input hashes, engine revision/content hash, Dart version and license;
then checks out a separate repository with Windows long paths enabled. Cache
files are ordinary copies, without shared writable junctions or hardlinks.
Input/output overlap and nonempty unknown outputs are rejected. A failed
preparation leaves its separate output for inspection; choose a fresh empty
output after correcting the failure.

The receipt records source and patched file SHA256 values and a content digest
of immutable cached Dart and platform artifacts. Reuse checks actual patched
files, other tracked source modifications, version metadata and these cache
bytes. Generated Flutter tool snapshots, stamps and runtime lock/version-check
files are not artifact inputs; normal first-use tool initialization is allowed.
The engine identity is checked independently. Downloading extra SDK artifacts
later changes the digest:
prepare a fresh output from an input containing the needed artifacts.

`semantics.patch` is the complete upstream commit, including production changes
and its two serialized-update regression tests. File hashes in `lock.json` use
LF-normalized content to accommodate a matching Windows SDK extracted with
CRLF; the receipt additionally records the actual input/output byte hashes.

Flutter and this upstream patch retain Flutter's **BSD-3-Clause** license, not
Still's project license. The original `LICENSE` is retained in every prepared
SDK and authenticated by the lock. Source and binary redistribution must retain
the upstream notices and disclaimer; see the prepared SDK's `LICENSE` and
upstream [license](https://github.com/flutter/flutter/blob/ae9b586f34a8443573f82ef57c3bf914a908cbf7/LICENSE).
