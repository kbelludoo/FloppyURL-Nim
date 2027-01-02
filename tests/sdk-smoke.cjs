'use strict';
// Optional OFFLINE native SDK smoke. Windows only; never installs packages.
// Run only with an isolated, reviewed binary compiled for this fresh marked store.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {createHash} = require('node:crypto');
const sha = b => createHash('sha256').update(b).digest('hex');
const [rootArg, exeArg, fixtureArg, expectedHash] = process.argv.slice(2);
assert.equal(process.platform, 'win32');
assert.equal(process.argv.length, 6,
  'usage: node sdk-smoke.cjs <installed-sdk-root> <reviewed-exe> <fresh-fixture> <exe-sha256>');
assert.match(expectedHash, /^[0-9a-f]{64}$/);
const real = p => {
  assert.ok(path.isAbsolute(p), 'absolute path required');
  const s = fs.lstatSync(p);
  assert.ok(!s.isSymbolicLink(), 'link rejected');
  assert.equal(fs.realpathSync(p).toLowerCase(), path.resolve(p).toLowerCase(), 'aliased path rejected');
  return path.resolve(p);
};
const root = real(rootArg), exe = real(exeArg), fixture = real(fixtureArg);
assert.equal(path.dirname(exe).toLowerCase(), fixture.toLowerCase());
assert.equal(path.basename(exe), 'snapshot-mcp.exe');
assert.equal(sha(fs.readFileSync(exe)), expectedHash, 'binary mismatch');
const store = real(path.join(fixture,'private-store'));
const marker = '.floppy-snapshot-cache-win-v2';
assert.deepEqual(fs.readdirSync(store), [marker], 'store must be fresh, only marker');
assert.equal(fs.readFileSync(real(path.join(store,marker)), 'utf8'), 'floppy.snapshot-answer-cache.windows.v2\n');
const manifest = fs.readFileSync(real(path.join(fixture,'build-manifest.txt')),'utf8');
assert.ok(manifest.split(/\r?\n/).includes('CacheDir='+store), 'store not declared by build manifest');
// Owner-only ACL and non-reparse ancestors must have been established by build runner;
// actual native server independently rejects unsafe store handles before reading/writing.
const allowed = new Set(['SYSTEMROOT','SYSTEMDRIVE','PATH','USERPROFILE','HOME','APPDATA',
  'LOCALAPPDATA','TEMP','TMP','XDG_CONFIG_HOME','XDG_DATA_HOME','XDG_CACHE_HOME','NODE_NO_WARNINGS']);
assert.ok(Object.keys(process.env).every(k=>allowed.has(k.toUpperCase())), 'launch in cleared, isolated environment');
for (const k of ['USERPROFILE','HOME','APPDATA','LOCALAPPDATA','TEMP','TMP','XDG_CONFIG_HOME','XDG_DATA_HOME','XDG_CACHE_HOME']) {
  const p=real(process.env[k]);
  assert.equal(path.dirname(p).toLowerCase(),fixture.toLowerCase(),'isolated directories must be direct children');
  assert.notEqual(p.toLowerCase(),store.toLowerCase());
  assert.equal(fs.readdirSync(p).length,0,'fresh isolated directories required');
}
const meta=JSON.parse(fs.readFileSync(real(path.join(root,'package.json')),'utf8'));
assert.equal(meta.name,'@modelcontextprotocol/sdk');
assert.equal(meta.version,'1.32.2','reviewed installed version only');
assert.equal(meta.repository?.url,'git+https://github.com/modelcontextprotocol/typescript-sdk.git');
const {Client}=require(real(path.join(root,'dist','cjs','client','index.js')));
const {StdioClientTransport}=require(real(path.join(root,'dist','cjs','client','stdio.js')));
const body=Array.from({length:1000},(_,i)=>'Synthetic unrelated section '+i+' background.').join('\n')+'\nThe amber fruit value is 4721.';
const snapshot={url:'https://public.example/',body,content_type:'text/plain',view:'answer',query:'amber fruit value'};
const args={scope:'synthetic',snapshot};
function evidence(p) {
  assert.equal(p.source_sha256,sha(Buffer.from(body)));
  assert.equal(p.source_bytes,Buffer.byteLength(body));
  assert.equal(p.fetch_performed,false);assert.equal(p.answer_generated,false);
  assert.equal(p.evidence_found,true);assert.equal(p.evidence_omitted,0);
  assert.ok(p.evidence.length>0);
  for(const e of p.evidence) assert.equal(Buffer.from(body).subarray(e.start_byte,e.end_byte).toString(),e.text);
  assert.ok(p.evidence.some(e=>e.text.includes('4721')));
  assert.equal(Object.hasOwn(p,'body'),false);
}
async function once(expect) {
  const c=new Client({name:'offline-sdk-smoke',version:'1.0.0'},{capabilities:{}});
  const t=new StdioClientTransport({command:exe,args:['--mcp'],cwd:fixture,stderr:'pipe'});
  let errors=0,stderr=0;
  c.onerror=()=>errors++;
  t.stderr?.on('data',b=>stderr+=b.length);
  try {
    await c.connect(t,{timeout:10000});
    const version=c.getServerVersion();
    assert.equal(version?.name,'floppy-snapshot-evidence');
    const list=await c.listTools({}, {timeout:10000});
    assert.deepEqual(list.tools.map(x=>x.name),['snapshot_evidence']);
    const r=await c.callTool({name:'snapshot_evidence',arguments:args},undefined,{timeout:10000});
    assert.ok(!r.isError);assert.equal(r.content.length,1);assert.equal(r.content[0].type,'text');
    const p=JSON.parse(r.content[0].text);evidence(p);
    assert.equal(p.cache_status,expect);assert.equal(p.reader_executions,expect==='miss'?1:0);
    assert.equal(errors,0);assert.equal(stderr,0);
    console.log(JSON.stringify({server:version,sdk:meta.version,tools:list.tools.map(x=>x.name),cache_status:p.cache_status,reader_executions:p.reader_executions,source_bytes:p.source_bytes,source_sha256:p.source_sha256,evidence_sha256:sha(JSON.stringify(p.evidence)),response_bytes:Buffer.byteLength(JSON.stringify(r)),request_argument_bytes:Buffer.byteLength(JSON.stringify(args)),no_fetch:!p.fetch_performed,no_answer:!p.answer_generated}));
    return p;
  } finally {await c.close();}
}
(async()=>{const a=await once('miss'),b=await once('hit');assert.deepEqual(a.evidence,b.evidence);console.log('PASS actual SDK independent subprocesses cold/warm exact evidence');})().catch(e=>{console.error('FAIL offline SDK smoke:',e.name);process.exitCode=1;});
