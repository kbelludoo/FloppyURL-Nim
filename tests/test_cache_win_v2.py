import concurrent.futures,hashlib,json,os,pathlib,subprocess,time
base=pathlib.Path(__file__).resolve().parent
cache=base/"cache-win.exe"; bridge=base/"bridge-win.exe"; reader=base/"reader-win.exe"; store=base/"store"
schema="floppy.snapshot-answer-cache.windows.v2"
bid=hashlib.sha256((base/"build-manifest.txt").read_bytes()).hexdigest()
def req(body="Public synthetic evidence: amber fruit.",query="amber fruit",url="https://public.example/"):
    return json.dumps(dict(url=url,body=body,content_type="text/plain",view="answer",query=query),separators=(",",":"),ensure_ascii=False).encode()
def run(exe,flag,raw):
    return subprocess.run([str(exe),flag],input=raw,capture_output=True,timeout=20)
def c(raw,scope="synthetic",exe=cache):
    return run(exe,"--"+scope+"-snapshot",raw)
def check(x,status):
    assert x.returncode==0 and f"cache_status={status}".encode() in x.stderr,(x.returncode,x.stderr)
    return x.stdout
def key(raw,scope):
    return hashlib.sha256((schema+"\0"+bid+"\0"+scope+"\0").encode()+raw).hexdigest()
def entry(raw,scope):
    return store/("snapshot-"+key(raw,scope)+".json")
raw=req()
direct=run(reader,"--read",raw)
assert direct.returncode==0
assert check(c(raw),"miss")==check(c(raw,exe=bridge),"hit")==check(c(raw),"hit")==direct.stdout
print("PASS synthetic cache/bridge/direct exact bytes",len(direct.stdout))
archived=(base/"src"/"reader.nim").read_bytes().replace(b"\r\n",b"\n")
assert hashlib.sha1(f"blob {len(archived)}\0".encode()+archived).hexdigest()=="1f81a1eabb938bde1e54a497e4baf27581d4b7e0"
excerpt=b"".join(archived.splitlines(keepends=True)[:2]).decode()
public=req(excerpt,"offline static reader","https://github.com/kbelludoo/FloppyURL-Nim/blob/79e19ffa/src/reader.nim")
pd=run(reader,"--read",public)
assert pd.returncode==0,pd.stderr
with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
    rs=list(pool.map(lambda i:c(public,"public",bridge if i%2 else cache),range(12)))
assert all(x.returncode==0 for x in rs),[(x.returncode,x.stderr) for x in rs]
assert sum(b"cache_status=miss" in x.stderr for x in rs)==1,[x.stderr for x in rs]
assert sum(b"cache_status=hit" in x.stderr for x in rs)==11
assert all(x.stdout==pd.stdout for x in rs)
a=json.loads(pd.stdout)
assert a["source_sha256"]==hashlib.sha256(excerpt.encode()).hexdigest() and a["source_bytes"]==len(excerpt.encode()) and not a["fetch_performed"] and not a["answer_generated"] and a["evidence_found"]
for ev in a["evidence"]:
    assert excerpt.encode()[ev["start_byte"]:ev["end_byte"]].decode()==ev["text"]
print("PASS exact public source excerpt, direct parity and 12 concurrent cache/bridge: 1 miss 11 hits")
for label,test,scope in [
 ("synthetic rejects approved public URL",public,"synthetic"),
 ("public rejects synthetic URL",raw,"public"),
 ("public rejects lookalike host",req(url="https://github.com.evil.example/a"),"public"),
 ("public rejects HTTP",req(url="http://github.com/a"),"public"),
 ("public rejects query",req(url="https://github.com/a?token=x"),"public"),
 ("public rejects credentials",req(url="https://name@github.com/a"),"public"),
 ("public rejects traversal",req(url="https://github.com/a/../b"),"public"),
 ("credential-like input",req("password=not-real","not-real"),"synthetic"),
 ("oversized body",req("x"*131073,"x"),"synthetic"),
 ("oversized query",req(query="x"*257),"synthetic"),
 ("extra field",raw[:-1]+b',"auth":"x"}',"synthetic"),
 ("duplicate field",raw[:-1]+b',"query":"x"}',"synthetic"),
]:
    for exe in (cache,bridge):
        r=c(test,scope,exe)
        assert r.returncode!=0 and not r.stdout,(label,exe,r.returncode,r.stderr)
    print("PASS rejected both",label)
for exe in (cache,bridge):
    r=run(exe,"--read",raw)
    assert r.returncode!=0 and not r.stdout
print("PASS explicit scope only")
e=entry(raw,"synthetic")
data=json.loads(e.read_bytes()); assert data["build_sha256"]==bid
data["created"]=int(time.time())-601
e.write_text(json.dumps(data,separators=(",",":")),encoding="utf-8")
assert check(c(raw,exe=bridge),"miss")==direct.stdout
print("PASS TTL expiry recomputes exact answer using bridge")
data=json.loads(e.read_bytes()); data["result"]="corrupted"
e.write_text(json.dumps(data,separators=(",",":")),encoding="utf-8")
assert check(c(raw),"miss")==direct.stdout
print("PASS corrupt result recomputes")
data=json.loads(e.read_bytes()); data["build_sha256"]="0"*64
e.write_text(json.dumps(data,separators=(",",":")),encoding="utf-8")
assert check(c(raw,exe=bridge),"miss")==direct.stdout
assert json.loads(e.read_bytes())["build_sha256"]==bid
print("PASS wrong build identity rejected and recomputed")
link=base/"test-hardlink.json"
os.link(e,link)
try:
    for exe in (cache,bridge):
        r=c(raw,exe=exe)
        assert r.returncode!=0 and not r.stdout
    print("PASS hardlinked entry rejected both")
finally:link.unlink()
assert check(c(raw),"hit")==direct.stdout
stage=store/".snapshot-cache.write.tmp"
stage.write_bytes(e.read_bytes())
third=req("Synthetic red pear evidence.","pear")
assert check(c(third,exe=bridge),"miss")
assert not stage.exists()
assert check(c(third),"hit")
print("PASS staged crash residue recovered after process restart")
fourth=req("Synthetic orange evidence.","orange")
fifth=req("Synthetic blue evidence.","blue")
assert check(c(fourth),"miss")
assert check(c(fifth),"bypass")==run(reader,"--read",fifth).stdout
assert len(list(store.glob("snapshot-*.json")))==4
print("PASS capacity bypass without eviction or extra writes")
