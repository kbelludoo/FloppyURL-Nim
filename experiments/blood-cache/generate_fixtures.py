import hashlib,json,random,subprocess
from pathlib import Path
r=random.Random(3027)
p0='0'*64
p1='f'*64
pin=hashlib.sha256(b'floppy-pilot-fixture-reader').hexdigest()
schema=b'floppy.snapshot-answer-cache.v1'
def sample(body='The sample public answer is amber fruit.',query='amber fruit',url='https://public.example/'):
    return json.dumps(dict(url=url,body=body,content_type='text/plain',view='answer',query=query),ensure_ascii=False,separators=(',',':')).encode()
base=sample()
public=sample('## SHA-256 implementation in pure Nim (RFC 6234)\n## Zero external dependencies.', 'SHA-256 pure Nim dependencies', 'https://github.com/kbelludoo/FloppyURL-Nim/blob/de33b3631e53f1c804167bbbb97ef41d728311ef/src/sha256.nim')
keys=[(pin,'synthetic',base),(pin,'synthetic',base+b'\n'),(pin,'synthetic',sample(query='sample public')),(pin,'synthetic',sample(body='The sample amber fruit is different.')),(pin,'public',public),(pin,'synthetic',sample('Café e maçã: evidência pública em português.','maçã evidência')),(pin,'synthetic',sample(query='notpresentxyz')),(p0,'synthetic',base),(p1,'synthetic',base),(pin,'public',base)]
# Exercise SHA padding, binary data, zero bytes, ASCII ordering and exact raw bytes.
for n in list(range(0,140))+[255,256,257,511,512,513,1024,4096]:
    keys.append((pin,'synthetic',r.randbytes(n)))
# Full wrapper input bound: non-semantic deterministic byte sequence, not a request.
for n in [131072,262144]:
    keys.append((pin,'synthetic',b'x'*n))
hexes=[b'',b'0'*63,b'0'*64,b'0'*65,b'a'*64,b'f'*64,b'F'*64,b'0'*63+b'G',b'0'*63+b'\x00',b'0'*63+b'\xff',b'0123456789abcdef'*4]
for i in range(256):hexes.append(b'a'*31+bytes([i])+b'a'*32)
ttls=[(c,n,t) for c in [-1,0,1,599,600,601,999,1000,1001,2**63-1] for n in [-1,0,599,600,601,1000,2**63-1] for t in [1,600,86400]]
lines=[]; expected=[]; body=[]
def add(line,expect,expr):
    lines.append(line);expected.append(expect);body.append(expr)
for p,s,b in keys:
    k=hashlib.sha256(schema+b'\0'+p.encode()+b'\0'+s.encode()+b'\0'+b).hexdigest()
    v=f'Vec.filled<u8>({len(b)}, 120)' if len(b)>4096 else f'std.enc.hex_decode_vec("{b.hex()}") ?? []'
    add(f'key|{p}|{s}|{b.hex()}',k,f'assert cache_key("{p}", "{s}", {v}) == "{k}"')
for b in hexes:
    ok=str(len(b)==64 and all(x in b'0123456789abcdef' for x in b)).lower()
    add('hex|'+b.hex(),ok,f'assert hex_key(std.enc.hex_decode_vec("{b.hex()}") ?? []) == {ok}')
for c,n,t in ttls:
    ok=str(0<=c<=n and n-c<t).lower()
    add(f'ttl|{c}|{n}|{t}',ok,f'assert live({c}, {n}, {t}) == {ok}')
stdin='\n'.join(lines)+'\n'
res=subprocess.run(['./oracle'],input=stdin,text=True,capture_output=True,check=True)
assert res.stdout.splitlines()==expected
Path('oracle-input.txt').write_text(stdin)
Path('oracle-output.txt').write_text(res.stdout)
# oracle and Python must agree before emitting tests; one assertion per vector.
groups=[('key',len(keys)),('hex',len(hexes)),('ttl',len(ttls))]
i=0; out=['namespace floppy_cache_pilot']
for name,n in groups:
    for j in range(i,i+n):
        out += [f'test "{name}_{j-i:03d}" {{', '    '+body[j], '}']
    i+=n
Path('main_tests.blood').write_text('\n'.join(out)+'\n')
print('PASS oracle vs independent hashlib/predicate:',len(expected),groups)
