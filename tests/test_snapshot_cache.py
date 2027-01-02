"""Offline synthetic integration tests for the native Linux wrapper."""
import concurrent.futures as cf
import hashlib, json, os, pathlib, stat, subprocess, time, tempfile, atexit
SRC = pathlib.Path(__file__).resolve().parents[1] / "src" / "snapshot_cache.nim"
READER = pathlib.Path(os.environ["FLOPPY_READER"]).resolve()
PIN = os.environ["FLOPPY_READER_SHA256"]
assert hashlib.sha256(READER.read_bytes()).hexdigest()==PIN, "audited reader pin mismatch"
TMP = tempfile.TemporaryDirectory(prefix="floppy-snapshot-tests-")
atexit.register(TMP.cleanup)
D = pathlib.Path(TMP.name)
B = D / "snapshot-cache"
STORE = D / "store"
STORE.mkdir(mode=0o700)
MARKER = STORE / ".floppy-snapshot-cache-v1"
MARKER.write_text("floppy.snapshot-answer-cache.v1\n")
MARKER.chmod(0o600)
NIM = os.environ.get("NIM","nim")
def build(binary,pin):
    subprocess.run([NIM,"c","-d:release","--hints:off","--nimcache:"+str(D/"nimcache"),
        "--out:"+str(binary),"-d:ReaderPath="+str(READER),"-d:ReaderSha256="+pin,
        "-d:CacheDir="+str(STORE),"-d:PublicOrigin=https://github.com",
        "-d:MaxEntries=4",str(SRC)],check=True,timeout=120)
build(B,PIN)
SCOPE = "--synthetic-snapshot"
N = 0
def check(name, ok):
    global N
    assert ok, name
    N += 1
    print("PASS", name, flush=True)
def sample(body="The sample public answer is amber fruit.", query="amber fruit", url="https://public.example/"):
    return json.dumps(dict(url=url,body=body,content_type="text/plain",view="answer",query=query),ensure_ascii=False,separators=(",",":")).encode()
def run(raw, scope=SCOPE):
    return subprocess.run([B,scope],input=raw,capture_output=True,timeout=10)
def status(r,s,n):
    return r.returncode==0 and r.stderr==f"cache_status={s} reader_executions={n}\n".encode()
def fresh():
    # Only delete own generated files in dedicated temporary store.
    for p in STORE.iterdir():
        if p.name.startswith("snapshot-") and p.name.endswith(".json") or p.name in [".snapshot-cache.lock",".snapshot-cache.write.tmp"]:p.unlink()
def onefile():
    fs=list(STORE.glob("snapshot-*.json"));assert len(fs)==1
    return fs[0]
def mutate(p, fn):
    j=json.loads(p.read_text());fn(j);p.write_text(json.dumps(j))
fresh()
x=sample()
cold=run(x); warm=run(x)
direct=subprocess.run([READER,"--read"],input=x,capture_output=True,timeout=10)
check("cold executes actual reader once",status(cold,"miss",1))
check("warm does not execute reader",status(warm,"hit",0))
check("cold warm and direct outputs byte identical",cold.stdout==warm.stdout==direct.stdout)
j=json.loads(warm.stdout)
check("actual evidence and offset verified",j["evidence_found"] and j["evidence"][0]["text"]=="The sample public answer is amber fruit." and j["evidence"][0]["start_byte"]==0 and j["evidence"][0]["end_byte"]==40)
print("RESULT_SHA256",hashlib.sha256(warm.stdout).hexdigest())
p=onefile()
check("private directory and entry modes",stat.S_IMODE(STORE.stat().st_mode)==0o700 and stat.S_IMODE(p.stat().st_mode)==0o600 and stat.S_IMODE((STORE/".snapshot-cache.lock").stat().st_mode)==0o600)
check("exact input-byte key includes whitespace",status(run(x+b"\n"),"miss",1))
check("different query misses",status(run(sample(query="sample public")),"miss",1))
check("different body misses",status(run(sample(body="The sample amber fruit is different.")),"miss",1))
# Exact first two lines of FloppyURL-Nim/src/sha256.nim at de33b363...
public=sample(body="## SHA-256 implementation in pure Nim (RFC 6234)\n## Zero external dependencies.",
    query="SHA-256 pure Nim dependencies",url="https://github.com/kbelludoo/FloppyURL-Nim/blob/de33b3631e53f1c804167bbbb97ef41d728311ef/src/sha256.nim")
