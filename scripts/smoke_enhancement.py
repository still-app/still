#!/usr/bin/env python3
"""Exercise an installed enhancement package through the real native ABI.

Uses a scratch data root. --prepare downloads the declared runtime explicitly.
API mode requires an existing AUTOMATIC1111 service; no mock is a quality test.
"""
import argparse
import concurrent.futures
import ctypes
import hashlib
import json
from pathlib import Path
import time

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = "org.wallpaper.processor.super-resolution"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=Path, required=True)
    parser.add_argument("--root", type=Path, required=True, help="Scratch root, never your live profile")
    parser.add_argument("--image", type=Path, required=True)
    parser.add_argument("--prepare", action="store_true")
    parser.add_argument("--builtin", action="store_true", help="Test CPU spatial scaling and rejection of non-generative outpaint")
    parser.add_argument("--api", help="Explicit AUTOMATIC1111 URL")
    parser.add_argument("--upscaler", default="R-ESRGAN 4x+")
    parser.add_argument("--outpaint", action="store_true")
    parser.add_argument("--inpaint-model", default="", help="Checkpoint title from the selected API's model list")
    parser.add_argument("--cancel", action="store_true", help="Exercise cancellation of a second uncached render")
    args = parser.parse_args()
    from PIL import Image, ImageChops, ImageStat

    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    library = ctypes.CDLL(str(args.library.resolve()))
    library.still_core_request.argtypes = [ctypes.c_char_p]
    library.still_core_request.restype = ctypes.c_void_p
    library.still_core_string_free.argtypes = [ctypes.c_void_p]

    def call(operation, **arguments):
        pointer = library.still_core_request(json.dumps(dict(operation=operation, root=str(root), **arguments)).encode())
        try:
            response = json.loads(ctypes.string_at(pointer))
        finally:
            library.still_core_string_free(pointer)
        if not response["ok"]:
            raise RuntimeError(response["error"])
        return response.get("value")

    def enhance(action, **arguments):
        return call("image_enhancement", plugin_id=PLUGIN, action=action, **arguments)

    evidence = {"environment": "native ABI", "root": str(root), "api": bool(args.api), "builtin": bool(args.builtin)}
    call("sources", command="install_plugin", package=str(ROOT / "dist/plugins" / PLUGIN))
    # A packaged/ready CPU backend must still require explicit activation.
    call("set_setting", key="image_processing.preferences", value=json.dumps({"activated": [], "disabled": []}))
    try:
        call("render_image", plugin_id=PLUGIN, option="upscale-blur",
             input=str(root / "not-opened.png"), width=320, height=180)
        raise AssertionError("Unactivated plugin executed")
    except RuntimeError as error:
        assert "disabled" in str(error).lower(), str(error)
    evidence["inactive"] = "render rejected before reading input"
    call("set_setting", key="image_processing.preferences", value=json.dumps({"activated": [PLUGIN], "disabled": []}))
    if not args.builtin:
        config = dict(execution="api" if args.api else "download", model="realesrgan-x4plus",
                      endpoint=args.api or "", upscaler=args.upscaler, outpaint=args.outpaint, prompt="", inpaint_model=args.inpaint_model)
        enhance("configure", config=config)
        if args.prepare:
            enhance("prepare")
    else:
        enhance("configure", config=dict(execution="builtin", model="builtin-auto"))
        inspected = enhance("inspect")
        assert inspected["builtin_ready"] is True, inspected
        assert "upscale-outpaint" not in inspected["available_options"], inspected
        assert inspected["inference_kind"] == "spatial_algorithm", inspected
    evidence["probe"] = enhance("api_probe" if args.api else "probe")
    inspected = enhance("inspect")
    evidence["backend"] = inspected["backend"]
    evidence["inference_kind"] = inspected["inference_kind"]
    evidence["supported_modes"] = inspected["available_options"]
    evidence["unsupported_reason"] = inspected.get("unsupported_reason")
    if not args.api:
        assert inspected["outpaint_available"] is False, inspected
        assert "upscale-outpaint" not in evidence["supported_modes"], inspected
        try:
            call("render_image", plugin_id=PLUGIN, option="upscale-outpaint",
                 input=str(root / "not-opened.png"), width=320, height=180)
            raise AssertionError("Non-generative backend accepted AI outpainting")
        except RuntimeError as error:
            assert "generative outpainting" in str(error).lower(), str(error)
        evidence["local_outpaint"] = "unsupported; direct request rejected before reading input"
    source = root / "original.png"
    image = Image.open(args.image).convert("RGB")
    image.thumbnail((320, 200) if args.builtin else (192, 128))
    image.save(source)
    original = hashlib.sha256(source.read_bytes()).hexdigest()
    width, height = image.size[0] * 2, image.size[1] * 2
    mode = "upscale-outpaint" if args.outpaint and args.api else "upscale-blur"
    if mode == "upscale-outpaint":
        assert mode in evidence["supported_modes"], "Selected API does not declare generative outpainting"
        width += 133  # Real mask extension + multiple-of-eight edge case.
    render_args = dict(plugin_id=PLUGIN, option=mode, input=str(source), width=width, height=height)
    started = time.monotonic()
    result = call("render_image", **render_args)
    evidence["first_seconds"] = round(time.monotonic() - started, 3)
    output = Image.open(result["path"]).convert("RGB")
    assert output.size == (width, height), output.size
    started = time.monotonic()
    repeated = call("render_image", **render_args)
    evidence["cached_seconds"] = round(time.monotonic() - started, 3)
    assert repeated["path"] == result["path"]
    assert hashlib.sha256(source.read_bytes()).hexdigest() == original
    difference = ImageStat.Stat(ImageChops.difference(output, image.resize(output.size, Image.Resampling.LANCZOS))).mean
    assert max(difference) > 0.01, "Output should differ from the plain Lanczos baseline; this does not establish neural quality"
    evidence.update(output=result["path"], size=output.size, difference_from_lanczos_mean=difference, original_preserved=True)
    if args.builtin:
        assert not (root / "runtimes").exists(), "Built-in mode must not create runtimes/"
    elif not args.api:
        # Import the same model through the public import route, then run the
        # compatibility probe and actual wallpaper composition again.
        runtime = next((root / "runtimes" / PLUGIN).glob("*/models"))
        enhance("import", param=str(runtime / "realesrgan-x4plus.param"), weights=str(runtime / "realesrgan-x4plus.bin"))
        evidence["import_probe"] = enhance("probe")
        imported = call("render_image", **render_args)
        assert Image.open(imported["path"]).size == (width, height)
        evidence["import_output"] = imported["path"]
    if args.cancel:
        with concurrent.futures.ThreadPoolExecutor() as pool:
            pending = pool.submit(call, "render_image", **dict(render_args, width=width + 8))
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline and not pending.done():
                if enhance("status") is not None:
                    # Wait beyond registration/validation so this exercises
                    # cancellation while the native child is doing real work.
                    time.sleep(1.0)
                    enhance("cancel")
                    break
                time.sleep(0.02)
            try:
                pending.result(timeout=5)
                raise AssertionError("Cancelled task unexpectedly completed")
            except RuntimeError as error:
                assert "cancel" in str(error).lower(), str(error)
        assert enhance("status") is None
        evidence["cancellation"] = "cancelled and native task released"
    call("set_setting", key="image_processing.preferences", value=json.dumps({"activated": [PLUGIN], "disabled": [PLUGIN]}))
    try:
        call("render_image", **render_args)
        raise AssertionError("Disabled plugin executed")
    except RuntimeError as error:
        assert "disabled" in str(error).lower()
    evidence["disabled"] = "render rejected"
    evidence["resources_idle"] = enhance("status") is None
    (root.parent / "result.json").write_text(json.dumps(evidence, ensure_ascii=False, indent=2), encoding="utf8")
    print(json.dumps(evidence, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
