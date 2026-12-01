"""Check exported icon containers, hashes and optionally a built Windows app."""
import argparse
import ctypes
from ctypes import wintypes
import hashlib
import json
from pathlib import Path
import struct
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--exe', type=Path)
args = parser.parse_args()
folder = ROOT/'assets/brand/system'
manifest = json.loads((folder/'manifest.json').read_text())
for item in manifest['files']:
    file = ROOT/item['path']
    assert hashlib.sha256(file.read_bytes()).hexdigest() == item['sha256'], file
    if file.suffix in ('.png', '.webp'):
        image = Image.open(file)
        image.verify()
sizes = [16,20,24,32,40,48,64,96,128,256]
ico = Image.open(ROOT/'apps/wallpaper-flutter/windows/runner/resources/app_icon.ico')
assert ico.ico.sizes() == {(s,s) for s in sizes}
for size in sizes:
    frame = ico.ico.getimage((size,size)).convert('RGBA')
    expected = Image.open(folder/f'icons/still-{size}.png').convert('RGBA')
    assert frame.tobytes() == expected.tobytes(), size
icns = Image.open(ROOT/'packaging/macos/Still.icns')
for slot in icns.info['sizes']:
    size = slot[0]*slot[2]
    frame = icns.icns.getimage(slot).convert('RGBA')
    expected = Image.open(ROOT/f'apps/wallpaper-flutter/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_{size}.png').convert('RGBA')
    assert frame.tobytes() == expected.tobytes(), slot
result = {'resource_hashes':len(manifest['files']), 'ico_frames':sizes,
          'icns_slots':len(icns.info['sizes']), 'all_images_decode':True}
if args.exe:
    # Open resources as data, without executing the application or loading DLLs.
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.LoadLibraryExW.argtypes = [wintypes.LPCWSTR,ctypes.c_void_p,wintypes.DWORD]
    kernel.LoadLibraryExW.restype = ctypes.c_void_p
    kernel.FindResourceW.argtypes = [ctypes.c_void_p,ctypes.c_void_p,ctypes.c_void_p]
    kernel.FindResourceW.restype = ctypes.c_void_p
    kernel.SizeofResource.argtypes = [ctypes.c_void_p,ctypes.c_void_p]
    kernel.SizeofResource.restype = wintypes.DWORD
    kernel.LoadResource.argtypes = [ctypes.c_void_p,ctypes.c_void_p]
    kernel.LoadResource.restype = ctypes.c_void_p
    kernel.LockResource.argtypes = [ctypes.c_void_p]
    kernel.LockResource.restype = ctypes.c_void_p
    kernel.FreeLibrary.argtypes = [ctypes.c_void_p]
    module = kernel.LoadLibraryExW(str(args.exe.resolve()),None,0x22)
    if not module:
        raise ctypes.WinError(ctypes.get_last_error())
    def resource(name, kind):
        found = kernel.FindResourceW(module,name,kind)
        assert found, (name,kind)
        size = kernel.SizeofResource(module,found)
        pointer = kernel.LockResource(kernel.LoadResource(module,found))
        return ctypes.string_at(pointer,size)
    try:
        group = resource(101,14)
        count = struct.unpack_from('<H',group,4)[0]
        assert count == len(sizes)
        embedded = []
        for i in range(count):
            w,h,_,_,_,_,_,identity = struct.unpack_from('<BBBBHHIH',group,6+i*14)
            size = w or 256
            assert (h or 256) == size
            assert resource(identity,3) == (folder/f'icons/still-{size}.png').read_bytes(), size
            embedded.append(size)
        result['windows_executable_icon_frames'] = sorted(embedded)
    finally:
        kernel.FreeLibrary(module)
    for file in ['wordmark-light.png','wordmark-dark.png','app-icon.png','tray.png']:
        source = ROOT/'apps/wallpaper-flutter/assets/brand'/file
        bundled = args.exe.parent/'data/flutter_assets/assets/brand'/file
        assert source.read_bytes() == bundled.read_bytes(), file
    result['windows_bundled_brand_assets'] = 'match'
    result['windows_executable_sha256'] = hashlib.sha256(args.exe.read_bytes()).hexdigest()
print(json.dumps(result,indent=2))
