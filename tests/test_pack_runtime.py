"""Independent stdlib oracle for the native CLI and local-only HTTP /pack.
Usage: python tests/test_pack_runtime.py /absolute/path/to/floppy-server-nim
No browser, external HTTP, credentials, proxy or service deployment.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zlib

binary = str(Path(sys.argv[1]).resolve())
url = "https://example.invalid/PRIVATE_URL_789"
fixture = "<html><body><p>PRIVATE_TEXT_456</p>" + "<p>repeated</p>" * 1000 + "</body></html>"


def rows(work):
    return [json.loads(line) for line in
            (work / "mini_ia.observations.jsonl").read_text().splitlines()]


def oracle(res, row):
    encoded = res["boot_url"].split(";")[-1]
    packed = base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4))
    decoded = zlib.decompress(packed, wbits=-15).decode("utf-8")
    assert hashlib.sha256(encoded.encode()).hexdigest() == res["sha256"]
    assert len(packed) == res["compressed_bytes"] == row["compressed_bytes"]
    assert len(encoded) == res["encoded_chars"] == row["encoded_chars"]
    assert len(decoded.encode()) == row["packed_input_bytes"]
    assert row["original_bytes"] == res["original_bytes"]
    assert row["suggested_level"] == res["nivel_mini_ia"]
    assert row["timeout_suggested_ms"] == res["timeout_socks_ms"]
    assert row["action_applied"] == (res["nivel_mini_ia"] != 0)
    assert row["reward"] is None and row["timeout_applied"] is False
    assert row["schema"] == 1 and row["elapsed_us"] >= 0
    assert "PRIVATE_URL_789" not in json.dumps(row)
    assert "PRIVATE_TEXT_456" not in json.dumps(row)
    assert res["sha256"] not in json.dumps(row)
    return decoded


def isolated_env(work):
    env = {"PATH": os.environ.get("PATH", ""), "HOME": str(work),
           "USERPROFILE": str(work), "NO_PROXY": "127.0.0.1,localhost"}
    if os.name == "nt":
        env["SystemRoot"] = os.environ["SystemRoot"]
    return env


with tempfile.TemporaryDirectory(prefix="floppy_pack_cli_") as tmp:
    work = Path(tmp)
    for i in range(2):
        p = subprocess.run([binary, "--pack", url], cwd=work,
                           env=isolated_env(work), capture_output=True,
                           text=True, check=True, timeout=10)
        r = json.loads(p.stdout)
        obs = rows(work)
        assert len(obs) == i + 1
        decoded = oracle(r, obs[-1])
        assert "PocketWeb Pure Nim" in decoded
        assert url in decoded
        assert not (work / "mini_ia.log").exists()
    print("[OK] CLI real, append, deflate e SHA-256 independentes")

with tempfile.TemporaryDirectory(prefix="floppy_pack_http_") as tmp:
    work = Path(tmp)
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    proc = subprocess.Popen([binary, "--serve", str(port), "--bind", "127.0.0.1"],
                            cwd=work, env=isolated_env(work),
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.monotonic() + 10
        while True:
            assert proc.poll() is None, "local server exited"
            try:
                with opener.open(base + "/livez", timeout=1) as r:
                    assert r.status == 200
                break
            except (OSError, urllib.error.URLError):
                if time.monotonic() > deadline:
                    raise
                time.sleep(0.05)
        for i, html in enumerate((fixture, "<p>small</p>", fixture)):
            req = urllib.request.Request(base + "/pack",
                   data=json.dumps({"url": url, "html": html}).encode(),
                   headers={"Content-Type": "application/json"}, method="POST")
            with opener.open(req, timeout=10) as r:
                assert r.status == 201
                res = json.load(r)
            obs = rows(work)
            assert len(obs) == i + 1
            decoded = oracle(res, obs[-1])
            if html == fixture:
                assert "PRIVATE_TEXT_456" in decoded
                assert decoded.count("<p>repeated</p>") == 1000
            else:
                assert "<p>small</p>" in decoded
            assert not (work / "mini_ia.log").exists()
        print("[OK] HTTP /pack real, 3 pedidos locais, oraculo e privacidade")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
