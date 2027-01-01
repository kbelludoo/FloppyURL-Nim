"""Offline reader tests via the actual Nim CLI; no network or JS execution."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

BIN = str(Path(sys.argv.pop(1)).resolve())
BASE = "https://example.invalid/guide/index.html"
CODE = 'if true:\n    echo "two  spaces"\n    echo "done"'
FIXTURE = f"""<!doctype html><html><head><title>Test &amp; Page</title>
<style>p {{ display:none }}</style></head><body>
<h1>Technical test – ação</h1><p>Cost R$ 19,90; exact value 0.0025.</p>
<form><label>Required parameter</label><button>Confirm test</button>
<input value="SECRET_FIXTURE"><textarea>SECRET_TEXTAREA</textarea></form>
<table><tr><th>Measure</th><th colspan="2">Value</th></tr>
<tr><td>latency</td><td>17 ms</td><td>p99</td></tr></table>
<pre>{CODE}</pre><a HREF="../manual?q=a&amp;b=2">Manual</a>
<a href="https://example.invalid/guide/other">Other</a>
<img alt="Diagram legend" src="fixture.png">
<div hidden>HIDDEN_FIXTURE</div>
<script>if (a < b) {{ console.log("SCRIPT_FIXTURE") }}</script>
</body></html>"""


def invoke(data=None, args=("--read",), raw=None):
    if raw is None:
        raw = json.dumps(data, ensure_ascii=False)
    with tempfile.TemporaryDirectory(prefix="reader-test-") as tmp:
        env = {"PATH": os.environ.get("PATH", ""), "HOME": tmp,
               "USERPROFILE": tmp, "NO_PROXY": "*"}
        if os.name == "nt":
            env["SystemRoot"] = os.environ["SystemRoot"]
        p = subprocess.run([BIN, *args], input=raw.encode(), cwd=tmp, env=env,
                           capture_output=True, timeout=10)
        return p.returncode, json.loads(p.stdout), p.stderr


def request(body=FIXTURE, **kw):
    return dict(url=BASE, http_status=200, content_type="text/html; charset=utf-8",
                body=body) | kw


class ReaderTests(unittest.TestCase):
    def test_fidelity_and_provenance(self):
        c, data, _ = invoke(request())
        self.assertEqual(c, 0)
        self.assertTrue(data["ok"])
        self.assertFalse(data["fetch_performed"])
        self.assertEqual(data["source_url"], BASE)
        self.assertEqual(data["http_status"], 200)
        self.assertEqual(data["source_sha256"], hashlib.sha256(FIXTURE.encode()).hexdigest())
        self.assertEqual(data["title"], "Test & Page")
        self.assertEqual(data["parser_error_count"], 0)
        self.assertFalse(data["preprocess_incomplete"])
        for fact in ["ação", "19,90", "0.0025", "17 ms", "Required parameter",
                     "Confirm test", "Diagram legend"]:
            self.assertIn(fact, data["text"])
        self.assertEqual(data["pre_blocks"], [CODE])
        self.assertIn(CODE, data["text"])
        self.assertEqual(data["links"][0], {"url": "https://example.invalid/manual?q=a&b=2",
                                            "label": "Manual"})
        self.assertEqual(data["tables"][0][0][1]["colspan"], "2")
        self.assertEqual(data["tables"][0][1][1]["text"], "17 ms")
        for excluded in ["SECRET_FIXTURE", "SECRET_TEXTAREA", "HIDDEN_FIXTURE", "SCRIPT_FIXTURE"]:
            self.assertNotIn(excluded, json.dumps(data))
        self.assertEqual(data["omitted_input_controls"], 2)

    def test_source_error_does_not_become_content(self):
        for code in [301, 401, 403, 404, 500]:
            rc, data, _ = invoke(request("PRIVATE_ERROR_BODY", http_status=code))
            self.assertNotEqual(rc, 0)
            self.assertFalse(data["ok"])
            self.assertEqual(data["http_status"], code)
            self.assertNotIn("PRIVATE_ERROR_BODY", json.dumps(data))

    def test_plain_snapshot_no_fabricated_http_status(self):
        plain = "linha  um\n    linha dois\n"
        rc, data, _ = invoke(request(plain, content_type="text/plain", http_status=None))
        self.assertEqual(rc, 0)
        self.assertIsNone(data["http_status"])
        self.assertEqual(data["text"], plain)
        self.assertFalse(data["fetch_performed"])

    def test_link_allowlist_and_base(self):
        h = """<html><head><base href="/docs/"></head><body>
        <a href="manual">good</a><a href="javascript:alert(1)">bad</a>
        <a href="file:///tmp/example">local</a><a href="http://127.0.0.1/">private</a>
        <a href="https://u:p@example.invalid/">credentials</a></body></html>"""
        c, data, _ = invoke(request(h))
        self.assertEqual(c, 0)
        self.assertEqual(data["link_base"], "https://example.invalid/docs/")
        self.assertEqual(data["links"], [{"url":"https://example.invalid/docs/manual","label":"good"}])
        self.assertNotEqual(invoke(request(url="http://localhost/"))[0], 0)

    def test_no_script_and_incomplete_reported(self):
        rc, data, _ = invoke(request("<p>Visible</p><script>not closed"))
        self.assertEqual(rc, 0)
        self.assertTrue(data["preprocess_incomplete"])
        self.assertIn("Visible", data["text"])
        self.assertNotIn("not closed", data["text"])

    def test_limits_and_malformed(self):
        for req in [request("x"*(1024*1024+1)), request(content_type="application/octet-stream"),
                    request(http_status="200"), {"url":BASE}]:
            rc, d, _ = invoke(req)
            self.assertNotEqual(rc, 0)
            self.assertFalse(d["ok"])
        rc, d, _ = invoke(raw="{broken")
        self.assertNotEqual(rc, 0)
        self.assertFalse(d["ok"])
        rc, d, _ = invoke(request(), args=("--read","--serve"))
        self.assertNotEqual(rc, 0)
        self.assertFalse(d["ok"])

if __name__ == "__main__":
    unittest.main()
