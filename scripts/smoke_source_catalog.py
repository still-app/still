#!/usr/bin/env python3
"""Verify installed source packages through the desktop ABI with real images.

Retains an isolated --root for inspection. Never modifies the user's library.
Optional official API connections need applicable provider authorization.
Public-feed connections are tested as declared by the installed package.
--credentials points
to a private JSON object keyed by source name, containing secret_values maps.
No credential values are printed or written to the report.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import re
import time
from pathlib import Path

from smoke_sources import Bridge, ROOT

CONFIGS = {
    "bing": {"market": "en-US", "quality": "1920x1080"},
    "nasa-apod": {"history_days": 30},
    "google-earth-view": {},
    "wallhaven": {"query": "landscape", "purity": "100", "categories": "100"},
    "artstation": {"artist": "https://www.artstation.com/raphael-lacoste.rss"},
    "mediarss": {"feed_url": "https://www.nasa.gov/feeds/iotd-feed/"},
    "local-folders": {},
    "unsplash": {},
    "reddit": {},
}


def retry(action):
    deadline = time.monotonic() + 300
    while True:
        try:
            return action()
        except RuntimeError as error:
            if not str(error).startswith("source_deferred:") or time.monotonic() >= deadline:
                raise
            time.sleep(min(60, int(str(error).split(":")[1]) / 1000 + .1))


def probe(name: str, library: Path, root: Path, credentials: dict) -> dict:
    result = {"source": name, "status": "failed", "pages": []}
    started = time.monotonic()
    try:
        bridge = Bridge(library, root / name)
        plugin_id = f"org.wallpaper.source.{name}"
        bridge.source("install_plugin", package=str(ROOT / "dist/plugins" / plugin_id))
        instance = bridge.source("create_instance", plugin_id=plugin_id, name=name)
        entry = bridge.source("list_instances")[0]
        config = {**CONFIGS[name], **credentials.get("config", {})}
        if name == "local-folders":
            bridge.source("set_plugin_enabled", plugin_id=plugin_id, enabled=True)
            report = bridge.source("add_folder", instance_id=instance,
                                   path=str(ROOT / "apps/wallpaper-flutter/test/fixtures/images"))
            assert report["indexed"] > 0, report
            result.update(status="passed", indexed=report["indexed"])
            return result
        content = entry["contents"][0]["id"]
        assert entry["contents"][0]["config"] == {}, "New content must inherit source settings"
        bridge.source("save_instance", id=instance, name=name, enabled=True, use_proxy=False,
                      config=config, secret_values=credentials.get("secret_values", {}))
        bridge.source("set_plugin_enabled", plugin_id=plugin_id, enabled=True)
        cursor = None
        seen = set()
        for _ in range(4 if name == "bing" else 2):
            page = retry(lambda: bridge.source("preview", instance_id=instance, content_id=content,
                                               cursor=cursor, limit=4 if name == "bing" else 2))
            ids = {item["id"] for item in page["items"]}
            assert not ids.intersection(seen), "Pagination repeated image identities"
            seen.update(ids)
            imported = reused = 0
            while True:
                report = retry(lambda: bridge.source("import", instance_id=instance, content_id=content,
                                                      preview_token=page["preview_token"], quality="space_saver"))
                assert not report["failed"], report["failed"]
                imported += report["imported"]
                reused = report["reused"]
                if not report.get("retryAfterMs"):
                    break
                time.sleep(min(60, report["retryAfterMs"] / 1000 + .1))
            repeated = retry(lambda: bridge.source("import", instance_id=instance, content_id=content,
                                                   preview_token=page["preview_token"], quality="space_saver"))
            assert repeated["imported"] == 0 and repeated["reused"] == len(ids), repeated
            result["pages"].append({"items": len(ids), "imported": imported, "reused": reused,
                                    "next_cursor": page.get("next_cursor")})
            cursor = page.get("next_cursor")
            if cursor is None:
                break
        assert seen, "No usable images"
        if name == "bing":
            assert len(seen) > 8 and cursor is None, "Bing stopped before its final window"
        # Reopen the portable database and verify actual decoded files, not just metadata.
        assets = Bridge(library, root / name).request("snapshot")["assets"]
        assert len(assets) == len(seen), (len(assets), len(seen))
        for asset in assets:
            assert asset["width"] > 0 and asset["height"] > 0
            assert Path(asset["local_path"]).stat().st_size > 1000
            assert asset["metadata"]["source_instance_id"] == instance
        bridge.source("save_instance", id=instance, name=name, enabled=False, use_proxy=False, config={})
        try:
            bridge.source("preview", instance_id=instance, content_id=content, limit=1)
        except RuntimeError as error:
            assert "disabled" in str(error), error
        else:
            raise AssertionError("Disabled source still fetched")
        result.update(status="passed", images=len(assets), bytes=sum(Path(a["local_path"]).stat().st_size for a in assets))
    except Exception as error:
        # Provider responses and configuration may contain secrets; keep failure
        # reports limited to the exception type. Full diagnostics stay in the app.
        result["error"] = type(error).__name__
        if match := re.search(r"HTTP(?: status)? (\d{3})", str(error)):
            result["http_status"] = int(match[1])
        if isinstance(error, AssertionError):
            result["assertion"] = str(error)[:300]
    finally:
        result["seconds"] = round(time.monotonic() - started, 2)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", required=True, type=Path)
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--credentials", type=Path)
    parser.add_argument("--source", action="append", choices=CONFIGS)
    args = parser.parse_args()
    args.root.mkdir(parents=True, exist_ok=False)
    credentials = json.loads(args.credentials.read_text(encoding="utf-8")) if args.credentials else {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        tasks = [pool.submit(probe, name, args.library.resolve(), args.root.resolve(), credentials.get(name, {}))
                 for name in (args.source or CONFIGS)]
        results = []
        for future in concurrent.futures.as_completed(tasks):
            result = future.result()
            results.append(result)
            print(json.dumps(result), flush=True)
    (args.root / "report.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    if any(result["status"] == "failed" for result in results):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
