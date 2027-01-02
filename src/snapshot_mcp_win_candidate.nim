## Opt-in native Windows MCP for explicitly scoped, offline snapshot evidence.
## No generic result/model cache, network, provider call, command, or path authority.
import std/[json, strutils, os, unicode, sets]
import snapshot_evidence_win_candidate

const
  MaxBody = 256*1024
  MaxEvidenceText = 8192
  MaxWireOutput = 32768
  MaxHeader = 128
  MaxHeaders = 2
  MaxDepth = 12
  LatestLegacyProtocol = "2025-11-25"
  LegacyProtocols = ["2024-11-05","2025-03-26","2025-06-18","2025-11-25"]
  MaxHandshakeBytes = 8192
type
  InputError = object of CatchableError
  Frame = object
    eof, framed: bool
    body: string
  Line = object
    eof, crlf: bool
    text: string

proc invalid() {.noreturn.} = raise newException(InputError, "invalid input")
proc readByte(c: var char): bool =
  stdin.readBuffer(addr c, 1) == 1
proc readLineBounded(limit: int): Line =
  var c: char
  while readByte(c):
    if c == '\n':
      if result.text.len > 0 and result.text[^1] == '\r':
        result.crlf = true
        result.text.setLen(result.text.len-1)
      return
    if result.text.len >= limit: invalid()
    result.text.add(c)
  if result.text.len != 0: invalid() # partial line
  result.eof = true
proc validDecimal(s: string): int =
  if s.len == 0 or s.len > 6 or (s.len > 1 and s[0] == '0'): invalid()
  for c in s:
    if c notin {'0'..'9'}: invalid()
    result = result*10 + ord(c)-ord('0')
  if result < 1 or result > MaxBody: invalid()
proc readFrame(): Frame =
  let line = readLineBounded(MaxBody)
  if line.eof:
    result.eof = true
    return
  if line.text.len == 0: invalid()
  let lower = line.text.toLowerAscii
  if not lower.startsWith("content-length:"):
    if lower.startsWith("content-"): invalid()
    result.body = line.text
    return
  result.framed = true
  if not line.crlf or line.text.len > MaxHeader: invalid()
  let n = validDecimal(line.text["content-length:".len..^1].strip)
  var count = 1
  var haveType = false
  while true:
    let header = readLineBounded(MaxHeader)
    if header.eof or not header.crlf: invalid()
    if header.text.len == 0: break
    inc count
    if count > MaxHeaders: invalid()
    let h = header.text.toLowerAscii
    if haveType or not h.startsWith("content-type:"): invalid()
    let v = h["content-type:".len..^1].strip
    if v notin ["application/json", "application/vscode-jsonrpc; charset=utf-8"]: invalid()
    haveType = true
  result.body = newString(n)
  var i = 0
  while i < n:
    let got = stdin.readBuffer(addr result.body[i], n-i)
    if got <= 0: invalid()
    i += got

proc ws(s: string, i: var int) =
  while i < s.len and s[i] in {' ', '\t', '\r', '\n'}: inc i
proc expect(s: string, i: var int, c: char) =
  if i >= s.len or s[i] != c: invalid()
  inc i
proc stringToken(s: string, i: var int): string =
  let first = i
  expect(s,i,'"')
  while i < s.len:
    let c=s[i]
    inc i
    if c == '"':
      try:
        result = parseJson(s[first..<i]).getStr()
        if validateUtf8(result) != -1: invalid()
        return
      except CatchableError: invalid()
    if ord(c) < 32: invalid()
    if c == '\\':
      if i >= s.len: invalid()
      let e = s[i]
      inc i
      if e == 'u':
        for k in 0..3:
          if i >= s.len or s[i] notin HexDigits: invalid()
          inc i
      elif e notin {'"','\\','/','b','f','n','r','t'}: invalid()
  invalid()
proc literal(s: string, i: var int, l: string) =
  for c in l: expect(s,i,c)
proc number(s: string, i: var int) =
  if i < s.len and s[i]=='-': inc i
  if i >= s.len: invalid()
  if s[i]=='0': inc i
  elif s[i] in {'1'..'9'}:
    while i<s.len and s[i] in {'0'..'9'}: inc i
  else: invalid()
  if i<s.len and s[i]=='.':
    inc i
    if i>=s.len or s[i] notin {'0'..'9'}: invalid()
    while i<s.len and s[i] in {'0'..'9'}: inc i
  if i<s.len and s[i] in {'e','E'}:
    inc i
    if i<s.len and s[i] in {'+','-'}: inc i
    if i>=s.len or s[i] notin {'0'..'9'}: invalid()
    while i<s.len and s[i] in {'0'..'9'}: inc i
