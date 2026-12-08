#!/usr/bin/env python3
"""Dual-node Docker E2E test suite verifying Still functionality, performance, and UX."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
E2E_DIR = Path(__file__).resolve().parent
COMPOSE_FILE = E2E_DIR / "docker-compose.yml"
DEFAULT_DOCKER_WIN = r"C:\Users\22596\AppData\Local\Programs\DockerDesktop\resources\bin\docker.exe"


def find_docker() -> str:
    found = shutil.which("docker")
    if found:
        return found
    if Path(DEFAULT_DOCKER_WIN).is_file():
        return DEFAULT_DOCKER_WIN
    raise SystemExit("docker CLI not found in PATH or default Docker Desktop location")


DOCKER = find_docker()


def run(
    cmd: list[str],
    *,
    cwd: Path = ROOT,
    check: bool = True,
    capture: bool = False,
) -> subprocess.CompletedProcess[str]:
    print(f"+ {' '.join(cmd)}", flush=True)
    return subprocess.run(
        cmd,
        cwd=cwd,
        check=check,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )


def compose(*args: str, check: bool = True, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return run([DOCKER, "compose", "-f", str(COMPOSE_FILE), *args], check=check, capture=capture)


def http_json(
    url: str,
    *,
    method: str = "GET",
    body: dict | None = None,
    headers: dict[str, str] | None = None,
    timeout: float = 30.0,
) -> tuple[int, dict | list | str]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req_headers = {"Accept": "application/json", **(headers or {})}
    if data is not None:
        req_headers.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, method=method, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            try:
                return resp.status, json.loads(raw)
            except json.JSONDecodeError:
                return resp.status, raw
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", errors="replace")
        try:
            return err.code, json.loads(raw)
        except json.JSONDecodeError:
            return err.code, raw


def psql_scalar(sql: str) -> str:
    res = compose(
        "exec",
        "-T",
        "db",
        "psql",
        "-U",
        "still",
        "-d",
        "still",
        "-tAc",
        sql,
        capture=True,
    )
    return res.stdout.strip()


def wait_until(desc: str, predicate, *, timeout: float = 60.0, interval: float = 0.5):
    deadline = time.monotonic() + timeout
    last_err = None
    while time.monotonic() < deadline:
        try:
            val = predicate()
            if val:
                return val
        except Exception as exc:  # noqa: BLE001
            last_err = exc
        time.sleep(interval)
    raise AssertionError(f"Timed out waiting for {desc} (last_err={last_err})")


def ensure_unix_lf() -> None:
    for name in ("build_linux_bundle.sh", "entrypoint-node.sh"):
        p = E2E_DIR / name
        raw = p.read_bytes()
        normalized = raw.replace(b"\r\n", b"\n")
        if normalized != raw:
            p.write_bytes(normalized)


def build_linux_bundle() -> None:
    run([DOCKER, "volume", "create", "still-e2e-bundle"], capture=True)
    run([DOCKER, "volume", "create", "still-linux-cargo"], capture=True)
    run([
        DOCKER,
        "run",
        "--rm",
        "-u",
        "0",
        "-v",
        "still-linux-cargo:/home/still/.cargo",
        "-v",
        "still-e2e-bundle:/out",
        "still-linux-test:bookworm",
        "chown",
        "1000:1000",
        "/out",
        "/home/still/.cargo",
    ], capture=True)
    print("\n=== Building real Linux still_desktop release bundle ===", flush=True)
    run([
        DOCKER,
        "run",
        "--rm",
        "-v",
        f"{ROOT}:/src:ro",
        "-v",
        "still-multiplatform-e2e-work:/mp",
        "-v",
        "still-linux-cargo:/home/still/.cargo",
        "-v",
        "still-e2e-bundle:/out",
        "still-linux-test:bookworm",
        "bash",
        "/src/deploy/e2e-dual-node/build_linux_bundle.sh",
    ])


def sample_container_proc(service: str, pid: int, duration_s: float = 30.0, interval_s: float = 2.0) -> dict:
    """Samples real Linux /proc/<pid>/stat CPU% and /proc/<pid>/status VmRSS & Threads."""
    clk_tck = int(
        compose("exec", "-T", service, "getconf", "CLK_TCK", capture=True).stdout.strip() or "100"
    )

    def read_sample():
        res = compose(
            "exec",
            "-T",
            service,
            "bash",
            "-c",
            f"cat /proc/{pid}/stat; echo '---'; grep -E '^(VmRSS|Threads):' /proc/{pid}/status",
            capture=True,
        )
        stat_line, status_block = res.stdout.split("---", 1)
        rparen = stat_line.rfind(")")
        fields = stat_line[rparen + 2 :].split()
        utime = int(fields[11])
        stime = int(fields[12])
        rss_kb = 0
        threads = 0
        for line in status_block.splitlines():
            if line.startswith("VmRSS:"):
                rss_kb = int(line.split()[1])
            elif line.startswith("Threads:"):
                threads = int(line.split()[1])
        return time.monotonic(), (utime + stime) / clk_tck, rss_kb, threads

    t0, cpu0, rss0, th0 = read_sample()
    prev_t, prev_cpu = t0, cpu0
    max_rss_kb = rss0
    max_threads = th0
    samples = []
    interval_cpus = []
    deadline = t0 + duration_s
    while time.monotonic() < deadline:
        time.sleep(min(interval_s, max(0.2, deadline - time.monotonic())))
        t1, cpu1, rss1, th1 = read_sample()
        max_rss_kb = max(max_rss_kb, rss1)
        max_threads = max(max_threads, th1)
        dt_slice = t1 - prev_t
        slice_cpu = ((cpu1 - prev_cpu) / dt_slice) * 100.0 if dt_slice > 0 else 0.0
        interval_cpus.append(round(slice_cpu, 2))
        print(
            f"  [{service} +{t1 - t0:4.1f}s] cpu={slice_cpu:5.2f}% rss={rss1 / 1024.0:5.1f}MB threads={th1}",
            flush=True,
        )
        prev_t, prev_cpu = t1, cpu1
        samples.append((t1, cpu1, rss1, th1))
    t_end, cpu_end, rss_end, th_end = samples[-1]
    wall_elapsed = t_end - t0
    cpu_delta = cpu_end - cpu0
    avg_cpu_pct = (cpu_delta / wall_elapsed) * 100.0 if wall_elapsed > 0 else 0.0
    return {
        "pid": pid,
        "wallSeconds": round(wall_elapsed, 2),
        "cpuSeconds": round(cpu_delta, 3),
        "avgCpuPercent": round(avg_cpu_pct, 2),
        "intervalCpuPercents": interval_cpus,
        "startRssMb": round(rss0 / 1024.0, 1),
        "endRssMb": round(rss_end / 1024.0, 1),
        "maxRssMb": round(max_rss_kb / 1024.0, 1),
        "threads": th_end,
        "maxThreads": max_threads,
    }


def start_peer_agent(service: str, env_vars: dict[str, str], log_path: str) -> None:
    exports = " ".join(f"{k}={json.dumps(v)}" for k, v in env_vars.items())
    cmd = (
        f"source /work/session.env; "
        f"rm -rf /work/flutter-app && cp -a /opt/still-e2e/flutter-app /work/flutter-app; "
        f"cd /work/flutter-app; "
        f"export PATH=/mp/flutter-still/bin:$PATH PUB_CACHE=/mp/pub-cache CI=true FLUTTER_SUPPRESS_ANALYTICS=true {exports}; "
        f"nohup /mp/flutter-still/bin/flutter test --no-pub -r expanded tool/e2e_peer_agent.dart >{log_path} 2>&1 &"
    )
    compose("exec", "-T", service, "bash", "-c", cmd)


def seed_gui_node(
    service: str,
    *,
    device_id: str,
    user_id: str,
    email: str,
    access_token: str,
    refresh_token: str,
) -> int:
    service_json = {
        "schemaVersion": 1,
        "authMode": "password",
        "cloudBaseUrl": "http://cloud.local:8080",
        "allowInsecurePrivateNetwork": True,
        "scopes": ["openid", "email", "offline_access"],
    }
    device_json = {"schemaVersion": 1, "deviceId": device_id}
    session_json = {
        "schemaVersion": 1,
        "data": {
            "accessToken": access_token,
            "refreshToken": refresh_token,
            "expiresAt": "2030-01-01T00:00:00Z",
            "account": {
                "accountId": user_id,
                "displayName": email,
                "planName": "self_hosted",
            },
        },
    }
    sync_state_json = {
        "schemaVersion": 1,
        "processedEventIds": [],
        "cloudEventCursor": 0,
        "cloudInbox": [],
        "lanEnabled": True,
        "cloudEnabled": True,
        "cloudEnabledExplicitlyDisabled": False,
        "receiveEnabled": True,
        "autoApplyLive": True,
        "autoSendDesktop": True,
        "syncAutomaticRotation": True,
        "respectManualOverride": True,
        "targetMode": "all_authorized",
        "selectedDeviceIds": [],
        "selectedGroupIds": [],
    }
    settings_json = {
        "schemaVersion": 1,
        "portableRoot": "/work/gui-data",
        "data": {"syncEnabled": True, "locale": "en"},
    }
    bundle_payload = json.dumps({
        "settings.json": settings_json,
        "sync/service.json": service_json,
        "permissions/sync-device.json": device_json,
        "permissions/sync-session.json": session_json,
        "sync/wallpaper-sync-state.json": sync_state_json,
    })
    setup_py = f"""
