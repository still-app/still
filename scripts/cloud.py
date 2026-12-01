#!/usr/bin/env python3
"""Prepare and run the local Docker cloud stack without modifying production configuration."""

from __future__ import annotations

import argparse
import json
import secrets
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / ".tools/cloud"
COMPOSE = ROOT / "deploy/still-cloud/compose.local.yml"


def prepare() -> None:
    STATE.mkdir(parents=True, exist_ok=True)
    password = STATE / "db-password"
    if not password.exists():
        password.write_text(secrets.token_urlsafe(32), encoding="utf-8")
        password.chmod(0o600)
    environment = STATE / ".env"
    if not environment.exists():
        environment.write_text(
            f"STILL_LOCAL_DB_PASSWORD={password.read_text(encoding='utf-8').strip()}\n"
            f"STILL_LOCAL_ADMIN_PASSWORD={secrets.token_urlsafe(32)}\n", encoding="utf-8")
        environment.chmod(0o600)
    realm = json.loads((ROOT / "deploy/still-cloud/keycloak-realm.json").read_text(encoding="utf-8"))
    realm["sslRequired"] = "none"
    realm["smtpServer"] = {
        "host": "mail", "port": "1025", "from": "no-reply@still.local",
        "fromDisplayName": "Still", "auth": "false", "ssl": "false", "starttls": "false",
    }
    (STATE / "keycloak-realm.json").write_text(json.dumps(realm, indent=2) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["prepare", "up", "down", "status", "logs", "config"])
    parser.add_argument("--paddle", action="store_true", help="Enable external Paddle using settings in .tools/cloud/.env")
    parser.add_argument("--no-build", action="store_true", help="Start an already built local API image")
    args = parser.parse_args()
    prepare()
    if args.action == "prepare":
        print(f"Prepared local state in {STATE}; administrator: still-admin (password in .env)")
        return
    executable = shutil.which("docker")
    if not executable:
        raise SystemExit("Docker is not installed or is missing from PATH. Local state is prepared; install/start a Linux-container Docker engine before running up.")
    commands = {"up": ["up", *([] if args.no_build else ["--build"]), "--detach", "--wait", "--wait-timeout", "240"],
                "down": ["down"], "status": ["ps"], "logs": ["logs", "--tail", "100"],
                "config": ["config", "--quiet"]}
    compose_files = ["-f", str(COMPOSE)]
    if args.paddle:
        compose_files += ["-f", str(ROOT / "deploy/still-cloud/compose.paddle.yml")]
    subprocess.run([executable, "compose", "--env-file", str(STATE / ".env"), *compose_files, *commands[args.action]], cwd=ROOT, check=True)
    if args.action == "up":
        print("API: http://localhost:8081 | Identity: http://localhost:18080 | Verification mail: http://localhost:8025")


if __name__ == "__main__":
    main()