proc value(s: string, i: var int, depth: int) =
  if depth > MaxDepth: invalid()
  ws(s,i)
  if i>=s.len: invalid()
  case s[i]
  of '{':
    inc i; ws(s,i)
    if i<s.len and s[i]=='}': inc i; return
    var seen = initHashSet[string]()
    while true:
      let k=stringToken(s,i)
      if k in seen: invalid()
      seen.incl(k)
      ws(s,i); expect(s,i,':'); value(s,i,depth+1); ws(s,i)
      if i<s.len and s[i]=='}': inc i; return
      expect(s,i,','); ws(s,i)
  of '[':
    inc i; ws(s,i)
    if i<s.len and s[i]==']': inc i; return
    while true:
      value(s,i,depth+1); ws(s,i)
      if i<s.len and s[i]==']': inc i; return
      expect(s,i,','); ws(s,i)
  of '"': discard stringToken(s,i)
  of 't': literal(s,i,"true")
  of 'f': literal(s,i,"false")
  of 'n': literal(s,i,"null")
  of '-','0'..'9': number(s,i)
  else: invalid()
proc strictJson(raw: string): JsonNode =
  if raw.len == 0 or raw.len > MaxBody or validateUtf8(raw) != -1: invalid()
  var i=0
  value(raw,i,1); ws(raw,i)
  if i!=raw.len: invalid()
  try: result=parseJson(raw)
  except CatchableError: invalid()
proc fields(n: JsonNode, required, optional: openArray[string]): bool =
  if n==nil or n.kind!=JObject: return false
  for k in required:
    if not n.hasKey(k): return false
  for k in n.keys:
    if k notin required and k notin optional: return false
  true
proc validString(n: JsonNode, limit: int): bool =
  if n==nil or n.kind!=JString or n.getStr.len < 1 or n.getStr.len>limit: return false
  for c in n.getStr:
    if ord(c)<32 or ord(c)==127: return false
  true
proc at(n: JsonNode,k:string):JsonNode =
  if n!=nil and n.kind==JObject and n.hasKey(k): n[k] else: nil
proc validId(n:JsonNode):bool =
  n!=nil and (n.kind==JInt or validString(n,128))
proc protocolVersion(n:JsonNode):string =
  if not validString(n,10) or n.getStr.len!=10: return ""
  let s=n.getStr
  for i,ch in s:
    if i in [4,7]:
      if ch!='-': return ""
    elif ch notin {'0'..'9'}: return ""
  let month=(ord(s[5])-48)*10+ord(s[6])-48
  let day=(ord(s[8])-48)*10+ord(s[9])-48
  if month notin 1..12 or day notin 1..31: return ""
  # Legacy negotiation: choose an implemented protocol; never claim modern
  # stateless support. Client must disconnect if it cannot use the offer.
  if s in LegacyProtocols: s else: LatestLegacyProtocol
proc markerFields(n:JsonNode, optional:openArray[string]):bool =
  if not fields(n,[],optional): return false
  for k in n.keys:
    if not fields(n[k],[],[]): return false
  true
proc clientCapabilities(n:JsonNode):bool =
  # Metadata only: never saved, acted on, echoed, or exposed by our server.
  if not fields(n,[],["roots","sampling","elicitation","tasks","experimental"]): return false
  if n.hasKey("roots"):
    let r=n["roots"]
    if not fields(r,[],["listChanged"]): return false
    if r.hasKey("listChanged") and r["listChanged"].kind!=JBool: return false
  if n.hasKey("sampling") and not markerFields(n["sampling"],["context","tools"]): return false
  if n.hasKey("elicitation") and not markerFields(n["elicitation"],["form","url"]): return false
  if n.hasKey("tasks"):
    let t=n["tasks"]
    if not fields(t,[],["list","cancel","requests"]): return false
    for k in ["list","cancel"]:
      if t.hasKey(k) and not fields(t[k],[],[]): return false
    if t.hasKey("requests"):
      let r=t["requests"]
      if not fields(r,[],["sampling","elicitation"]): return false
      if r.hasKey("sampling") and not markerFields(r["sampling"],["createMessage"]): return false
      if r.hasKey("elicitation") and not markerFields(r["elicitation"],["create"]): return false
  if n.hasKey("experimental"):
    let ex=n["experimental"]
    if ex.kind!=JObject or ex.len>16: return false
    for k,v in ex.pairs:
      # Only inert, bounded empty marker declarations; no extension support.
      if not validString(%k,128) or not fields(v,[],[]): return false
  true
