"""Journal crash fixture. It deliberately performs no wallpaper OS calls."""
import ctypes
import json
import os
import sys

library_path, root, phase = sys.argv[1:]
library = ctypes.CDLL(library_path)
library.still_core_request.argtypes = [ctypes.c_char_p]
library.still_core_request.restype = ctypes.c_void_p
library.still_core_string_free.argtypes = [ctypes.c_void_p]


def request(operation, **arguments):
    payload = dict(operation=operation, root=root, **arguments)
    pointer = library.still_core_request(json.dumps(payload).encode())
    try:
        response = json.loads(ctypes.string_at(pointer))
    finally:
        library.still_core_string_free(pointer)
    if not response["ok"]:
        raise RuntimeError(response["error"])
    return response["value"]


intent = json.load(sys.stdin)
lease = request("acquire_root_lease", mode="shared")
token = lease["token"]
prepared = request("wallpaper_transactions", command="prepare", intent=intent, lease_token=token)
assert prepared["state"] == "prepared"
if phase == "native_applied":
    marked = request("wallpaper_transactions", command="mark_native_applied",
                     operation_id=intent["operation_id"],
                     result={"applied_at": "2030-01-01T00:00:00Z", "after_state": intent.get("expected_state")},
                     lease_token=token)
    assert marked["state"] == "native_applied"
elif phase != "prepared":
    raise ValueError("unexpected fixture phase")
print("durable_" + phase, flush=True)
# Bypass library destructors and cooperative lease release, as a process crash
# would. The operating system must release its remaining file handles.
os._exit(92 if phase == "native_applied" else 91)