pc=run(public,"--public-snapshot");pw=run(public,"--public-snapshot")
pd=subprocess.run([READER,"--read"],input=public,capture_output=True,timeout=10)
check("configured public source exact cold warm and direct",status(pc,"miss",1) and status(pw,"hit",0) and pc.stdout==pw.stdout==pd.stdout and json.loads(pw.stdout)["evidence_found"])
check("public source not accepted as synthetic",run(public).returncode==2)
check("entry count bounded under eviction",len(list(STORE.glob("snapshot-*.json")))<=4)
fresh(); x=sample()
run(x);p=onefile();mutate(p,lambda j:j.update(created=int(time.time())-601))
check("expired entry is miss",status(run(x),"miss",1))
p=onefile();mutate(p,lambda j:j.update(created=int(time.time())+100))
check("future timestamp is miss",status(run(x),"miss",1))
p=onefile();p.write_bytes(b"{broken")
check("malformed envelope is miss",status(run(x),"miss",1))
p=onefile();mutate(p,lambda j:j.update(result=j["result"].replace("amber","copper")))
check("result integrity corruption miss",status(run(x),"miss",1))
def tamper(j):
    r=json.loads(j["result"]);r["evidence"][0]["end_byte"]=1
    j["result"]=json.dumps(r);j["result_sha256"]=hashlib.sha256(j["result"].encode()).hexdigest()
mutate(onefile(),tamper)
check("rehashed invalid evidence offset still misses",status(run(x),"miss",1))
p=onefile();mutate(p,lambda j:j.update(reader_sha256="0"*64))
check("wrong reader provenance is miss",status(run(x),"miss",1))
p=onefile();p.chmod(0o644)
check("unsafe entry permissions cause miss",status(run(x),"miss",1) and stat.S_IMODE(onefile().stat().st_mode)==0o600)
p=onefile();p.unlink();sentinel=D/"outside-sentinel";sentinel.write_text("untouched");p.symlink_to(sentinel)
check("entry symlink never followed",status(run(x),"miss",1) and sentinel.read_text()=="untouched" and not p.is_symlink())
fresh(); STORE.chmod(0o755)
try:
    check("unsafe cache directory bypasses without writing",status(run(x),"bypass",1) and len(list(STORE.iterdir()))==1)
finally:STORE.chmod(0o700)
(STORE/".snapshot-cache.lock").symlink_to(sentinel)
check("lock symlink bypasses without writing",status(run(x),"bypass",1) and sentinel.read_text()=="untouched")
fresh()
old=D/"store.saved";STORE.rename(old);STORE.symlink_to(old,target_is_directory=True)
try:check("cache directory symlink rejected",status(run(x),"bypass",1) and len(list(old.iterdir()))==1)
finally:STORE.unlink();old.rename(STORE)
fresh()
marker_saved=D/"marker.saved";MARKER.rename(marker_saved)
try:check("unmarked store bypasses without writing",status(run(x),"bypass",1) and len(list(STORE.iterdir()))==0)
finally:marker_saved.rename(MARKER)
MARKER.rename(marker_saved);MARKER.symlink_to(marker_saved)
try:check("marker symlink refuses cache",status(run(x),"bypass",1))
finally:MARKER.unlink();marker_saved.rename(MARKER)
unrelated=STORE/("a"*64+".json");unrelated.write_text("unrelated")
run(x)
check("unrelated hash filename untouched",unrelated.read_text()=="unrelated")
unrelated.unlink()
p=onefile();p.unlink();os.mkfifo(p,0o600)
check("FIFO cache entry never blocks",status(run(x),"miss",1))
fresh();os.mkfifo(STORE/".snapshot-cache.lock",0o600)
check("FIFO lock bypasses without writing",status(run(x),"bypass",1))
fresh()
fresh()
with cf.ThreadPoolExecutor(max_workers=12) as pool:
    rs=list(pool.map(lambda _:run(x),range(12)))