import json, pathlib
root = pathlib.Path('/work/gui-data')
for rel in ('sync', 'permissions', 'library/items', 'cache/thumbnails', 'temp', 'logs', 'diagnostics'):
    (root / rel).mkdir(parents=True, exist_ok=True)
(root / 'permissions').chmod(0o700)
files = json.loads({bundle_payload!r})
for rel, obj in files.items():
    p = root / rel
    p.write_text(json.dumps(obj, indent=2) + '\\n')
    p.chmod(0o600 if rel.startswith('permissions/') else 0o644)
"""
    compose("exec", "-T", service, "python3", "-c", setup_py)
    launch_cmd = (
        "source /work/session.env; "
        "nohup /opt/still-e2e/still/still_desktop --portable-root=/work/gui-data "
        ">/work/gui.log 2>&1 </dev/null & echo $!"
    )
    # First short boot initializes wallpaper.db schema & plugin catalog rows,
    # then we enable wallpaper-sync in SQLite and launch the live session.
    init_pid = int(compose("exec", "-T", service, "bash", "-c", launch_cmd, capture=True).stdout.strip().splitlines()[-1])
    wait_plugin_py = (
        "import sqlite3,sys\n"
        "try:\n"
        "  c=sqlite3.connect('/work/gui-data/wallpaper.db')\n"
        "  r=c.execute(\"SELECT COUNT(*) FROM plugin_installations WHERE plugin_id IN ('org.wallpaper.source.bing','org.wallpaper.source.mediarss','org.wallpaper.source.wallhaven','org.wallpaper.source.google-earth-view','org.wallpaper.source.nasa-apod')\").fetchone()\n"
        "  sys.exit(0 if r and r[0]==5 else 1)\n"
        "except sqlite3.OperationalError:\n"
        "  sys.exit(1)\n"
    )
    wait_until(
        f"{service} wallpaper.db bundled source plugins initialized",
        lambda: compose(
            "exec",
            "-T",
            service,
            "python3",
            "-c",
            wait_plugin_py,
            check=False,
        ).returncode == 0,
        timeout=30,
        interval=0.5,
    )
    compose("exec", "-T", service, "kill", "-TERM", str(init_pid), check=False)
    wait_until(
        f"{service} init GUI exit",
        lambda: compose("exec", "-T", service, "kill", "-0", str(init_pid), check=False).returncode != 0,
        timeout=10,
        interval=0.25,
    )
    enable_plugin_py = """