proc clientInfo(n:JsonNode):bool =
  if not fields(n,["name","version"],["title","description","websiteUrl","icons"]): return false
  if not validString(n["name"],128) or not validString(n["version"],64): return false
  for (k,limit) in [("title",256),("description",1024),("websiteUrl",2048)]:
    if n.hasKey(k) and not validString(n[k],limit): return false
  if n.hasKey("icons"):
    let icons=n["icons"]
    if icons.kind!=JArray or icons.len>8: return false
    for icon in icons:
      # Icon URI and website are untrusted labels, never fetched or decoded.
      if not fields(icon,["src"],["mimeType","sizes","theme"]) or not validString(icon["src"],2048): return false
      if icon.hasKey("mimeType") and not validString(icon["mimeType"],128): return false
      if icon.hasKey("theme") and (not validString(icon["theme"],5) or icon["theme"].getStr notin ["light","dark"]): return false
      if icon.hasKey("sizes"):
        let sizes=icon["sizes"]
        if sizes.kind!=JArray or sizes.len>8: return false
        for size in sizes:
          if not validString(size,32): return false
  true
proc clientMeta(p:JsonNode):bool =
  # Legacy standard progressToken is accepted but ignored. No progress
  # emission, no tasks, no other metadata interpreted as authority.
  if p==nil or not p.hasKey("_meta"): return true
  let m=p["_meta"]
  fields(m,[],["progressToken"]) and (not m.hasKey("progressToken") or validId(m["progressToken"]))
proc optionalMeta(p:JsonNode):bool =
  p==nil or (fields(p,[],["_meta"]) and clientMeta(p))

proc send(n:JsonNode, framed:bool) =
  let body = $n
  if framed: stdout.write("Content-Length: " & $body.len & "\r\n\r\n" & body)
  else: stdout.write(body & "\n")
  flushFile(stdout)
proc err(id:JsonNode, code:int, msg:string):JsonNode =
  %*{"jsonrpc":"2.0","id":id,"error":{"code":code,"message":msg}}
proc reply(id,body:JsonNode):JsonNode =
  %*{"jsonrpc":"2.0","id":id,"result":body}
proc snapshotTool():JsonNode =
  %*{"name":"snapshot_evidence","description":"Offline evidence from independently verified public or synthetic text. No URL fetch; no private data/model responses. Cache hit avoids only deterministic reader work.",
    "inputSchema":{"type":"object","additionalProperties":false,
      "properties":{"scope":{"type":"string","enum":["public","synthetic"]},
        "snapshot":{"type":"object","additionalProperties":false,
          "properties":{"url":{"type":"string","maxLength":2048},
            "body":{"type":"string","maxLength":131072},
            "content_type":{"type":"string","const":"text/plain"},
            "view":{"type":"string","const":"answer"},
            "query":{"type":"string","maxLength":256}},
          "required":["url","body","content_type","view","query"]}},
      "required":["scope","snapshot"]}}
proc snapshotValid(a:JsonNode):bool =
  if not fields(a,["scope","snapshot"],[]) or not validString(at(a,"scope"),9): return false
  if a["scope"].getStr notin ["public","synthetic"]: return false
  let s=a["snapshot"]
  if not fields(s,["url","body","content_type","view","query"],[]): return false
  for k in ["url","body","content_type","view","query"]:
    if s[k].kind!=JString: return false
  s["url"].getStr.len in 1..2048 and s["body"].getStr.len in 1..(128*1024) and
    s["content_type"].getStr=="text/plain" and s["view"].getStr=="answer" and
    s["query"].getStr.len in 1..256
