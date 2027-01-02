"""Native synthetic/public offline MCP tests. No network/model/provider."""
import concurrent.futures as cf,hashlib,json,os,pathlib,subprocess,time
D=pathlib.Path(__file__).resolve().parent
assert D.name.startswith('floppy-snapshot-mcp-audit-') and (D/'fixture-only.txt').read_text().strip()=='floppy.snapshot-mcp.synthetic-test.v1', 'isolated runner fixture required'
EXE=D/'snapshot-mcp.exe'; READER=D/'direct-reader.exe'; STORE=D/'private-store'
def enc(x):return json.dumps(x,ensure_ascii=False,separators=(',',':')).encode()
def req(i,method,params=None):
 r={'jsonrpc':'2.0','id':i,'method':method}
 if params is not None:r['params']=params
 return r
init=req(1,'initialize',{'protocolVersion':'2024-11-05','clientInfo':{'name':'synthetic','version':'1'},'capabilities':{}})
note={'jsonrpc':'2.0','method':'notifications/initialized'}
def call(i,tool,args):return req(i,'tools/call',{'name':tool,'arguments':args})
def snapshot(body='Synthetic amber fruit evidence value 4721.',query='amber fruit',url='https://public.example/'):
 return dict(url=url,body=body,content_type='text/plain',view='answer',query=query)
def args(s=None,scope='synthetic'):
 return dict(scope=scope,snapshot=s if s is not None else snapshot())
def run(data):
 return subprocess.run([str(EXE),'--mcp'],input=data,capture_output=True,cwd=D,timeout=30)
def lines(*rs):
 r=run(b'\n'.join(enc(x) for x in rs)+b'\n')
 assert r.returncode==0,(r.returncode,r.stderr[:200])
 return [json.loads(x) for x in r.stdout.splitlines()]
def rpc(a):return lines(init,note,call(2,'snapshot_evidence',a))[-1]
def payload(r):
 assert 'result' in r,r
 return json.loads(r['result']['content'][0]['text'])
def frame(x,ctype=False):
 b=enc(x);return b'Content-Length: '+str(len(b)).encode()+b'\r\n'+(b'Content-Type: application/json\r\n' if ctype else b'')+b'\r\n'+b
def decode_frames(out):
 rs=[]
 while out:
  h,out=out.split(b'\r\n\r\n',1);n=int(h.split(b':')[1]);b,out=out[:n],out[n:];rs.append(json.loads(b))
 return rs
def err(x,c):return x.get('error',{}).get('code')==c
n=0
def ok(name,p):
 global n
 assert p,name
 n+=1;print('PASS',name,flush=True)
def direct(s):
 r=subprocess.run([str(READER),'--read'],input=enc(s),capture_output=True,cwd=D,timeout=20)
 assert r.returncode==0,r.stderr
 return json.loads(r.stdout)
def parity(p,d,s):
 assert p['source_bytes']==d['source_bytes'] and p['source_sha256']==d['source_sha256'] and not p['fetch_performed'] and not p['answer_generated']
 assert p['evidence_omitted']==0 and p['evidence_found']==d['evidence_found']
 assert p['evidence']==[{k:e[k] for k in ('start_byte','end_byte','text')} for e in d['evidence']]
 assert all(s['body'].encode()[e['start_byte']:e['end_byte']].decode()==e['text'] for e in p['evidence'])
 return True
# use a distinctive fixture key so a prior run doesn't misstate cold
s=snapshot(body='Synthetic unique fixture amber fruit value 4721: '+str(time.time_ns()))
r=lines(init,note,req(2,'tools/list',{}),call(3,'snapshot_evidence',args(s)))
p=payload(r[-1]);d=direct(s)
ok('one tool advertised and real cold result',len(r)==3 and [x['name'] for x in r[1]['result']['tools']]==['snapshot_evidence'] and p['cache_status']=='miss' and p['reader_executions']==1 and parity(p,d,s))
w=payload(rpc(args(s)));ok('warm hit no reader and exact evidence',w['cache_status']=='hit' and w['reader_executions']==0 and parity(w,d,s))
r=run(frame(init)+frame(note)+frame(req(2,'tools/list',{}),True)+frame(call(3,'snapshot_evidence',args(s)))+frame(req('maçã','ping')))
f=decode_frames(r.stdout);ok('valid frames and UTF8 id, notification no reply',r.returncode==0 and len(f)==4 and f[-1]['id']=='maçã' and payload(f[-2])['cache_status']=='hit')
# Exact Git blob from public pinned source; offline no fetch.
raw=(D/'src'/'reader.nim').read_bytes().replace(b'\r\n',b'\n')
assert hashlib.sha1(f'blob {len(raw)}\0'.encode()+raw).hexdigest()=='1f81a1eabb938bde1e54a497e4baf27581d4b7e0'
excerpt=b''.join(raw.splitlines(keepends=True)[:2]).decode()
pub=snapshot(excerpt,'offline static reader','https://github.com/kbelludoo/FloppyURL-Nim/blob/55c7794a6515a876c14920a70d111f72c19bfdcc/src/reader.nim')
pd=direct(pub)
# Remove only exact synthetic-owned public fixture entry if rerun, never other data.
bid=hashlib.sha256((D/'build-manifest.txt').read_bytes()).hexdigest()
def entry(s,scope):
 k=hashlib.sha256(('floppy.snapshot-answer-cache.windows.v2\0'+bid+'\0'+scope+'\0').encode()+enc(s)).hexdigest()
 return STORE/('snapshot-'+k+'.json')
