"""Unit tests for scripts/verify_creem_e2e.py using a local mock HTTP server."""

from __future__ import annotations

import http.server
import json
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "verify_creem_e2e.py"


class _MockCreemCloudHandler(http.server.BaseHTTPRequestHandler):
    token = "test-bearer-token-123"
    active = False

    def log_message(self, format: str, *args) -> None:
        return

    def _send(self, code: int, payload: dict) -> None:
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        if self.headers.get("Authorization") != f"Bearer {self.token}":
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == "/v1/billing":
            self._send(
                200,
                {
                    "provider": "creem",
                    "available": True,
                    "hasActiveSubscription": self.active,
                },
            )
            return
        if self.path == "/v1/entitlement":
            self._send(
                200,
                {
                    "plan": "lifetime" if self.active else "free",
                    "status": "active" if self.active else "inactive",
                    "source": "creem" if self.active else "none",
                },
            )
            return
        self._send(404, {"error": "not_found"})

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", "0"))
        _body = self.rfile.read(length)
        if self.path == "/webhooks/creem":
            if self.headers.get("creem-signature") == "00" * 32:
                self._send(403, {"error": "invalid_signature"})
                return
            self._send(200, {"ok": True})
            return
        if self.headers.get("Authorization") != f"Bearer {self.token}":
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == "/v1/billing/checkout":
            if self.active:
                self._send(409, {"error": "subscription_in_use"})
                return
            self._send(200, {"url": "https://checkout.creem.io/test/ch_123"})
            return
        self._send(404, {"error": "not_found"})


class VerifyCreemE2ETest(unittest.TestCase):
    def test_verify_creem_e2e_cli_against_local_http_double(self) -> None:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _MockCreemCloudHandler)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                token_file = Path(tmp) / "token.txt"
                secret_file = Path(tmp) / "webhook.secret"
                token_file.write_text(_MockCreemCloudHandler.token + "\n", encoding="utf-8")
                secret_file.write_text("whsec_test_1234567890\n", encoding="utf-8")
                proc = subprocess.run(
                    [
                        sys.executable,
                        str(SCRIPT),
                        "--base-url",
                        f"http://127.0.0.1:{port}",
                        "--token-file",
                        str(token_file),
                        "--webhook-secret-file",
                        str(secret_file),
                    ],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertIn("provider=creem available=True", proc.stdout)
                self.assertIn("Forged webhook signature properly rejected with HTTP 403", proc.stdout)
                self.assertIn("https://checkout.creem.io/test/ch_123", proc.stdout)
                self.assertNotIn(_MockCreemCloudHandler.token, proc.stdout)
                self.assertNotIn("whsec_test_1234567890", proc.stdout)
        finally:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    unittest.main()