proc snapshotResponse(id,a:JsonNode):JsonNode =
  if not snapshotValid(a): return err(id,-32602,"Invalid snapshot scope or fields")
  let s=a["snapshot"]
  # Stable schema field order; cache keys still bind every decoded input byte.
  let canonical = %*{"url":s["url"],"body":s["body"],"content_type":s["content_type"],
       "view":s["view"],"query":s["query"]}
  let raw = $canonical
  if raw.len>MaxBody: return err(id,-32602,"Snapshot exceeds input bound")
  try:
    let res=readSnapshotEvidence(raw,if a["scope"].getStr=="public": publicSnapshot else: syntheticSnapshot)
    let ans=res.answer
    let all=ans["evidence"]
    var ev=newJArray()
    var total=0
    for e in all:
      let t=e["text"].getStr
      # Entire verified spans only. Never truncate byte offsets or fabricate text.
      if total+t.len>MaxEvidenceText: continue
      ev.add(%*{"start_byte":e["start_byte"],"end_byte":e["end_byte"],"text":e["text"]})
      total+=t.len
    var outNode = %*{"schema":"floppy.snapshot-evidence.mcp.v1",
      "scope":a["scope"],"source_url":ans["source_url"],"source_bytes":ans["source_bytes"],
      "source_sha256":ans["source_sha256"],"fetch_performed":false,"answer_generated":false,
      "reader_evidence_found":ans["evidence_found"],"evidence_found":ev.len>0,
      "evidence":ev,"evidence_omitted":all.len-ev.len,
      "cache_status":res.cacheStatus,"reader_executions":res.readerExecutions}
    # JSON-RPC content has nested JSON quoting. Bound the actual serialized wire body.
    while true:
      result=reply(id,%*{"content":[{"type":"text","text": $(outNode)}],"isError":false})
      if ($result).len<=MaxWireOutput: return
      if ev.len==0: return err(id,-32603,"Snapshot output exceeded bound")
      ev.elems.delete(ev.len-1)
      outNode["evidence_found"] = %(ev.len>0)
      outNode["evidence_omitted"] = %(all.len-ev.len)
  except CatchableError: return err(id,-32603,"Snapshot unavailable or rejected")

type State = enum fresh, waitingInitialized, ready
proc serve(raw:string, state:var State):JsonNode =
  var r:JsonNode
  try: r=strictJson(raw)
  except CatchableError: return err(newJNull(),-32700,"Parse error")
  if not fields(r,["jsonrpc","method"],["id","params"]) or
     not validString(at(r,"jsonrpc"),3) or r["jsonrpc"].getStr!="2.0" or
     not validString(at(r,"method"),128):
    return err(newJNull(),-32600,"Invalid Request")
  let methodName=r["method"].getStr
  let id=at(r,"id")
  let p=at(r,"params")
  if id==nil:
    if methodName=="notifications/initialized" and state==waitingInitialized and
       optionalMeta(p): state=ready
    return nil # no reply to notifications; no other side effect
  if not validId(id): return err(newJNull(),-32600,"Invalid Request")
  case methodName
  of "initialize":
    if state!=fresh or raw.len>MaxHandshakeBytes or
       not fields(p,["protocolVersion","clientInfo","capabilities"],["_meta"]) or
       not clientMeta(p) or not clientInfo(at(p,"clientInfo")) or
       not clientCapabilities(at(p,"capabilities")):
      return err(id,-32602,"Unsupported initialize parameters")
    let selected=protocolVersion(at(p,"protocolVersion"))
    if selected.len==0: return err(id,-32602,"Unsupported initialize parameters")
    state=waitingInitialized
    return reply(id,%*{"protocolVersion":selected,"capabilities":{"tools":{}},
      "serverInfo":{"name":"floppy-snapshot-evidence","version":"0.1.0"}})
  of "ping":
    if not optionalMeta(p): return err(id,-32602,"Invalid params")
    return reply(id,newJObject())
  of "tools/list":
    if state!=ready or not optionalMeta(p):
      return err(id,-32602,"Invalid params or initialization")
    return reply(id,%*{"tools":[snapshotTool()]})
  of "tools/call":
    if state!=ready or not fields(p,["name","arguments"],["_meta"]) or not clientMeta(p) or
       not validString(at(p,"name"),128): return err(id,-32602,"Invalid params or initialization")
    if p["name"].getStr!="snapshot_evidence":
      return err(id,-32601,"Generic cache, replay and filesystem operations disabled")
    return snapshotResponse(id,p["arguments"])
  else: return err(id,-32601,"Method not found")

when isMainModule:
  if paramCount()!=1 or paramStr(1)!="--mcp":
    stderr.writeLine("snapshot MCP requires --mcp")
    quit(2)
  var state=fresh
  try:
    while true:
      let f=readFrame()
      if f.eof: break
      let response=serve(f.body,state)
      if response!=nil: send(response,f.framed)
  except CatchableError:
    # An invalid transport boundary cannot be resynchronized safely.
    stderr.writeLine("invalid transport; connection closed")
    quit(2)