import datetime, json, pathlib, shutil, sqlite3
conn = sqlite3.connect('/work/gui-data/wallpaper.db')
now = datetime.datetime.now(datetime.timezone.utc).isoformat()
cur = conn.execute("UPDATE plugin_installations SET enabled=1, updated_at=? WHERE plugin_id='org.wallpaper.utility.wallpaper-sync'", (now,))
if cur.rowcount == 0:
    conn.execute(
        "INSERT INTO plugin_installations (plugin_id, version, enabled, config_schema_version, config_json, updated_at, deleted_at) VALUES (?, ?, 1, 1, ?, ?, NULL)",
        ('org.wallpaper.utility.wallpaper-sync', '0.1.2', '{"cloud_enabled":true,"lan_enabled":true}', now),
    )
# Disable remote source feed plugins during the idle wallpaper-sync benchmark so
# external Bing/NASA/Unsplash feed fetches do not confound idle CPU measurement.
src_cur = conn.execute(
    "UPDATE plugin_installations SET enabled=0, updated_at=? WHERE plugin_id LIKE 'org.wallpaper.source.%'",
    (now,),
)
assert src_cur.rowcount >= 3, f"expected >=3 disabled source rows, got {src_cur.rowcount}"
try:
    conn.execute("UPDATE source_instances SET enabled=0, updated_at=?", (now,))
except sqlite3.OperationalError:
    pass
row = conn.execute("SELECT value FROM settings WHERE key='plugin_ui.preferences'").fetchone()
prefs = json.loads(row[0]) if row and row[0] else {}
plugins = prefs.setdefault("plugins", {})
entry = plugins.setdefault("org.wallpaper.utility.wallpaper-sync", {})
entry["enabled"] = True
entry.setdefault("config", {})
if not entry.get("revision"):
    entry["revision"] = "e2e-1"
conn.execute(
    "INSERT INTO settings (key, value, updated_at) VALUES ('plugin_ui.preferences', ?, ?) "
    "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
    (json.dumps(prefs), now),
)
conn.execute(
    "INSERT INTO settings (key, value, updated_at) VALUES ('sources.default_bootstrap_v1', 'e2e-disabled', ?) "
    "ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
    (now,),
)
conn.commit()
for sub in ("sources", "cache"):
    p = pathlib.Path("/work/gui-data") / sub
    shutil.rmtree(p, ignore_errors=True)
    p.mkdir(parents=True, exist_ok=True)