pe=entry(pub,'public')
if pe.exists():pe.unlink()
with cf.ThreadPoolExecutor(max_workers=12) as pool: ps=list(pool.map(lambda _:payload(rpc(args(pub,'public'))),range(12)))
ok('12 native concurrent exact public snapshots one miss eleven hits',sum(x['cache_status']=='miss' for x in ps)==1 and sum(x['reader_executions'] for x in ps)==1 and all(parity(x,pd,pub) for x in ps))
b=dict(s,body=s['body'].replace('4721','9982'));q=dict(s,query='value 4721')
for label,x in [('changed body',b),('changed query',q)]:
 z=payload(rpc(args(x)));ok(label+' misses; exact direct evidence',z['cache_status']=='miss' and z['reader_executions']==1 and parity(z,direct(x),x))
# Exact native module key, corruption, expiry and hardlink.
e=entry(s,'synthetic');assert e.exists()
orig=json.loads(e.read_bytes())
corrupt=dict(orig,result='bad');e.write_bytes(enc(corrupt))
z=payload(rpc(args(s)));ok('corrupt entry recomputed',z['cache_status']=='miss' and parity(z,d,s))
old=json.loads(e.read_bytes());old['created']=int(time.time())-601;e.write_bytes(enc(old))
z=payload(rpc(args(s)));ok('TTL expiry recomputed',z['cache_status']=='miss' and parity(z,d,s))
link=D/'synthetic-hardlink.json';os.link(e,link)
try:ok('hardlinked cache entry rejected',err(rpc(args(s)),-32603))
finally:link.unlink()
ok('valid hit restored',payload(rpc(args(s)))['cache_status']=='hit')
# Large source; compact output and evidence offsets; no full body.
big=snapshot('\n'.join('Synthetic unrelated archive section '+str(i)+' background.' for i in range(1000))+'\nThe amber fruit value is 4721.','amber fruit value')
zr=rpc(args(big));z=payload(zr);direct_big=direct(big)
ok('large input compact bounded projection and exact offsets',len(enc(zr))<=32768 and len(enc(z))<len(big['body'].encode()) and parity(z,direct_big,big) and 'body' not in z)
print('MEASUREMENT body_bytes',len(big['body'].encode()),'MCP_wire_bytes',len(enc(zr)),'direct_reader_bytes',len(enc(direct_big)))
# Validation: exact allowed scope, snapshot shape, types, lengths. Cache rejects origin/credential.
badargs=[
 ('unknown argument',dict(args(),extra=True)),('scope wrong type',dict(args(),scope=True)),('scope absent',{'snapshot':snapshot()}),('scope unapproved',dict(args(),scope='other')),
 ('snapshot missing',{'scope':'synthetic'}),('snapshot wrong type',dict(args(),snapshot=[])),('snapshot missing field',args({'url':'x'})),
 ('snapshot unknown field',args(dict(snapshot(),input_paths=['synthetic']))),('body wrong type',args(dict(snapshot(),body=7))),
 ('content type not text',args(dict(snapshot(),content_type='text/html'))),('view not answer',args(dict(snapshot(),view='full'))),
 ('oversize body',args(snapshot('a'*131073))),('oversize query',args(snapshot(query='a'*257))),('empty body',args(snapshot(''))),
 ('scope synthetic rejects public origin',args(pub)),('scope public rejects synthetic origin',args(s,'public')),
 ('public rejects lookalike',args(snapshot(url='https://github.com.evil.example/a'),'public')),
 ('public rejects HTTP',args(snapshot(url='http://github.com/a'),'public')),
 ('public rejects URL query',args(snapshot(url='https://github.com/a?token=x'),'public')),
 ('public rejects URL user info',args(snapshot(url='https://name@github.com/a'),'public')),
 ('public rejects traversal',args(snapshot(url='https://github.com/a/../b'),'public')),
 ('credential-like content',args(snapshot('password=FAKE_SYNTHETIC_ONLY')))]
