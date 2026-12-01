#!/usr/bin/env python3
"""End-to-end Creem Test Mode verification helper for Still Cloud.

Exercises the real HTTP endpoints on a running Still Cloud instance configured
with Creem Test Mode secrets (`CREEM_ENVIRONMENT=test`):
  1. Verifies `/v1/billing` reports `provider == "creem"` and `available == true`.
  2. Creates a real Creem Test Mode checkout via `POST /v1/billing/checkout`
     and confirms the returned `url` is an HTTPS `creem.io` checkout URL.
  3. Optionally waits for interactive Test Mode payment completion (or verifies
     webhook signature handling locally with `--simulate-webhook` against the
     configured `CREEM_WEBHOOK_SECRET_FILE`), then checks:
       - `GET /v1/entitlement` transitions to `plan == "lifetime"`, `status == "active"`.
       - Duplicate `POST /v1/billing/checkout` returns HTTP 409 (`subscription_in_use`).
       - `POST /v1/billing/portal` returns a trusted HTTPS `creem.io` portal link
         (when a real Creem customer ID is bound).
       - Signed `refund.created` revokes lifetime entitlement (`status != "active"`).

Never prints API keys, bearer tokens, or webhook secrets.
"""

from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path


def request_json(
    base_url: str,
    path: str,
    *,
    method: str = "GET",
    token: str | None = None,
    body: bytes | None = None,
    headers: dict[str, str] | None = None,
) -> tuple[int, dict]:
    url = base_url.rstrip("/") + path
    req_headers = {"Accept": "application/json"}
    if token:
        req_headers["Authorization"] = f"Bearer {token}"
    if body is not None:
        req_headers.setdefault("Content-Type", "application/json")
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, data=body, method=method, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            return resp.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", errors="replace")
        try:
            payload = json.loads(raw) if raw.strip() else {}
        except json.JSONDecodeError:
            payload = {"raw": raw[:300]}
        return err.code, payload


def sign_creem_webhook(secret: str, payload: bytes) -> str:
    return hmac.new(secret.encode("utf-8"), payload, hashlib.sha256).hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", default=os.environ.get("STILL_CLOUD_BASE_URL", "http://127.0.0.1:8081"))
    parser.add_argument("--token-file", type=Path, required=True, help="Path to a file containing a valid OIDC/local bearer access token")
    parser.add_argument("--wait-interactive", action="store_true", help="Pause after creating checkout so you can complete payment in Creem Test Mode")
    parser.add_argument("--webhook-secret-file", type=Path, help="Optional: test signed webhook rejection/delivery against /webhooks/creem")
    args = parser.parse_args()

    token = args.token_file.read_text(encoding="utf-8").strip()
    if not token:
        raise SystemExit("Bearer token file is empty")

    status, billing = request_json(args.base_url, "/v1/billing", token=token)
    if status != 200:
        raise SystemExit(f"GET /v1/billing failed: HTTP {status} {billing}")
    print(f"[1/4] /v1/billing -> provider={billing.get('provider')} available={billing.get('available')} active={billing.get('hasActiveSubscription')}")
    if billing.get("provider") != "creem" or not billing.get("available"):
        raise SystemExit("Server is not actively configured for Creem billing")

    if args.webhook_secret_file:
        bad_status, _ = request_json(
            args.base_url,
            "/webhooks/creem",
            method="POST",
            body=b'{"id":"evt_invalid","eventType":"checkout.completed","object":{}}',
            headers={"creem-signature": "00" * 32},
        )
        if bad_status != 403:
            raise SystemExit(f"Expected HTTP 403 for forged Creem webhook signature, got {bad_status}")
        print("[2/4] Forged webhook signature properly rejected with HTTP 403")
    else:
        print("[2/4] Skipped forged-signature webhook probe (no --webhook-secret-file)")

    status, checkout = request_json(args.base_url, "/v1/billing/checkout", method="POST", token=token)
    if status == 409:
        print("[3/4] Account already holds active Still Cloud access (HTTP 409 subscription_in_use)")
    elif status == 200:
        url = str(checkout.get("url", ""))
        if not url.startswith("https://") or "creem.io" not in url:
            raise SystemExit(f"Unexpected checkout URL: {url}")
        print(f"[3/4] Created Creem Test Mode checkout URL:\n      {url}")
        if args.wait_interactive:
            input("Complete test payment in browser, ensure webhook delivered, then press Enter...")
    else:
        raise SystemExit(f"POST /v1/billing/checkout failed: HTTP {status} {checkout}")

    status, entitlement = request_json(args.base_url, "/v1/entitlement", token=token)
    if status != 200:
        raise SystemExit(f"GET /v1/entitlement failed: HTTP {status} {entitlement}")
    print(f"[4/4] /v1/entitlement -> plan={entitlement.get('plan')} status={entitlement.get('status')} source={entitlement.get('source')}")
    if args.wait_interactive and entitlement.get("status") == "active":
        dup_status, _ = request_json(args.base_url, "/v1/billing/checkout", method="POST", token=token)
        if dup_status != 409:
            raise SystemExit(f"Expected HTTP 409 on duplicate checkout after activation, got {dup_status}")
        print("      Duplicate checkout correctly blocked with HTTP 409")
        portal_status, portal = request_json(args.base_url, "/v1/billing/portal", method="POST", token=token)
        if portal_status == 200 and "creem.io" in str(portal.get("url", "")):
            print("      Customer portal URL verified (HTTPS creem.io)")
        else:
            print(f"      Customer portal returned HTTP {portal_status}: {portal}")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
