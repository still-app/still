#!/usr/bin/env python3
"""Export the Still monorepo into clean, product-independent GitHub repositories.

Splits the workspace into the Open-Core organization layout (default: `still-app`):
  1. <org>/still         (Public, MPL-2.0)       — Desktop app, Rust core, drivers, plugins, SDK
  2. <org>/still-cloud   (Public, AGPL-3.0-only) — Self-hostable sync backend + Docker Compose
  3. <org>/still-ops     (PRIVATE)               — Production deployment, Astro website, launch kit

Note: `<org>/still-plugins` is produced by `scripts/package_plugins.py` + `scripts/package_channel.py`
(or transferred from an existing plugin channel repo).

Usage:
  python scripts/export_oss_repos.py --output ./export-repos --org still-app
  python scripts/export_oss_repos.py --output ./export-repos --org still-app --dry-run
  python scripts/export_oss_repos.py --output ./cloud-export --only cloud

Cloud export requires Cargo and an already populated dependency cache (CARGO_HOME)
to prune/verify the selected snapshot lockfile offline. Existing outputs are refused.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

GLOBAL_EXCLUDES = {
    ".git",
    ".agents",
    ".codex",
    ".tools",
    ".playwright-cli",
    ".dart_tool",
    ".astro",
    "target",
    "build",
    "dist",
    "node_modules",
    "__pycache__",
    "StillData",
    "export-repos",
    "ephemeral",
    "smoke.obj",
    ".env",
    ".db-password",
    ".DS_Store",
    "Thumbs.db",
}

STILL_DESKTOP_EXCLUDED_TOP = {
    "website",
}

STILL_DESKTOP_EXCLUDED_PREFIXES = (
    "apps/still-cloud/",
    "deploy/still-cloud/",
    "deploy/still-production/",
    "docs/AUDIT.md",
    "docs/audit-assets/",
    "docs/LAUNCH_KIT.md",
    "docs/WEBSITE_DESIGN.md",
    "docs/cloud/",
    "docs/verification/",
    ".github/org-profile/",
    "plugins/super-resolution/research/",
    "plugins/super-resolution/RESEARCH.zh-CN.md",
    "plugins/super-resolution/DESIGN.zh-CN.md",
    "assets/brand/DESIGN.md",
    "assets/brand/GENERATION_PROMPT.txt",
    "assets/brand/Still-brand-kit-20261130.zip",
    "assets/brand/system/GENERATION_PROMPTS.md",
    "assets/brand/system/legacy-blue-DESIGN.md",
    "assets/brand/system/VALIDATION.json",
    "assets/brand/system/preview.html",
    "assets/brand/system/proof/",
)

STILL_DESKTOP_EXCLUDED_BRAND_DIR_RE = re.compile(r"^assets/brand/[^/]+-2026\d{4}/")


def should_skip(rel_posix: str, parts: tuple[str, ...]) -> bool:
    for part in parts:
        if part in GLOBAL_EXCLUDES:
            return True
        if part.endswith((".pyc", ".pyo", ".log", ".db", ".db-shm", ".db-wal")):
            return True
        if part.startswith(".env.") and part != ".env.example":
            return True
    if "deploy/still-production/secrets/" in rel_posix or "deploy/still-production/paddle/" in rel_posix:
        return True
    if "deploy/still-production/releases/" in rel_posix:
        return True
    return False


def copy_file(src: Path, dst: Path, *, dry_run: bool) -> None:
    if dry_run:
        return
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)


CLOUD_ONLY_WORKSPACE_DEPS = (
    "axum",
    "hmac",
    "jsonwebtoken",
    "reqwest",
    "sqlx-core",
    "sqlx-postgres",
    "tokio",
    "tower-http",
    "tracing",
    "tracing-subscriber",
)


def rewrite_desktop_cargo_toml(root_cargo: str) -> str:
    # Remove apps/still-cloud from workspace members and cloud-only workspace deps cleanly.
    updated = re.sub(r'^\s*"apps/still-cloud",\r?\n', "", root_cargo, flags=re.M)
    for dep in CLOUD_ONLY_WORKSPACE_DEPS:
        updated = re.sub(rf"^{re.escape(dep)}\s*=.*\r?\n", "", updated, flags=re.M)
    return updated


def build_standalone_cloud_cargo_toml(root_cargo_path: Path, cloud_cargo_path: Path) -> str:
    root_data = tomllib.loads(root_cargo_path.read_text(encoding="utf-8"))
    cloud_data = tomllib.loads(cloud_cargo_path.read_text(encoding="utf-8"))
    ws_pkg = root_data["workspace"]["package"]
    ws_deps = root_data["workspace"]["dependencies"]

    lines = [
        "[package]",
        f'name = "{cloud_data["package"]["name"]}"',
        f'version = "{ws_pkg["version"]}"',
        f'edition = "{ws_pkg["edition"]}"',
        'license = "AGPL-3.0-only"',
        f'rust-version = "{ws_pkg["rust-version"]}"',
        "",
        "[workspace]",
        'resolver = "2"',
        "",
        "[dependencies]",
    ]
    for name, spec in cloud_data["dependencies"].items():
        ws_val = ws_deps[name]
        if isinstance(ws_val, str):
            base = {"version": ws_val}
        else:
            base = dict(ws_val)
        if isinstance(spec, dict):
            extra_features = spec.get("features", [])
            if extra_features:
                merged = list(dict.fromkeys([*base.get("features", []), *extra_features]))
                base["features"] = merged
            if "default-features" in spec:
                base["default-features"] = spec["default-features"]
        lines.append(format_toml_dep(name, base))

    lines.extend([
        "",
        "[profile.release]",
        'lto = "thin"',
        "codegen-units = 1",
        "strip = true",
        'panic = "abort"',
        "",
    ])
    return "\n".join(lines)


def format_toml_dep(name: str, spec: dict) -> str:
    if set(spec.keys()) == {"version"}:
        return f'{name} = "{spec["version"]}"'
    fields = []
    if "version" in spec:
        fields.append(f'version = "{spec["version"]}"')
    if "default-features" in spec:
        fields.append(f'default-features = {"true" if spec["default-features"] else "false"}')
    if "features" in spec:
        feat_str = ", ".join(f'"{f}"' for f in spec["features"])
        fields.append(f"features = [{feat_str}]")
    return f"{name} = {{ " + ", ".join(fields) + " }"


def rewrite_org_refs(text: str, org: str) -> str:
    if org == "still-app":
        return text
    return text.replace("https://github.com/still-app/", f"https://github.com/{org}/")


def rewrite_public_desktop_links(text: str, org: str) -> str:
    cloud_base = f"https://github.com/{org}/still-cloud"
    replacements = [
        ("(docs/cloud/SELF_HOSTING.md)", f"({cloud_base}#readme)"),
        ("(cloud/SELF_HOSTING.md)", f"({cloud_base}#readme)"),
        ("(cloud/STILL_CLOUD.md#billing)", f"({cloud_base}#readme)"),
        ("(cloud/STILL_CLOUD.md#paddle)", f"({cloud_base}#readme)"),
        ("(cloud/STILL_CLOUD.md#operations)", f"({cloud_base}#readme)"),
        ("(cloud/STILL_CLOUD.md)", f"({cloud_base}#readme)"),
        ("(../apps/still-cloud/LICENSE)", f"({cloud_base}/blob/main/LICENSE)"),
    ]
    for old, new in replacements:
        text = text.replace(old, new)
    return rewrite_org_refs(text, org)


def sanitize_public_audit_doc(text: str, org: str) -> str:
    replacements = [
        ("[Still-macos-universal.zip](../dist/Still-macos-universal.zip)", "`Still-macos-universal.zip`"),
        ("[生产 Paddle 文档](../deploy/still-production/PADDLE.md)", "私有生产运维仓库中的 Paddle 配置文档"),
        ("[官方生产运行手册](../deploy/still-production/README.md)", "私有生产运维仓库运行手册"),
    ]
    for old, new in replacements:
        text = text.replace(old, new)
    text = re.sub(r"真实生产入口为[^\n。]+", "真实生产入口部署在私有托管集群（详见 `still-ops` 私有运维仓库）", text)
    return rewrite_public_desktop_links(text, org)


def export_desktop(out_dir: Path, org: str, *, dry_run: bool) -> int:
    count = 0
    for dirpath, dirnames, filenames in os.walk(ROOT):
        rel_dir = Path(dirpath).relative_to(ROOT)
        dirnames[:] = [
            d for d in dirnames
            if not (Path(dirpath) / d).resolve().is_relative_to(out_dir.resolve())
            if not should_skip((rel_dir / d).as_posix() + "/", (*rel_dir.parts, d))
            and not (rel_dir == Path(".") and d in STILL_DESKTOP_EXCLUDED_TOP)
            and not any(((rel_dir / d).as_posix() + "/").startswith(p) for p in STILL_DESKTOP_EXCLUDED_PREFIXES)
            and not STILL_DESKTOP_EXCLUDED_BRAND_DIR_RE.match((rel_dir / d).as_posix() + "/")
        ]
        for fn in filenames:
            src = Path(dirpath) / fn
            rel = src.relative_to(ROOT)
            rel_posix = rel.as_posix()
            if should_skip(rel_posix, rel.parts):
                continue
            if any(rel_posix.startswith(p) or rel_posix == p.rstrip("/") for p in STILL_DESKTOP_EXCLUDED_PREFIXES):
                continue
            if STILL_DESKTOP_EXCLUDED_BRAND_DIR_RE.match(rel_posix):
                continue
            dst = out_dir / rel
            if rel_posix == "Cargo.toml":
                if not dry_run:
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    content = rewrite_desktop_cargo_toml(src.read_text(encoding="utf-8"))
                    dst.write_text(rewrite_org_refs(content, org), encoding="utf-8")
            elif rel_posix == "docs/AUDIT.md":
                if not dry_run:
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    dst.write_text(sanitize_public_audit_doc(src.read_text(encoding="utf-8"), org), encoding="utf-8")
            elif rel_posix in {"README.md", "README.zh-CN.md", "TRADEMARKS.md", "CONTRIBUTING.md", "SECURITY.md", "docs/OPEN_SOURCE_ARCHITECTURE.md"}:
                if not dry_run:
                    dst.parent.mkdir(parents=True, exist_ok=True)
                    dst.write_text(rewrite_public_desktop_links(src.read_text(encoding="utf-8"), org), encoding="utf-8")
            else:
                copy_file(src, dst, dry_run=dry_run)
            count += 1
    if not dry_run and (out_dir / "Cargo.lock").is_file():
        align_desktop_lockfile(out_dir, ROOT / "Cargo.lock")
    return count


def _align_lockfile(out_dir: Path, source_lock: Path, *, error_context: str) -> None:
    """Prune the selected snapshot's lock graph without selecting new package versions."""
    cargo = shutil.which("cargo")
    if cargo is None:
        candidate = Path.home() / ".cargo/bin" / ("cargo.exe" if os.name == "nt" else "cargo")
        cargo = str(candidate) if candidate.is_file() else None
    if cargo is None:
        raise RuntimeError(f"Cargo is required to export a verified {error_context} lockfile")
    environment = dict(os.environ)
    environment["PATH"] = str(Path(cargo).parent) + os.pathsep + environment.get("PATH", "")
    original = tomllib.loads(source_lock.read_text(encoding="utf-8"))
    locked = {(p["name"], p["version"], p.get("source")) for p in original["package"]}
    shutil.copy2(source_lock, out_dir / "Cargo.lock")
    # Metadata resolves feature-specific dependency edges as well as dropping
    # unrelated workspace members; editing lockfile package names alone cannot.
    result = subprocess.run([cargo, "metadata", "--offline", "--format-version", "1"],
                            cwd=out_dir, env=environment, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(
            f"{error_context.capitalize()} lockfile resolution failed (offline); populate the selected Cargo cache first: "
            + result.stderr[-1500:]
        )
    resolved = tomllib.loads((out_dir / "Cargo.lock").read_text(encoding="utf-8"))
    selected = {(p["name"], p["version"], p.get("source")) for p in resolved["package"]}
    if not selected <= locked:
        raise RuntimeError(f"{error_context.capitalize()} resolution selected packages outside the source snapshot lockfile")
    subprocess.run([cargo, "metadata", "--offline", "--locked", "--format-version", "1"],
                   cwd=out_dir, env=environment, check=True, stdout=subprocess.DEVNULL)


def align_cloud_lockfile(out_dir: Path, source_lock: Path) -> None:
    _align_lockfile(out_dir, source_lock, error_context="standalone Cloud")


def align_desktop_lockfile(out_dir: Path, source_lock: Path) -> None:
    _align_lockfile(out_dir, source_lock, error_context="desktop workspace")
    notices_script = out_dir / "scripts/package_notices.py"
    if notices_script.is_file():
        subprocess.run([sys.executable, str(notices_script)], cwd=out_dir, check=True)


def export_cloud(out_dir: Path, org: str, *, dry_run: bool) -> int:
    """Export only public Cloud compilation inputs and a root-relative self-host recipe."""
    if not dry_run and (out_dir.exists() or out_dir.is_symlink()):
        raise FileExistsError(f"Refusing to overwrite existing Cloud export: {out_dir}")
    cloud_src = ROOT / "apps/still-cloud"
    files = []
    for name in ("src", "migrations", "tests", "assets"):
        base = cloud_src / name
        if base.exists():
            for source in sorted(base.rglob("*")):
                rel = source.relative_to(cloud_src)
                if source.is_file() and not should_skip(rel.as_posix(), rel.parts):
                    if source.is_symlink():
                        raise ValueError(f"Cloud source must not contain symbolic links: {rel}")
                    files.append((source, rel))
    license_path = cloud_src / "LICENSE"
    if not license_path.is_file() or not (cloud_src / "src/main.rs").is_file():
        raise ValueError("Cloud source snapshot must contain src/main.rs and its LICENSE")
    license_text = license_path.read_text(encoding="utf-8")
    if (len(license_text) < 30000 or "GNU AFFERO GENERAL PUBLIC LICENSE" not in license_text
            or "END OF TERMS AND CONDITIONS" not in license_text):
        raise ValueError("Cloud export requires the complete AGPL license text, not a summary")
    files.append((license_path, Path("LICENSE")))
    standalone = build_standalone_cloud_cargo_toml(ROOT / "Cargo.toml", cloud_src / "Cargo.toml")
    recipe = {
        "Cargo.toml": standalone,
        "Dockerfile": """FROM rust:1.97-bookworm AS builder
WORKDIR /workspace
COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY migrations ./migrations
ARG CARGO_BUILD_JOBS=2
RUN cargo build --locked --release --bin still-cloud --jobs "${CARGO_BUILD_JOBS}"

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -o 65532 -g 65532 -m 0750 /var/lib/still-cloud/blobs
COPY --from=builder /workspace/target/release/still-cloud /usr/local/bin/still-cloud
COPY LICENSE /usr/share/licenses/still-cloud/LICENSE
ENV STILL_CLOUD_BLOB_DIR=/var/lib/still-cloud/blobs
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=5s --start-period=15s --retries=5 \
    CMD curl -fsS http://127.0.0.1:8080/readyz || exit 1
ENTRYPOINT ["/usr/local/bin/still-cloud"]
""",
        "docker-compose.yml": """name: still-cloud-self-hosted
services:
  api:
    build:
      context: .
      dockerfile: Dockerfile
    image: still-cloud-self-hosted:local
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    ports:
      - "${STILL_BIND_HOST:-127.0.0.1}:${STILL_PORT:-8080}:8080"
    environment:
      STILL_CLOUD_MODE: self_hosted
      DATABASE_HOST: db
      DATABASE_PORT: "5432"
      DATABASE_NAME: still
      DATABASE_USER: still
      DATABASE_PASSWORD: ${POSTGRES_PASSWORD:?Set POSTGRES_PASSWORD in .env}
      STILL_JWT_SECRET: ${STILL_JWT_SECRET:-}
      STILL_ALLOW_REGISTRATION: ${STILL_ALLOW_REGISTRATION:-true}
      STILL_REGISTRATION_INVITE_CODE: ${STILL_REGISTRATION_INVITE_CODE:-}
      STILL_MAX_USER_BLOB_QUOTA_MB: ${STILL_MAX_USER_BLOB_QUOTA_MB:-4096}
      STILL_CLOUD_BLOB_DIR: /var/lib/still-cloud/blobs
      RUST_LOG: ${RUST_LOG:-still_cloud=info,tower_http=info}
    volumes:
      - still_blobs:/var/lib/still-cloud/blobs
    read_only: true
    tmpfs:
      - /tmp:size=16m,mode=1777
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
  db:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_DB: still
      POSTGRES_USER: still
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?Set POSTGRES_PASSWORD in .env}
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U still -d still"]
      interval: 10s
      timeout: 5s
      retries: 10
    volumes:
      - still_postgres:/var/lib/postgresql/data
    security_opt:
      - no-new-privileges:true
volumes:
  still_postgres:
  still_blobs:
""",
        ".env.example": """# Required. Generate a fresh value with: openssl rand -hex 32
POSTGRES_PASSWORD=
# Optional; empty generates and persists a signing key in still_blobs/.jwt-secret.
STILL_JWT_SECRET=
# Loopback by default. Set an interface reachable by your private LAN if needed.
STILL_BIND_HOST=127.0.0.1
STILL_PORT=8080
STILL_ALLOW_REGISTRATION=true
STILL_REGISTRATION_INVITE_CODE=
STILL_MAX_USER_BLOB_QUOTA_MB=4096
RUST_LOG=still_cloud=info,tower_http=info
""",
        "Caddyfile": """# Optional host-installed Caddy. Point your domain here and replace this name.
# Keep STILL_BIND_HOST=127.0.0.1; adjust the upstream if STILL_PORT is changed.
still.example.com {
    encode zstd gzip
    header {
        Cache-Control "no-store"
        X-Content-Type-Options "nosniff"
        Referrer-Policy "no-referrer"
    }
    reverse_proxy 127.0.0.1:8080
}
""",
        ".dockerignore": ".git\n.github\ntarget\n.env\n.env.*\n!.env.example\n*.log\n*.dump\nbackups\nsecrets\n",
        ".gitignore": "/target/\n.env\n.env.*\n!.env.example\n*.log\n*.dump\n/backups/\n/secrets/\n",
        "README.md": """# Still Cloud

**Self-hostable sync server for Still Desktop.**

English · [简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md) · [License (AGPL-3.0-only)](LICENSE)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/cloud-architecture-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/cloud-architecture-light.png" />
    <img alt="Still Cloud sync server architecture" src="assets/cloud-architecture-light.png" width="100%" />
  </picture>
</p>

Still Cloud is a lightweight Rust and PostgreSQL server that synchronizes wallpaper metadata, favorites, notes, schedules, and bounded wallpaper relays across your devices. In `self_hosted` mode it includes built-in email/password authentication with no external identity provider or billing dependency, and personal wallpaper-source API keys always stay on your client devices.

---

## Quick Start (Docker Compose)

```sh
cp .env.example .env
# Generate a strong database password:
# openssl rand -hex 32
# Edit .env and set POSTGRES_PASSWORD to that value.
chmod 600 .env
docker compose up -d --build
```

Verify the running service:

```sh
curl --fail http://127.0.0.1:8080/readyz
curl --fail http://127.0.0.1:8080/v1/server-info
```

`/v1/server-info` reports `self_hosted` mode and built-in password authentication. In **Still Desktop**, open **Account & Sync**, enter your server URL, click **Detect**, and create an account or sign in.

## Networking & HTTPS

By default, the container binds only to `127.0.0.1:8080`.

- **Private LAN / Tailscale**: Set `STILL_BIND_HOST` to your private interface (or `0.0.0.0`) and allow private-network HTTP in Still Desktop.
- **Public Internet**: Terminate TLS with a reverse proxy. A minimal [Caddyfile](Caddyfile) is included; replace `still.example.com` with your domain and run `caddy run --config Caddyfile`.

## Configuration

Edit `.env` and apply changes with `docker compose up -d`:

| Variable | Default | Description |
| --- | --- | --- |
| `POSTGRES_PASSWORD` | *(required)* | Random PostgreSQL password (must match the initialized volume) |
| `STILL_JWT_SECRET` | *(auto)* | Optional >=32-byte signing key; auto-generated in `still_blobs/.jwt-secret` if omitted |
| `STILL_ALLOW_REGISTRATION` | `true` | Set `false` after creating your accounts |
| `STILL_REGISTRATION_INVITE_CODE` | *(empty)* | Optional invite code required for new registrations |
| `STILL_MAX_USER_BLOB_QUOTA_MB` | `4096` | Wallpaper relay storage quota per user (MiB) |
| `STILL_BIND_HOST` / `STILL_PORT` | `127.0.0.1` / `8080` | Published interface and port |

## API Endpoints

| Scope | Endpoints |
| --- | --- |
| Discovery & probes | `GET /healthz`, `GET /readyz`, `GET /v1/server-info` |
| Built-in auth | `POST /v1/auth/register`, `POST /v1/auth/login`, `POST /v1/auth/refresh`, `POST /v1/auth/logout` |
| Devices | `GET /v1/devices`, `PUT /v1/devices/:id`, `DELETE /v1/devices/:id` |
| Sync & relay | `POST /v1/sync/push`, `GET /v1/sync/pull`, `/v1/wallpaper-sync/*` |
| Account | `GET /v1/account`, `GET /v1/entitlement`, `GET /v1/account/export`, `DELETE /v1/account` |

## Backups & Upgrades

Data persists in the `still_postgres` and `still_blobs` Docker named volumes.

- Before upgrading, stop API writes and back up both volumes (`docker compose exec -T db pg_dump -U still -Fc still > still-backup.dump`, plus `still_blobs/.jwt-secret`).
- Never run `docker compose down -v` during upgrades; that deletes persistent volumes.
- Update source files and run `docker compose up -d --build`. Database migrations run automatically on startup.

## Building from Source

Requires **Rust 1.88+** (Docker build uses `1.97`) and **PostgreSQL 16**.

```sh
export STILL_CLOUD_MODE=self_hosted
export DATABASE_URL=postgres://still:password@127.0.0.1:5432/still
export STILL_CLOUD_BLOB_DIR=./blobs
cargo test --locked
cargo run --locked --release
```
""",
        "CHANGELOG.md": """# Changelog

All notable changes to Still Cloud will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-01

### Added

- Standalone Rust and PostgreSQL (`postgres:16-alpine`) sync server packaged for Docker Compose with read-only root filesystem and included `Caddyfile`.
- Built-in `self_hosted` email/password registration and login (`/v1/auth/*`), PBKDF2-HMAC-SHA256 hashing, HS256 JWT + rotating 256-bit refresh tokens, optional invite codes, and per-IP rate limiting.
- External OIDC JWKS authentication and billing webhook support in `hosted` mode.
- Append-only incremental metadata sync (`POST /v1/sync/push`, `GET /v1/sync/pull`), device registration and revocation (`/v1/devices/*`), and bounded ephemeral wallpaper relay (`/v1/wallpaper-sync/*`).
- Atomic streaming JSON account export (`GET /v1/account/export`) and cascading account deletion (`DELETE /v1/account`).

[Unreleased]: https://github.com/still-app/still-cloud/compare/v0.1.0...main
[0.1.0]: https://github.com/still-app/still-cloud/releases/tag/v0.1.0
""",
        ".github/workflows/ci.yml": """name: CI

on:
  push:
    paths-ignore:
      - '*.md'
      - '.github/ISSUE_TEMPLATE/**'
      - '.github/PULL_REQUEST_TEMPLATE.md'
      - '.github/dependabot.yml'
  pull_request:
    paths-ignore:
      - '*.md'
      - '.github/ISSUE_TEMPLATE/**'
      - '.github/PULL_REQUEST_TEMPLATE.md'
      - '.github/dependabot.yml'

permissions:
  contents: read

concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  rust:
    name: Rust checks
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - uses: dtolnay/rust-toolchain@stable
        with:
          components: clippy, rustfmt
      - uses: Swatinem/rust-cache@v2
      - run: cargo fmt --all -- --check
      - run: cargo clippy --locked --all-targets -- -D warnings
      - run: cargo test --locked
""",
        ".github/dependabot.yml": """version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    labels:
      - "dependencies"
  - package-ecosystem: "cargo"
    directory: "/"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 5
    labels:
      - "dependencies"
  - package-ecosystem: "docker"
    directory: "/"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 3
    labels:
      - "dependencies"
""",
        ".github/PULL_REQUEST_TEMPLATE.md": """## Summary

<!-- Describe what this PR changes and why. -->

## Verification

- [ ] `cargo fmt --all -- --check` passed
- [ ] `cargo clippy --locked --all-targets -- -D warnings` passed
- [ ] `cargo test --locked` passed (note any PostgreSQL integration tests run)

## Checklist

- [ ] Changes preserve `self_hosted` mode with zero external billing or IdP dependencies.
- [ ] Database schema changes include reversible or forward-safe SQL migrations under `migrations/`.
- [ ] No secrets, tokens, or private deployment values are included.
- [ ] Commits are signed off (`git commit -s`) under `AGPL-3.0-only`.
""",
        ".github/ISSUE_TEMPLATE/bug_report.yml": """name: Bug Report
description: Report a bug in Still Cloud Docker deployment, authentication, migrations, or sync API
labels: ["bug"]
body:
  - type: textarea
    id: summary
    attributes:
      label: What happened?
      description: Concise description of the issue and expected behavior.
    validations:
      required: true
  - type: input
    id: deployment
    attributes:
      label: Deployment Method & Version
      placeholder: "e.g. Docker Compose v0.1.0 on Ubuntu 24.04 + Caddy"
    validations:
      required: true
  - type: textarea
    id: logs
    attributes:
      label: Logs or Config Excerpt (redact passwords and secrets)
      render: shell
""",
        ".github/ISSUE_TEMPLATE/config.yml": """blank_issues_enabled: false
contact_links:
  - name: Security Vulnerability (Private)
    url: https://github.com/still-app/still-cloud/security/advisories/new
    about: Report security vulnerabilities privately instead of opening a public issue.
  - name: Self-Hosting Guide
    url: https://still.numolen.com/docs/sync/self-hosting/
    about: Docker Compose setup, environment variables, HTTPS reverse proxy, and backups.
  - name: Still Desktop Issues
    url: https://github.com/still-app/still/issues
    about: Bugs or feature requests for the Still Desktop app.
""",
        "README.zh-CN.md": """# Still Cloud

**面向 Still 桌面端的独立自托管同步服务端。**

[English](README.md) · 简体中文 · [Changelog](CHANGELOG.md) · [开源许可（AGPL-3.0-only）](LICENSE)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/cloud-architecture-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="assets/cloud-architecture-light.png" />
    <img alt="Still Cloud 同步服务端架构" src="assets/cloud-architecture-light.png" width="100%" />
  </picture>
</p>

Still Cloud 是基于 Rust 与 PostgreSQL 的轻量级同步服务端，用于在多台设备之间同步壁纸元数据、收藏、备注、轮播规则与限时壁纸中转。`self_hosted` 模式下内置邮箱/密码认证，无需外部认证中心或订阅系统；用户在桌面端填写的图源个人凭据始终保存在本机，不会上传至服务端。

---

## 快速部署（Docker Compose）

```sh
cp .env.example .env
# 生成高强度随机数据库密码：openssl rand -hex 32
# 将密码写入 .env 中的 POSTGRES_PASSWORD
chmod 600 .env
docker compose up -d --build
```

验证服务就绪：

```sh
curl --fail http://127.0.0.1:8080/readyz
curl --fail http://127.0.0.1:8080/v1/server-info
```

在 **Still 桌面端** 打开 **账户与同步**，填写你的服务器地址并点击 **检测**，随后注册或登录即可。

## 网络、配置与备份

- 默认仅监听 `127.0.0.1:8080`；局域网/内网穿透访问请调整 `STILL_BIND_HOST`，公网部署请配合反向代理或内置 [Caddyfile](Caddyfile) 启用 HTTPS。
- 可通过 `.env` 调整 `STILL_ALLOW_REGISTRATION`、`STILL_REGISTRATION_INVITE_CODE`、`STILL_MAX_USER_BLOB_QUOTA_MB`（默认 `4096` MiB）等参数。
- 持久化数据存放在 `still_postgres` 与 `still_blobs` 两个命名卷中；升级前请使用 `pg_dump` 备份数据库并保留 `.jwt-secret`，切勿执行 `docker compose down -v`。
""",
    }
    if dry_run:
        return len(files) + len(recipe) + 1
    out_dir.mkdir(parents=True)
    for source, relative in files:
        copy_file(source, out_dir / relative, dry_run=False)
    for name, text in recipe.items():
        dst = out_dir / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(rewrite_org_refs(text, org), encoding="utf-8", newline="\n")
    align_cloud_lockfile(out_dir, ROOT / "Cargo.lock")
    return len(files) + len(recipe) + 1


def export_ops(out_dir: Path, org: str, *, dry_run: bool) -> int:
    count = 0
    for sub_rel in ("deploy/still-production", "website"):
        base = ROOT / sub_rel
        if not base.exists():
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            rel_dir = Path(dirpath).relative_to(ROOT)
            dirnames[:] = [
                d for d in dirnames
                if not should_skip((rel_dir / d).as_posix() + "/", (*rel_dir.parts, d))
            ]
            for fn in filenames:
                src = Path(dirpath) / fn
                rel = src.relative_to(ROOT)
                if should_skip(rel.as_posix(), rel.parts):
                    continue
                copy_file(src, out_dir / rel, dry_run=dry_run)
                count += 1
    for extra_doc in ("docs/LAUNCH_KIT.md", "docs/AUDIT.md"):
        src_doc = ROOT / extra_doc
        if src_doc.is_file():
            copy_file(src_doc, out_dir / extra_doc, dry_run=dry_run)
            count += 1
    for extra_tree in ("docs/audit-assets", "docs/verification"):
        tree_root = ROOT / extra_tree
        if tree_root.exists():
            for dirpath, dirnames, filenames in os.walk(tree_root):
                rel_dir = Path(dirpath).relative_to(ROOT)
                dirnames[:] = [d for d in dirnames if not should_skip((rel_dir / d).as_posix() + "/", (*rel_dir.parts, d))]
                for fn in filenames:
                    src = Path(dirpath) / fn
                    rel = src.relative_to(ROOT)
                    if should_skip(rel.as_posix(), rel.parts):
                        continue
                    copy_file(src, out_dir / rel, dry_run=dry_run)
                    count += 1
    if not dry_run:
        (out_dir / ".gitignore").write_text(
            "website/node_modules/\nwebsite/.astro/\nwebsite/dist/\n"
            "deploy/still-production/secrets/\ndeploy/still-production/paddle/\n"
            "deploy/still-production/releases/\n.env\n.env.*\n!.env.example\n*.log\n",
            encoding="utf-8",
        )
        (out_dir / "README.md").write_text(
            f"# {org}/still-ops\n\n"
            "> Private operational repository for Still hosted web and release operations.\n\n"
            "## Repository Layout\n\n"
            "| Path | Purpose |\n"
            "| --- | --- |\n"
            "| `website/` | Official Astro SSR website, localized product pages, docs entrypoints, and account portal |\n"
            "| `deploy/still-production/` | Hosted deployment manifests, backups, identity/CMS configuration, and release tooling |\n"
            "| `docs/LAUNCH_KIT.md`, `docs/AUDIT.md`, `docs/verification/` | Internal audit logs and verification records |\n\n"
            "## Secret Hygiene\n\n"
            "- Keep this repository **PRIVATE**.\n"
            "- Never commit unencrypted secret files, host keys, `.env` overrides, `deploy/still-production/secrets/`, or `deploy/still-production/releases/` archives.\n",
            encoding="utf-8",
        )
    count += 2
    return count


def export_org_profile(out_dir: Path, org: str, *, dry_run: bool) -> int:
    src = ROOT / ".github/org-profile/README.md"
    if not src.is_file():
        return 0
    count = 1
    if not dry_run:
        dst = out_dir / "profile/README.md"
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(rewrite_org_refs(src.read_text(encoding="utf-8"), org), encoding="utf-8", newline="\n")
    assets_dir = ROOT / ".github/org-profile/assets"
    if assets_dir.is_dir():
        for asset in sorted(assets_dir.iterdir()):
            if asset.is_file() and asset.suffix.lower() in {".png", ".svg", ".webp"}:
                copy_file(asset, out_dir / "profile/assets" / asset.name, dry_run=dry_run)
                count += 1

    # Org-wide community health defaults inherited by repositories without overrides.
    for filename in ("CODE_OF_CONDUCT.md", "SECURITY.md"):
        health_src = ROOT / filename
        if health_src.is_file():
            if not dry_run:
                out_dir.mkdir(parents=True, exist_ok=True)
                (out_dir / filename).write_text(
                    rewrite_org_refs(health_src.read_text(encoding="utf-8"), org),
                    encoding="utf-8",
                    newline="\n",
                )
            count += 1

    contrib_src = ROOT / "CONTRIBUTING.md"
    if contrib_src.is_file():
        if not dry_run:
            still_blob = f"https://github.com/{org}/still/blob/main"
            contrib_text = rewrite_org_refs(contrib_src.read_text(encoding="utf-8"), org)
            for rel_link, abs_link in (
                ("(README.md#build-from-source)", f"({still_blob}/README.md#build-from-source)"),
                ("(docs/PLUGIN_DEVELOPMENT.md)", f"({still_blob}/docs/PLUGIN_DEVELOPMENT.md)"),
                ("(docs/PLATFORM_DRIVERS.md)", f"({still_blob}/docs/PLATFORM_DRIVERS.md)"),
                ("(TRADEMARKS.md)", f"({still_blob}/TRADEMARKS.md)"),
            ):
                contrib_text = contrib_text.replace(rel_link, abs_link)
            out_dir.mkdir(parents=True, exist_ok=True)
            (out_dir / "CONTRIBUTING.md").write_text(contrib_text, encoding="utf-8", newline="\n")
        count += 1

    support_text = (
        f"# Support\n\n"
        f"- **Documentation**: [still.numolen.com/docs](https://still.numolen.com/docs/)\n"
        f"- **Questions & Ideas**: [GitHub Discussions](https://github.com/{org}/still/discussions)\n"
        f"- **Desktop Bug Reports**: [{org}/still Issues](https://github.com/{org}/still/issues)\n"
        f"- **Self-Hosted Cloud Issues**: [{org}/still-cloud Issues](https://github.com/{org}/still-cloud/issues)\n"
        f"- **Security Vulnerabilities**: Report privately via GitHub Advisories or `still_support@numolen.com` (see [SECURITY.md](SECURITY.md))\n"
    )
    if not dry_run:
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "SUPPORT.md").write_text(support_text, encoding="utf-8", newline="\n")
    count += 1
    return count


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "export-repos")
    parser.add_argument("--org", default="still-app", help="Target GitHub organization slug")
    parser.add_argument("--only", choices=("all", "desktop", "cloud", "ops", "profile"), default="all",
                        help="Select one export; Cloud is always standalone with a verified lockfile")
    parser.add_argument("--dry-run", action="store_true", help="Count files without writing")
    parser.add_argument("--refresh-lockfiles", action="store_true", help="Refresh desktop lockfile and notices (Cloud always verifies its own lockfile)")
    args = parser.parse_args()
    if not args.dry_run and (args.output.exists() or args.output.is_symlink()):
        parser.error(f"Refusing to overwrite existing output: {args.output}; choose a new directory")
    out = args.output.resolve()
    targets = {
        "desktop": ("still", export_desktop),
        "cloud": ("still-cloud", export_cloud),
        "ops": ("still-ops", export_ops),
        "profile": ("dot-github", export_org_profile),
    }
    selected = targets if args.only == "all" else {args.only: targets[args.only]}
    if not args.dry_run:
        out.mkdir(parents=True, exist_ok=False)
    counts = {}
    for kind, (directory, export) in selected.items():
        counts[kind] = export(out / directory, args.org, dry_run=args.dry_run)
    if args.refresh_lockfiles and not args.dry_run and "desktop" in selected:
        cargo = shutil.which("cargo")
        if not cargo:
            raise SystemExit("cargo is required for --refresh-lockfiles")
        desktop_dir = out / "still"
        subprocess.run([cargo, "metadata", "--format-version", "1"], cwd=desktop_dir,
                       check=True, stdout=subprocess.DEVNULL)
        notices_script = desktop_dir / "scripts/package_notices.py"
        if notices_script.is_file():
            subprocess.run([sys.executable, str(notices_script)], cwd=desktop_dir, check=True)
    mode = "DRY-RUN" if args.dry_run else "EXPORTED"
    print(f"[{mode}] Local export for organization label: {args.org}")
    for kind, count in counts.items():
        directory = selected[kind][0]
        print(f"  {kind}: {count} files -> {out / directory}")


if __name__ == "__main__":
    main()