misses=sum(status(r,"miss",1) for r in rs);hits=sum(status(r,"hit",0) for r in rs)
print("CONCURRENT_REQUESTS",len(rs),"MISS",misses,"HIT",hits)
check("concurrent identical requests collapse to one actual read",misses==1 and hits==11 and len({r.stdout for r in rs})==1 and len(list(STORE.glob("snapshot-*.json")))==1)
check("no abandoned temp after concurrency",not (STORE/".snapshot-cache.write.tmp").exists())
for name,raw,scope in [
 ("credential-like body",sample(body="Synthetic password=TEST_ONLY"),SCOPE),
 ("credential-like query",sample(query="api_key=TEST_ONLY"),SCOPE),
 ("private host", sample(url="https://127.0.0.1/"), SCOPE),
 ("lookalike origin", sample(url="https://public.example.evil.invalid/"), SCOPE),
 ("URL userinfo",sample(url="https://public.example@evil.invalid/"),SCOPE),
 ("URL query token",sample(url="https://public.example/?access_token=FAKE"),SCOPE),
 ("public origin mismatch",sample(url="https://example.org/"),"--public-snapshot"),
 ("unapproved scope",sample(),"--other"),
 ("unknown field",x[:-1]+b',"authorization":"FAKE_SECRET"}',SCOPE),
 ("duplicate key",x[:-1]+b',"url":"https://public.example/"}',SCOPE),
 ("deep JSON",b'{"x":'+b'['*20000+b']'*20000+b'}',SCOPE),
 ("trailing JSON",x+b'{}',SCOPE),
 ("trailing comma",x[:-1]+b',}',SCOPE),
 ("invalid UTF8",x[:-1]+b'\xff}',SCOPE),
 ("oversized body",sample(body="x"*(128*1024+1)),SCOPE),
 ("oversized raw",x+b' '*(256*1024),SCOPE),
 ("unsupported type",x.replace(b'text/plain',b'text/html'),SCOPE),
 ("unsupported view",x.replace(b'"answer"',b'"full"'),SCOPE)]:
    r=run(raw,scope)
    check("reject "+name,r.returncode==2 and not r.stdout and b"FAKE_SECRET" not in r.stderr and b"reader_executions" not in r.stderr)
fresh()
u=sample(body="Café e maçã: evidência pública em português.",query="maçã evidência")
uc=run(u);uw=run(u)
check("UTF-8 evidence actual reader works",status(uc,"miss",1) and status(uw,"hit",0) and uc.stdout==uw.stdout)
n=sample(query="notpresentxyz")
nc=run(n);nw=run(n)
check("negative evidence deterministic and cacheable",status(nc,"miss",1) and status(nw,"hit",0) and not json.loads(nw.stdout)["evidence_found"])
# Measurements on synthetic sample, not a production rate claim; hash verification
# happens each CLI invocation, so speed benefit isn't guaranteed on tiny inputs.
fresh();run(x)
def timings(fn):
    values=[]
    for _ in range(25):
        t=time.perf_counter_ns();r=fn();assert r.returncode==0
        values.append((time.perf_counter_ns()-t)/1e6)
    return sorted(values)
w=timings(lambda:run(x));d=timings(lambda:subprocess.run([READER,"--read"],input=x,capture_output=True,timeout=10))
print("TIMING_MS_MEDIAN warm=%.3f direct=%.3f"%(w[len(w)//2],d[len(d)//2]))
wrong=D/"wrong-pin"
build(wrong,"0"*64)
bad=subprocess.run([wrong,SCOPE],input=x,capture_output=True,timeout=10)
check("wrong audited-reader SHA fails closed",bad.returncode==2 and not bad.stdout)
print("PASS_COUNT",N)

