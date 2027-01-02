import subprocess,json,pathlib
base=pathlib.Path(__file__).resolve().parent
raw=json.dumps(dict(url="https://public.example/",body="amber fruit "+("x"* (131072-len("amber fruit "))),content_type="text/plain",view="answer",query=("amber "*42+"kiwi")),separators=(",",":")).encode()
for exe in ("cache-win.exe","bridge-win.exe","reader-win.exe"):
    flag="--read" if exe=="reader-win.exe" else "--synthetic-snapshot"
    r=subprocess.run([str(base/exe),flag],input=raw,capture_output=True,timeout=20)
    assert r.returncode==0,(exe,r.returncode,r.stderr)
    if exe=="cache-win.exe": expected=r.stdout
    else:assert expected==r.stdout
print("PASS exact 128 KiB body and 256-byte query direct/cache/bridge parity")
