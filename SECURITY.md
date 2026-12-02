# Security Policy

Still minimizes its trust surface by isolating plugins in a zero-WASI WebAssembly sandbox and keeping personal source credentials on device. We take security reports seriously across the desktop app, plugin host, native platform drivers, LAN TLS sync, and Still Cloud.

## Reporting a Vulnerability

**Please do not report security vulnerabilities in public GitHub issues.**

Instead, use one of the following private channels:

1. **GitHub Private Vulnerability Reporting** (preferred): Open a draft advisory in the **Security → Advisories** tab of [`still-app/still`](https://github.com/still-app/still/security/advisories) or [`still-app/still-cloud`](https://github.com/still-app/still-cloud/security/advisories).
2. **Email**: Send details to `still_support@numolen.com`.

Please include:
- Affected component and version (e.g., Still Desktop 0.1.0, Linux driver, Still Cloud, or specific plugin ID).
- Reproduction steps, proof of concept, or relevant logs (redacting personal tokens/keys).
- Expected impact and any suggested mitigation.

## Response Targets

- **Acknowledgment**: Within 72 hours.
- **Triage & Severity Assessment**: Within 7 days.
- **Fix & Coordinated Disclosure**: Critical issues (sandbox escape, credential exfiltration, arbitrary command execution, auth bypass) are prioritized for immediate patch releases.

## Security Boundaries & Scope

In-scope security invariants:
- **Wasm Plugin Sandbox**: Plugins have no direct filesystem, network, or process access; all host requests pass strict domain allowlists, SSRF checks, size/time bounds, and secret-reference isolation.
- **Platform Drivers**: Explicit trust/fingerprint verification, strict argument escaping, and minimal environment forwarding.
- **Local Storage**: Owner-only permissions (`0600` / Windows owner DACL) on tokens, device keys, and private credentials; `age`-encrypted local backups.
- **LAN & Cloud Sync**: TLS 1.3 peer verification on LAN, OIDC/JWT validation and HMAC-SHA256 webhook signature verification (Creem) on Still Cloud.