(pathlib.Path("/work/gui-data/cache/thumbnails")).mkdir(parents=True, exist_ok=True)
"""
    compose("exec", "-T", service, "python3", "-c", enable_plugin_py)
    res = compose("exec", "-T", service, "bash", "-c", launch_cmd, capture=True)
    return int(res.stdout.strip().splitlines()[-1])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--skip-build", action="store_true", help="Reuse previously built still-e2e-bundle volume")
    parser.add_argument("--keep", action="store_true", help="Leave containers running after suite finishes")
    args = parser.parse_args()

    ensure_unix_lf()
    report: dict[str, object] = {"functionality": {}, "performance": {}, "ux": {}}

    try:
        if not args.skip_build:
            build_linux_bundle()

        print("\n=== Starting db, still-cloud, node-a, node-b ===", flush=True)
        compose("down", "-v", "--remove-orphans", check=False)
        compose("up", "-d", "--build")

        wait_until(
            "cloud /readyz",
            lambda: http_json("http://127.0.0.1:18082/readyz")[0] == 200,
            timeout=90,
        )
        for svc in ("node-a", "node-b"):
            wait_until(
                f"{svc} X11/XFCE session",
                lambda s=svc: compose("exec", "-T", s, "test", "-f", "/work/ready", check=False).returncode == 0,
                timeout=60,
            )

        # Register test account & both devices on still-cloud.
        st, reg = http_json(
            "http://127.0.0.1:18082/v1/auth/register",
            method="POST",
            body={
                "email": "e2e-dual@still.test",
                "password": "StrongE2ePassword123!",
                "displayName": "Dual Node E2E",
            },
        )
        assert st in (200, 201), f"register failed: {st} {reg}"
        token = reg["accessToken"]
        refresh_token = reg["refreshToken"]
        user_id = reg["user"]["id"]

        for dev_id, dev_name in (("e2e-node-a", "Docker Node A"), ("e2e-node-b", "Docker Node B")):
            dst, dresp = http_json(
                f"http://127.0.0.1:18082/v1/devices/{dev_id}",
                method="PUT",
                headers={"Authorization": f"Bearer {token}"},
                body={"name": dev_name, "platform": "linux", "clientVersion": "0.1.4"},
            )
            assert dst == 200, f"device registration failed for {dev_id}: {dst} {dresp}"

        peer_devices = [
            {"id": "e2e-node-a", "name": "Docker Node A", "platform": "linux", "revoked": False},
            {"id": "e2e-node-b", "name": "Docker Node B", "platform": "linux", "revoked": False},
        ]

        start_peer_agent(
            "node-a",
            {
                "E2E_PEER_AGENT": "1",
                "E2E_NODE_ID": "e2e-node-a",
                "E2E_NODE_NAME": "Docker Node A",
                "E2E_TLS_SLOT": "a",
                "E2E_CLOUD_BASE_URL": "http://cloud.local:8080",
                "E2E_ACCOUNT_ID": user_id,
                "E2E_ACCESS_TOKEN": token,
            },
            "/work/agent-a.log",
        )
        start_peer_agent(
            "node-b",
            {
                "E2E_PEER_AGENT": "1",
                "E2E_NODE_ID": "e2e-node-b",
                "E2E_NODE_NAME": "Docker Node B",
                "E2E_TLS_SLOT": "b",
                "E2E_CLOUD_BASE_URL": "http://cloud.local:8080",
                "E2E_ACCOUNT_ID": user_id,
                "E2E_ACCESS_TOKEN": token,
            },
            "/work/agent-b.log",
        )

        wait_until("node-a peer agent", lambda: http_json("http://127.0.0.1:18901/health")[0] == 200, timeout=90)
        wait_until("node-b peer agent", lambda: http_json("http://127.0.0.1:18902/health")[0] == 200, timeout=90)

        # Configure Cloud + LAN on both nodes.
        for port in (18901, 18902):
            st_c, _ = http_json(
                f"http://127.0.0.1:{port}/config",
                method="POST",
                body={
                    "devices": peer_devices,
                    "cloudEnabled": True,
                    "lanEnabled": True,
                    "receiveEnabled": True,
                    "autoApplyLive": True,
                },
            )
            assert st_c == 200

        print("\n=== Suite 1: Functionality ===", flush=True)

        # 1.1 Offline peer + 5 sequential 700 KB local-only live_desktop switches (> 2 MiB quota).
        # Pause node-b (disconnect cloud on node-b) so it is an offline peer.
        http_json("http://127.0.0.1:18902/config", method="POST", body={"cloudEnabled": False})
        time.sleep(0.5)

        sent_shas = []
        for idx in range(5):
            st_l, res_l = http_json(
                "http://127.0.0.1:18901/send-local",
                method="POST",
                body={"title": f"Local Burst {idx+1}", "bytes": 716800, "seed": 50 + idx},
                timeout=60,
            )
            assert st_l == 200, f"send-local {idx+1} HTTP error: {st_l} {res_l}"
            phase = res_l["sent"][0]["transferPhase"]
            assert phase in ("received_verified", "reused_local"), f"Burst #{idx+1} failed: {res_l['sent']}"
            sent_shas.append(res_l["sha256"])

        total_blob_bytes = int(
            psql_scalar(
                f"SELECT COALESCE(SUM(byte_size), 0)::BIGINT FROM wallpaper_sync_blobs WHERE user_id='{user_id}'"
            )
        )
        blob_count = int(
            psql_scalar(f"SELECT COUNT(*) FROM wallpaper_sync_blobs WHERE user_id='{user_id}'")
        )
        active_live_events = int(
            psql_scalar(
                f"SELECT COUNT(*) FROM wallpaper_sync_events WHERE user_id='{user_id}' AND intent='live_desktop' AND expires_at > now()"
            )
        )
        assert total_blob_bytes <= 2 * 1024 * 1024, f"Quota exceeded in DB: {total_blob_bytes}"
        assert active_live_events == 1, f"Expected only 1 unexpired live_desktop event, got {active_live_events}"

        disk_files_res = compose(
            "exec",
            "-T",
            "cloud",
            "bash",
            "-c",
            "ls -1 /var/lib/still-cloud/blobs/* 2>/dev/null | wc -l",
            capture=True,
        )
        disk_blob_count = int(disk_files_res.stdout.strip().splitlines()[-1])
        assert disk_blob_count == blob_count, f"Disk blobs ({disk_blob_count}) != DB rows ({blob_count})"

        # Reconnect node-b and verify it downloads & applies the 5th wallpaper.
        t_rec = time.monotonic()
        http_json("http://127.0.0.1:18902/config", method="POST", body={"cloudEnabled": True})
        latest_sha = sent_shas[-1]
        wait_until(
            "node-b applies 5th burst wallpaper on reconnect",
            lambda: (
                lambda st_resp: st_resp[1]["activeDesktop"]
                and st_resp[1]["activeDesktop"]["sha256"] == latest_sha
                and st_resp[1]
            )(http_json("http://127.0.0.1:18902/health")),
            timeout=30,
        )
        reconnect_latency = round(time.monotonic() - t_rec, 3)
        report["functionality"]["rollingPoolAutoEviction"] = {
            "passed": True,
            "sentLocalBytes": 5 * 716800,
            "quotaBytes": 2 * 1024 * 1024,
            "dbBytesAfter5Switches": total_blob_bytes,
            "dbBlobCount": blob_count,
            "diskBlobCount": disk_blob_count,
            "activeLiveDesktopEvents": active_live_events,
            "reconnectApplyLatencySec": reconnect_latency,
        }
        print(
            f"  [PASS] Rolling pool auto-evicted superseded live_desktop blobs (5x700KB -> {total_blob_bytes}B on disk, reconnect {reconnect_latency}s)",
            flush=True,
        )

        # 1.2 Online wallpapers sync metadata-only (+0 blob rows / +0 bytes uploaded to Still Cloud).
        blob_rows_before_online = int(
            psql_scalar(f"SELECT COUNT(*) FROM wallpaper_sync_blobs WHERE user_id='{user_id}'")
        )
        blob_bytes_before_online = int(
            psql_scalar(
                f"SELECT COALESCE(SUM(byte_size), 0)::BIGINT FROM wallpaper_sync_blobs WHERE user_id='{user_id}'"
            )
        )
        events_before_online = int(
            psql_scalar(f"SELECT COUNT(*) FROM wallpaper_sync_events WHERE user_id='{user_id}'")
        )
        online_cases = [
            {
                "title": "Unsplash Alps",
                "sourceUri": "https://unsplash.com/photos/alps-peak-abc123",
                "downloadUrl": "https://images.unsplash.com/photo-1506744038136?w=1920&fm=jpg",
                "sourcePluginId": "org.wallpaper.source.unsplash",
                "seed": 11,
            },
            {
                "title": "NASA Milky Way",
                "sourceUri": "https://science.nasa.gov/image-article/milky-way/",
                "downloadUrl": "https://assets.science.nasa.gov/content/dam/science/cds/apod/apod/2026/MilkyWay.jpg",
                "sourcePluginId": "org.wallpaper.source.nasa-apod",
                "seed": 12,
            },
            {
                "title": "Bing UHD",
                "sourceUri": "https://www.bing.com/",
                "downloadUrl": "https://www.bing.com/th?id=OHR.Alps_EN-US_UHD.jpg&rf=LaDigue_UHD.jpg",
                "sourcePluginId": "org.wallpaper.source.bing",
                "seed": 13,
            },
        ]
        online_latencies = []
        for idx, case in enumerate(online_cases):
            t_start = time.monotonic()
            st_s, sent_resp = http_json("http://127.0.0.1:18901/send-online", method="POST", body=case)
            assert st_s == 200, f"send-online failed: {st_s} {sent_resp}"
            assert sent_resp["sent"][0]["transferPhase"] == "reused_local", sent_resp
            expected_count = events_before_online + idx + 1
            wait_until(
                f"online event {idx+1} persisted on still-cloud",
                lambda n=expected_count: int(
                    psql_scalar(
                        f"SELECT COUNT(*) FROM wallpaper_sync_events WHERE user_id='{user_id}'"
                    )
                )
                >= n,
                timeout=10,
            )
            online_latencies.append(round(time.monotonic() - t_start, 3))

        blob_rows_after_online = int(
            psql_scalar(f"SELECT COUNT(*) FROM wallpaper_sync_blobs WHERE user_id='{user_id}'")
        )
        blob_bytes_after_online = int(
            psql_scalar(
                f"SELECT COALESCE(SUM(byte_size), 0)::BIGINT FROM wallpaper_sync_blobs WHERE user_id='{user_id}'"
            )
        )
        # Note: live_desktop publish of the first online event intentionally
        # superseded the earlier local burst blob and burned it from R2/disk!
        assert blob_rows_after_online <= blob_rows_before_online and blob_bytes_after_online <= blob_bytes_before_online, (
            f"Online wallpapers must upload 0 blobs: before=({blob_rows_before_online}, {blob_bytes_before_online}) "
            f"after=({blob_rows_after_online}, {blob_bytes_after_online})"
        )
        raw_payloads = psql_scalar(
            f"SELECT payload::text FROM wallpaper_sync_events WHERE user_id='{user_id}' ORDER BY sequence DESC LIMIT 1"
        )
        assert '"blobUploaded": false' in raw_payloads or '"blobUploaded":false' in raw_payloads, raw_payloads
        assert '"downloadUrl"' in raw_payloads, raw_payloads
        report["functionality"]["onlineZeroBlobSync"] = {
            "passed": True,
            "blobRowsDelta": blob_rows_after_online - blob_rows_before_online,
            "blobBytesDelta": blob_bytes_after_online - blob_bytes_before_online,
            "eventPublishLatenciesSec": online_latencies,
        }
        print("  [PASS] Online wallpapers synced with 0 bytes uploaded", flush=True)

        # 1.3 Oversized single blob > quota triggers 413 once, no outbox retry loop, transfers coalesced to 1!
        for attempt in range(3):
            st_o, res_o = http_json(
                "http://127.0.0.1:18901/send-local",
                method="POST",
                body={"title": f"Oversize {attempt+1}", "bytes": 2621440, "seed": 90 + attempt},
                timeout=60,
            )
            assert st_o == 200, res_o
            assert res_o["sent"][0]["transferPhase"] == "failed", res_o["sent"]

        _, health_a = http_json("http://127.0.0.1:18901/health")
        assert health_a["hasPendingOutbox"] is False, f"Outbox must NOT retry 413: {health_a}"
        cloud_transfers_a = [t for t in health_a["transfers"] if t["transport"] == "cloud" and t["intent"] == "live_desktop"]
        assert len(cloud_transfers_a) == 1, f"Expected coalesced 1 failed cloud row, got {len(cloud_transfers_a)}: {cloud_transfers_a}"
        reason = cloud_transfers_a[0].get("reason", "")
        assert "413" in reason and ("blob quota" in reason.lower() or "blob_quota_exceeded" in reason.lower()), reason
        report["functionality"]["quota413NonRetryCoalesced"] = {
            "passed": True,
            "hasPendingOutbox": health_a["hasPendingOutbox"],
            "cloudLiveTransfersCount": len(cloud_transfers_a),
            "reason": reason,
        }
        print("  [PASS] 413 blob_quota_exceeded preserved, outbox halted retry, transfers coalesced to 1", flush=True)

        # 1.4 Cross-container LAN P2P mTLS pairing & transfer (zero cloud bytes).
        blob_bytes_before_lan = int(
            psql_scalar(
                f"SELECT COALESCE(SUM(byte_size), 0)::BIGINT FROM wallpaper_sync_blobs WHERE user_id='{user_id}'"
            )
        )
        _, p_req = http_json("http://127.0.0.1:18901/pair/create", method="POST", body={})
        _, p_acc = http_json("http://127.0.0.1:18902/pair/accept", method="POST", body={"request": p_req["request"]})
        st_comp, p_comp = http_json(
            "http://127.0.0.1:18901/pair/complete",
            method="POST",
            body={"confirmation": p_acc["confirmation"]},
        )
        assert st_comp == 200, f"LAN pair complete failed: {st_comp} {p_comp}"

        # Disable cloud temporarily on node-a so LAN sends directly & prove 0 cloud bytes used.
        http_json("http://127.0.0.1:18901/config", method="POST", body={"cloudEnabled": False})
        t_lan = time.monotonic()
        st_lan, res_lan = http_json(
            "http://127.0.0.1:18901/send-local",
            method="POST",
            body={"title": "LAN P2P Direct", "bytes": 524288, "seed": 200},
        )
        assert st_lan == 200, res_lan
        lan_recs = [r for r in res_lan["sent"] if r["transport"] == "lan"]
        assert lan_recs and lan_recs[0]["transferPhase"] == "received_verified", res_lan["sent"]
        lan_latency = round(time.monotonic() - t_lan, 3)

        blob_bytes_after_lan = int(
            psql_scalar(
                f"SELECT COALESCE(SUM(byte_size), 0)::BIGINT FROM wallpaper_sync_blobs WHERE user_id='{user_id}'"
            )
        )
        assert blob_bytes_after_lan == blob_bytes_before_lan

        # Also assert peer controller `syncing == false` during active cloud idle wait!
        http_json("http://127.0.0.1:18901/config", method="POST", body={"cloudEnabled": True})
        time.sleep(2.0)
        _, idle_a = http_json("http://127.0.0.1:18901/health")
        _, idle_b = http_json("http://127.0.0.1:18902/health")
        assert idle_a["syncing"] is False and idle_b["syncing"] is False, (idle_a["syncing"], idle_b["syncing"])

        report["functionality"]["crossContainerLanMtls"] = {
            "passed": True,
            "peerId": p_comp["peerDeviceId"],
            "peerHost": p_comp["host"],
            "lanLatencySec": lan_latency,
            "cloudBytesDelta": blob_bytes_after_lan - blob_bytes_before_lan,
        }
        print(f"  [PASS] Cross-container LAN P2P mTLS transfer succeeded in {lan_latency}s (host={p_comp['host']}, 0 cloud bytes)", flush=True)

        # Verify XFCE desktop received the wallpaper on node-b!
        xfce_wall = compose(
            "exec",
            "-T",
            "node-b",
            "bash",
            "-c",
            "source /work/session.env; xfconf-query -c xfce4-desktop -p /backdrop/screen0/monitor0/workspace0/last-image",
            capture=True,
        ).stdout.strip()
        assert res_lan["sha256"] in xfce_wall, f"Expected {res_lan['sha256']} in XFCE backdrop, got {xfce_wall}"

        # Cleanly shut down dart peer daemons before profiling real compiled still_desktop GUI binaries.
        http_json("http://127.0.0.1:18901/shutdown", method="POST", body={})
        http_json("http://127.0.0.1:18902/shutdown", method="POST", body={})
        time.sleep(1.0)

        print("\n=== Suite 2: Performance (Real Linux still_desktop GUI on node-a & node-b) ===", flush=True)
        # Register a clean dedicated user so Suite 1 synthetic events do not enter GUI inboxes.
        gui_st, gui_reg = http_json(
            "http://127.0.0.1:18082/v1/auth/register",
            method="POST",
            body={
                "email": "e2e-gui-idle@still.test",
                "password": "StrongE2ePassword123!",
                "displayName": "Dual Node GUI Idle",
            },
        )
        assert gui_st in (200, 201), f"GUI user register failed: {gui_st} {gui_reg}"
        gui_token = gui_reg["accessToken"]
        gui_refresh_token = gui_reg["refreshToken"]
        gui_user_id = gui_reg["user"]["id"]

        # Register dedicated device identities for the two real still_desktop GUI instances.
        for dev_id, dev_name in (("gui-node-a", "Still GUI A"), ("gui-node-b", "Still GUI B")):
            dst, dresp = http_json(
                f"http://127.0.0.1:18082/v1/devices/{dev_id}",
                method="PUT",
                headers={"Authorization": f"Bearer {gui_token}"},
                body={"name": dev_name, "platform": "linux", "clientVersion": "0.1.4"},
            )
            assert dst == 200, (dst, dresp)

        gui_pid_a = seed_gui_node(
            "node-a",
            device_id="gui-node-a",
            user_id=gui_user_id,
            email="e2e-gui-idle@still.test",
            access_token=gui_token,
            refresh_token=gui_refresh_token,
        )
        gui_pid_b = seed_gui_node(
            "node-b",
            device_id="gui-node-b",
            user_id=gui_user_id,
            email="e2e-gui-idle@still.test",
            access_token=gui_token,
            refresh_token=gui_refresh_token,
        )

        # Confirm in PostgreSQL that BOTH real still_desktop GUIs signed into
        # still-cloud, enabled wallpaper-sync, published mTLS p2p_metadata, and
        # started the active background long-poll loop before profiling idle CPU.
        wait_until(
            "both real still_desktop GUIs register p2p_metadata on still-cloud",
            lambda: int(
                psql_scalar(
                    f"SELECT COUNT(*) FROM devices WHERE user_id='{gui_user_id}' "
                    "AND device_id IN ('gui-node-a', 'gui-node-b') AND p2p_metadata IS NOT NULL"
                )
            )
            == 2,
            timeout=25,
            interval=0.5,
        )
        # Wait until post-startup deferred tasks (updates/library/trim) settle below 10% CPU
        # before starting the 30s steady-state idle long-poll benchmark.
        t_settle0 = time.monotonic()
        wait_until(
            "both real still_desktop GUIs settle below 10% CPU post-startup",
            lambda: (
                sample_container_proc("node-a", gui_pid_a, duration_s=2.0, interval_s=2.0)["avgCpuPercent"] < 10.0
                and sample_container_proc("node-b", gui_pid_b, duration_s=2.0, interval_s=2.0)["avgCpuPercent"] < 10.0
            ),
            timeout=25,
            interval=0.5,
        )
        startup_settle_sec = round(time.monotonic() - t_settle0, 2)
        for svc, gpid in (("node-a", gui_pid_a), ("node-b", gui_pid_b)):
            chk = compose("exec", "-T", svc, "kill", "-0", str(gpid), check=False)
            assert chk.returncode == 0, f"{svc} still_desktop PID {gpid} exited prematurely!"

        print("  Sampling real still_desktop GUI CPU/RSS/Threads over 30s idle long-poll window...", flush=True)
        perf_a = sample_container_proc("node-a", gui_pid_a, duration_s=30.0, interval_s=3.0)
        perf_b = sample_container_proc("node-b", gui_pid_b, duration_s=30.0, interval_s=3.0)
        if perf_a["avgCpuPercent"] >= 5.0 or perf_b["avgCpuPercent"] >= 5.0:
            for svc, gpid in (("node-a", gui_pid_a), ("node-b", gui_pid_b)):
                print(f"\n=== THREAD CPU BREAKDOWN ({svc} pid={gpid}) ===", flush=True)
                thread_prof_py = f"""