before={x.name:x.stat().st_mtime_ns for x in STORE.glob('snapshot-*.json')}
for label,a in badargs:
 r=rpc(a);ok(label,err(r,-32602) or err(r,-32603))
ok('invalid inputs never create/update entries',before=={x.name:x.stat().st_mtime_ns for x in STORE.glob('snapshot-*.json')})
m={'purpose':'synthetic','command':'read','inputs':[]}
for tool in ['cache_get','cache_put','cache_gc','cache_stats','hash-files','run']:
 ok('unsupported generic operation '+tool,err(lines(init,note,call(2,tool,m))[-1],-32601))
for label,bad in [
 ('wrong tool name type',call(2,3,{})),('missing arguments',req(2,'tools/call',{'name':'snapshot_evidence'})),
 ('unknown tool call field',req(2,'tools/call',{'name':'snapshot_evidence','arguments':{},'extra':True})),
 ('wrong list type',req(2,'tools/list',False)),('wrong ping params',req(2,'ping',{'unused':True}))]:
 ok(label,err(lines(init,note,bad)[1],-32602))
ok('tools/list before handshake blocked',err(lines(req(1,'tools/list'))[0],-32602))
ok('unknown method refused',err(lines(init,note,req(2,'shell'))[1],-32601))
ok('unknown top-level field refused',err(lines(dict(init,extra=True))[0],-32600))
ok('wrong jsonrpc type refused',err(lines(dict(init,jsonrpc=2))[0],-32600))
ok('null id refused',err(lines(dict(init,id=None))[0],-32600))
ok('wrong protocol refused',err(lines(dict(init,params=dict(init['params'],protocolVersion='fake')))[0],-32602))
ok('wrong capability type refused',err(lines(dict(init,params=dict(init['params'],capabilities=[])))[0],-32602))
ok('unknown client field refused',err(lines(dict(init,params=dict(init['params'],clientInfo={'name':'s','version':'1','x':0})))[0],-32602))
for label,data in [
 ('duplicate top-level',b'{"jsonrpc":"2.0","id":1,"method":"ping","id":2}'),
 ('nested escaped duplicate',br'{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":1,"\u0061":2}}'),
 ('depth bound',b'{"x":'+b'['*40+b'0'+b']'*40+b'}'),
 ('trailing JSON',b'{}{}'),('trailing comma',b'{"a":1,}'),('invalid UTF8',b'{"x":"\xff"}'),('invalid escape',br'{"x":"\q"}'),
 ('leading zero',b'{"x":01}'),('bad exponent',b'{"x":1e}'),('unterminated string',b'{"x":"bad}')]:
 r=run(data+b'\n');ok(label,r.returncode==0 and err(json.loads(r.stdout),-32700))
for label,data in [
 ('negative length',b'Content-Length: -1\r\n\r\n'),('nonnumeric length',b'Content-Length: invalid\r\n\r\n'),
 ('zero length',b'Content-Length: 0\r\n\r\n'),('leading zero length',b'Content-Length: 01\r\n\r\n'),
 ('oversize length',b'Content-Length: 262145\r\n\r\n'),('overflow length',b'Content-Length: 9999999999999999999999\r\n\r\n'),
 ('duplicate length',b'Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}'),('unknown header',b'Content-Length: 2\r\nX-Other: value\r\n\r\n{}'),
 ('wrong content type',b'Content-Length: 2\r\nContent-Type: text/plain\r\n\r\n{}'),
 ('too many headers',b'Content-Length: 2\r\nContent-Type: application/json\r\nContent-Type: application/json\r\n\r\n{}'),
 ('header length bound',b'Content-Length: 2\r\nContent-Type: '+b'x'*129+b'\r\n\r\n{}'),
 ('truncated frame',b'Content-Length: 20\r\n\r\n{}'),('truncated header',b'Content-Length: 2\r\n'),
 ('LF only framing',b'Content-Length: 2\n\n{}'),('oversize NDJSON',b'x'*262145+b'\n'),('partial NDJSON',b'{}'),('empty line',b'\n')]:
 r=run(data);ok(label,r.returncode==2 and not r.stdout and r.stderr.strip()==b'invalid transport; connection closed')
print('TOTAL',n)
