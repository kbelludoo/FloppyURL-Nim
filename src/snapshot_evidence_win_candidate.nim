## Native in-process adapter for the reviewed Windows cache module.
## No external command, provider, network, or arbitrary executable.
import std/[os,json]
import snapshot_cache_win_candidate,sha256

type
  SnapshotScope* = enum syntheticSnapshot, publicSnapshot
  SnapshotEvidence* = object
    rawAnswer*: string
    answer*: JsonNode
    cacheStatus*: string
    readerExecutions*: int
  SnapshotEvidenceError* = object of CatchableError
proc require(ok:bool) =
  if not ok:raise newException(SnapshotEvidenceError,"snapshot evidence unavailable or rejected")
proc field(n:JsonNode,key:string,kind:JsonNodeKind):JsonNode =
  require(n!=nil and n.kind==JObject and n.hasKey(key) and n[key].kind==kind)
  n[key]
proc readSnapshotEvidence*(raw:string,scope:SnapshotScope):SnapshotEvidence =
  try:
    let r=serveSnapshot(raw,if scope==publicSnapshot:"public" else:"synthetic")
    require(r.output.len in 1..65536 and r.status in ["hit","miss","bypass"])
    let input=parseJson(raw)
    let body=field(input,"body",JString).getStr
    let ans=parseJson(r.output)
    let digest=computeSHA256(body)
    require(field(ans,"schema",JString).getStr=="floppy.answer.v1" and
      field(ans,"ok",JBool).getBool and not field(ans,"fetch_performed",JBool).getBool and
      not field(ans,"answer_generated",JBool).getBool and
      field(ans,"source_url",JString).getStr==field(input,"url",JString).getStr and
      field(ans,"source_bytes",JInt).getInt==body.len and
      field(ans,"source_sha256",JString).getStr==digest and
      field(ans,"extracted_text_sha256",JString).getStr==digest and
      field(ans,"view",JString).getStr=="answer" and field(ans,"content_type",JString).getStr=="text/plain" and
      field(ans,"offsets",JString).getStr=="extracted text, UTF-8 bytes [start,end)")
    let ev=field(ans,"evidence",JArray)
    require(ev.len<=4 and field(ans,"evidence_found",JBool).getBool==(ev.len>0))
    for e in ev:
      let a=field(e,"start_byte",JInt).getInt
      let b=field(e,"end_byte",JInt).getInt
      require(a>=0 and b>a and b<=body.len and field(e,"text",JString).getStr==body[a..<b])
    result=SnapshotEvidence(rawAnswer:r.output,answer:ans,cacheStatus:r.status,
      readerExecutions:if r.status=="hit":0 else:1)
  except CatchableError:
    raise newException(SnapshotEvidenceError,"snapshot evidence unavailable or rejected")
when isMainModule:
  try:
    let args=commandLineParams()
    require(args.len==1 and args[0] in ["--synthetic-snapshot","--public-snapshot"])
    let r=readSnapshotEvidence(boundedStdin(),if args[0]=="--public-snapshot":publicSnapshot else:syntheticSnapshot)
    stdout.write(r.rawAnswer)
    stderr.writeLine("bridge_cache_status=" & r.cacheStatus & " reader_executions=" & $r.readerExecutions)
  except CatchableError:
    stderr.writeLine("snapshot evidence unavailable or rejected")
    quit(2)