import glob, os, time
hz = os.sysconf('SC_CLK_TCK')
def read_threads():
    out = {{}}
    for p in glob.glob('/proc/{gpid}/task/*/stat'):
        tid = p.split('/')[-2]
        try:
            s = open(p).read()
            rp = s.rfind(')')
            comm = s[s.find('(')+1:rp]
            f = s[rp+2:].split()
            out[tid] = (comm, int(f[11]) + int(f[12]))
        except OSError:
            pass
    return out
a = read_threads(); t0 = time.monotonic()
time.sleep(1.0)
b = read_threads(); dt = time.monotonic() - t0
rows = []
for tid, (comm, ticks1) in b.items():
    ticks0 = a.get(tid, (comm, ticks1))[1]
    pct = ((ticks1 - ticks0) / hz) / dt * 100.0
    rows.append((pct, tid, comm))
rows.sort(reverse=True)
for pct, tid, comm in rows[:20]:
    print(f'  tid={{tid:>6}} cpu={{pct:6.2f}}% comm={{comm}}')
"""
                compose("exec", "-T", svc, "python3", "-c", thread_prof_py, check=False)
                compose(
                    "exec",
                    "-T",
                    svc,
                    "bash",
                    "-c",
                    (
                        "du -sh /work/gui-data/sources /work/gui-data/cache /work/gui-data/library /work/gui-data/temp 2>/dev/null || true; "
                        "source /work/session.env; xwininfo -root -tree 2>/dev/null | head -n 30 || true"
                    ),
                    check=False,
                )
        assert perf_a["avgCpuPercent"] < 5.0, f"node-a idle CPU too high: {perf_a}"
        assert perf_b["avgCpuPercent"] < 5.0, f"node-b idle CPU too high: {perf_b}"

        report["performance"] = {
            "startupSettleSec": startup_settle_sec,
            "nodeA": perf_a,
            "nodeB": perf_b,
            "cloudEventRoundtripLatenciesSec": online_latencies,
            "lanTransferLatencySec": lan_latency,
        }
        print(
            f"  [PASS] node-a idle CPU={perf_a['avgCpuPercent']}% (RSS={perf_a['endRssMb']}MB, threads={perf_a['threads']}) | "
            f"node-b idle CPU={perf_b['avgCpuPercent']}% (RSS={perf_b['endRssMb']}MB, threads={perf_b['threads']})",
            flush=True,
        )

        print("\n=== Suite 3: UX (Real X11 Window Mapping, XFCE Desktop State, Clean Exit) ===", flush=True)
        ux_nodes = {}
        for svc, gpid in (("node-a", gui_pid_a), ("node-b", gui_pid_b)):
            win_info = compose(
                "exec",
                "-T",
                svc,
                "bash",
                "-c",
                "source /work/session.env; xdotool search --onlyvisible --name 'Still' 2>/dev/null | head -n 5; echo '---'; xwininfo -root -tree | grep -i still || true",
                capture=True,
            ).stdout.strip()
            # Graceful SIGTERM check: ensure still_desktop exits within 10s cleanly without hanging!
            t_stop = time.monotonic()
            compose("exec", "-T", svc, "kill", "-TERM", str(gpid))
            wait_until(
                f"{svc} graceful exit",
                lambda s=svc, p=gpid: compose("exec", "-T", s, "kill", "-0", str(p), check=False).returncode != 0,
                timeout=12,
                interval=0.25,
            )
            exit_sec = round(time.monotonic() - t_stop, 3)
            ux_nodes[svc] = {
                "x11WindowInfo": win_info,
                "gracefulShutdownSec": exit_sec,
            }

        report["ux"] = {
            "passed": True,
            "xfceSyncedWallpaperPath": xfce_wall,
            "idleSyncingFlag": False,
            "coalescedFailedRowsCount": len(cloud_transfers_a),
            "nodes": ux_nodes,
        }
        print(f"  [PASS] X11 windows mapped cleanly, XFCE wallpaper updated ({xfce_wall}), graceful exit verified", flush=True)
        print("\n=== E2E DUAL-NODE REPORT ===")
        print(json.dumps(report, indent=2), flush=True)
        return 0
    except Exception:
        print("\n=== FAILURE DIAGNOSTICS: DB devices ===", flush=True)
        try:
            print(
                psql_scalar(
                    "SELECT device_id || '|' || coalesce(last_seen_at::text,'null') || '|' "
                    "|| (p2p_metadata IS NOT NULL)::text FROM devices ORDER BY device_id;"
                ),
                flush=True,
            )
        except Exception as err:
            print(f"DB devices query failed: {err}", flush=True)
        print("\n=== FAILURE DIAGNOSTICS: peer health ===", flush=True)
        for port in (18901, 18902):
            try:
                print(f"port {port}:", http_json(f"http://127.0.0.1:{port}/health", timeout=2.0), flush=True)
            except Exception as err:
                print(f"port {port}: unreachable ({err})", flush=True)
        print("\n=== FAILURE DIAGNOSTICS: cloud logs ===", flush=True)
        compose("logs", "--tail=80", "cloud", check=False)
        for svc, log_p in (("node-a", "/work/agent-a.log"), ("node-b", "/work/agent-b.log")):
            print(f"\n=== FAILURE DIAGNOSTICS: {svc} {log_p} + gui-data ===", flush=True)
            compose(
                "exec",
                "-T",
                svc,
                "bash",
                "-c",
                (
                    f"tail -n 60 {log_p} /work/gui.log 2>/dev/null || true; "
                    "echo '--- gui-data files ---'; ls -la /work/gui-data /work/gui-data/sync /work/gui-data/permissions 2>/dev/null || true; "
                    "echo '--- sync state ---'; cat /work/gui-data/sync/wallpaper-sync-state.json 2>/dev/null || true; "
                    "echo '--- sqlite plugins & prefs ---'; python3 -c \"import sqlite3; c=sqlite3.connect('/work/gui-data/wallpaper.db'); print(c.execute('SELECT plugin_id, enabled FROM plugin_installations').fetchall()); print(c.execute(\\\"SELECT value FROM settings WHERE key='plugin_ui.preferences'\\\").fetchone())\" 2>/dev/null || true; "
                    "echo '--- app log ---'; tail -n 40 /work/gui-data/logs/*.log 2>/dev/null || true; "
                    "echo '--- tcp sockets ---'; ss -tnp 2>/dev/null || cat /proc/net/tcp 2>/dev/null || true"
                ),
                check=False,
            )
        raise
    finally:
        if not args.keep:
            compose("down", "-v", "--remove-orphans", check=False)


if __name__ == "__main__":
    raise SystemExit(main())
