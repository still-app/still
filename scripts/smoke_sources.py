#!/usr/bin/env python3
"""Exercise the installed source ABI against real packages, files, and optional Bing downloads.

Build the bridge and package plugins first. Supply a new --root directory; it is
retained for inspection. --verify reopens that directory in a separate process.
"""

from __future__ import annotations

import argparse
import ctypes
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class Bridge:
    def __init__(self, library: Path, root: Path):
        self.root = str(root.resolve())
        self.library = ctypes.CDLL(str(library.resolve()))
        self.library.still_core_request.argtypes = [ctypes.c_char_p]
        self.library.still_core_request.restype = ctypes.c_void_p
        self.library.still_core_string_free.argtypes = [ctypes.c_void_p]
        self.library.still_core_string_free.restype = None

    def request(self, operation: str, **arguments):
        encoded = json.dumps({"operation": operation, "root": self.root, **arguments}).encode()
        pointer = self.library.still_core_request(encoded)
        if not pointer:
            raise RuntimeError("Bridge returned no response")
        try:
            response = json.loads(ctypes.string_at(pointer))
        finally:
            self.library.still_core_string_free(pointer)
        if not response["ok"]:
            raise RuntimeError(response["error"])
        return response["value"]

    def source(self, command: str, **arguments):
        return self.request("sources", command=command, **arguments)


def verify(bridge: Bridge) -> None:
    instances = bridge.source("list_instances")
    by_name = {entry["instance"]["name"]: entry for entry in instances}
    assert by_name["Saved Bing"]["instance"]["enabled"] is False
    protected = by_name["Protected source"]
    assert protected["configuredSecrets"] == ["access_key"]
    assert "access_key" not in protected["instance"]["config"]
    assert "smoke-placeholder" not in json.dumps(instances)
    assert by_name["Local folders"]["folders"]
    assert bridge.request("snapshot")["assets"]
    print("Verified persisted configuration, disabled state, redacted credentials, and indexed files")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", required=True, type=Path)
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--online", action="store_true")
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.verify:
        verify(Bridge(args.library, args.root))
        return
    args.root.mkdir(parents=True, exist_ok=False)
    bridge = Bridge(args.library, args.root)
    for name in ("bing", "unsplash", "local-folders"):
        bridge.source("install_plugin", package=str(ROOT / f"dist/plugins/org.wallpaper.source.{name}"))
    identifiers = {}
    for plugin, name in (("bing", "Saved Bing"), ("unsplash", "Protected source"), ("local-folders", "Local folders")):
        identifiers[plugin] = bridge.source("create_instance", plugin_id=f"org.wallpaper.source.{plugin}", name=name)
    bridge.source("save_instance", id=identifiers["unsplash"], name="Protected source", enabled=True,
                  use_proxy=False, config={}, secret_values={"access_key": "smoke-placeholder"})
    bridge.source("set_plugin_enabled", plugin_id="org.wallpaper.source.local-folders", enabled=True)
    result = bridge.source("add_folder", instance_id=identifiers["local-folders"],
                           path=str(ROOT / "apps/wallpaper-flutter/test/fixtures/images"))
    assert result["indexed"] > 0
    if args.online:
        bridge.source("set_plugin_enabled", plugin_id="org.wallpaper.source.bing", enabled=True)
        content = next(entry for entry in bridge.source("list_instances") if entry["instance"]["id"] == identifiers["bing"])["contents"][0]
        bridge.source("save_content", instance_id=identifiers["bing"], id=content["id"], name="Bing daily", enabled=True,
                      config={"market": "en-US", "quality": "1920x1080"})
        preview = bridge.source("preview", instance_id=identifiers["bing"], content_id=content["id"], limit=1)
        assert len(preview["items"]) == 1
        result = bridge.source("import", instance_id=identifiers["bing"], content_id=content["id"], preview_token=preview["preview_token"])
        assert result["imported"] == 1 and not result["failed"], result
        asset = next(asset for asset in bridge.request("snapshot")["assets"] if asset["id"] == result["assetIds"][0])
        assert asset["source_item_id"] == preview["items"][0]["id"]
        assert Path(asset["local_path"]).stat().st_size > 1000
        result = bridge.source("import", instance_id=identifiers["bing"], content_id=content["id"], preview_token=preview["preview_token"])
        assert result["reused"] == 1 and result["imported"] == 0
        print(f"Downloaded the previewed Bing image ({asset['width']} x {asset['height']}); repeat import reused the file")
    bridge.source("save_instance", id=identifiers["bing"], name="Saved Bing", enabled=False,
                  use_proxy=False, config={"market": "en-US", "quality": "1920x1080"})
    verify(bridge)
    print(f"Retained smoke data at {args.root.resolve()}")


if __name__ == "__main__":
    main()
