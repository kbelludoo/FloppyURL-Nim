import json,pathlib,subprocess
D=pathlib.Path(__file__).resolve().parent
assert D.name.startswith('floppy-snapshot-mcp-audit-') and (D/'fixture-only.txt').read_text().strip()=='floppy.snapshot-mcp.synthetic-test.v1', 'isolated runner fixture required'
i={'jsonrpc':'2.0','id':1,'method':'initialize','params':{'protocolVersion':'2024-11-05','clientInfo':{'name':'fixture','version':'1'},'capabilities':{}}}
n={'jsonrpc':'2.0','method':'notifications/initialized'}
r={'jsonrpc':'2.0','id':2,'method':'tools/call','params':{'name':'snapshot_evidence','arguments':{'scope':'synthetic','snapshot':{'url':'https://public.example/','body':'Synthetic ACL fixture amber fruit.','content_type':'text/plain','view':'answer','query':'amber fruit'}}}}
raw=b'\n'.join(json.dumps(x,separators=(',',':')).encode() for x in [i,n,r])+b'\n'
p=subprocess.run([str(D/'snapshot-mcp.exe'),'--mcp'],input=raw,capture_output=True,cwd=D,timeout=15)
assert p.returncode==0,p.stderr
rows=[json.loads(x) for x in p.stdout.splitlines()]
assert len(rows)==2 and rows[-1].get('error',{}).get('code')==-32603,rows
print('PASS unsafe cache store refused by actual MCP')
