## Linux-only private cache of deterministic, offline Floppy answer snapshots.
## No fetch/model calls, no approvals, no arbitrary reader program/args.
import std/[os, osproc, streams, strutils, json, times, monotimes, algorithm, unicode,
            posix, strtabs]
import sha256

when not defined(linux):
  {.error: "snapshot cache requires Linux POSIX permissions and locks".}

const
  ReaderPath {.strdefine.} = ""
  ReaderSha256 {.strdefine.} = ""
  CacheDir {.strdefine.} = ""
  PublicOrigin {.strdefine.} = "" # opt-in single exact HTTPS origin, no wildcard
  TtlSeconds {.intdefine.} = 600
  MaxEntries {.intdefine.} = 64
  MaxInput = 256 * 1024
  MaxBody = 128 * 1024
  MaxResult = 64 * 1024
  MaxEnvelope = 2 * MaxResult + 2048
  CacheSchema = "floppy.snapshot-answer-cache.v1"
  SyntheticOrigin = "https://public.example"
  StoreMarker = ".floppy-snapshot-cache-v1"
  LockName = ".snapshot-cache.lock"
  TempName = ".snapshot-cache.write.tmp"

{.emit: """
#include <fcntl.h>
#include <sys/file.h>
static int snapshot_open(const char *p,int f,unsigned m) {
  return open(p,f|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,m);
}
static int snapshot_lock(int fd) {return flock(fd, LOCK_EX|LOCK_NB);}
""".}
proc secureOpen(p:cstring,flags:cint,mode:cuint):cint {.importc:"snapshot_open",nodecl.}
proc tryLock(fd:cint):cint {.importc:"snapshot_lock",nodecl.}
proc reject(msg:string) {.noreturn.} =
  stderr.writeLine("snapshot cache: " & msg)
  quit(2)
proc ensure(ok:bool,msg:string) =
  if not ok:raise newException(ValueError,msg)
proc hexKey(s:string):bool =
  s.len==64 and s.allCharsInSet({'0'..'9','a'..'f'})
proc realDirectoryChain(p:string):bool =
  # All ancestors must be real directories owned by root or this user.
  # A shared writable ancestor is allowed only when sticky (e.g. /tmp).
  if p.len<1 or not p.isAbsolute:return false
  var path=""
  for part in p.split('/'):
    if part.len==0:continue
    if part in [".",".."]:return false
    path &= "/" & part
    var st:Stat
    if lstat(path.cstring,st)!=0 or not S_ISDIR(st.st_mode) or
        (st.st_uid!=0 and st.st_uid!=geteuid()) or
        ((st.st_mode and Mode(0o022))!=0 and (st.st_mode and Mode(0o1000))==0):
      return false
  true
proc privateDir(p:string):bool =
  if p.len<2 or not realDirectoryChain(p):return false
  var st:Stat
  lstat(p.cstring,st)==0 and S_ISDIR(st.st_mode) and st.st_uid==geteuid() and
    (st.st_mode and Mode(0o077))==0
proc privateRegular(fd:cint,maxLen:int):bool =
  var st:Stat
  fstat(fd,st)==0 and S_ISREG(st.st_mode) and st.st_uid==geteuid() and
    st.st_nlink==1 and (st.st_mode and Mode(0o077))==0 and
    st.st_size>=0 and st.st_size<=maxLen
proc readFd(fd:cint,limit:int):string =
  var buf:array[4096,char]
  while true:
    let n=posix.read(fd,addr buf[0],buf.len)
    if n<0:raise newException(IOError,"cache file read failed")
    if n==0:break
    if result.len+n>limit:raise newException(ValueError,"cache file exceeds bound")
    let old=result.len
    result.setLen(old+n)
    copyMem(addr result[old],addr buf[0],n)
proc writeFd(fd:cint,s:string) =
  var i=0
  while i<s.len:
    let n=posix.write(fd,unsafeAddr s[i],s.len-i)
    if n<=0:raise newException(IOError,"cache file write failed")
    i+=n
  if fsync(fd)!=0:raise newException(IOError,"cache file fsync failed")
proc readPrivate(path:string,limit:int):string =
  let fd=secureOpen(path.cstring,O_RDONLY,0)
  if fd<0:raise newException(IOError,"cache file unavailable")
  defer:discard posix.close(fd)
  ensure(privateRegular(fd,limit),"unsafe cache file")
  readFd(fd,limit)
proc boundedStdin():string =
  var buf:array[4096,char]
  while true:
    let n=stdin.readBuffer(addr buf[0],buf.len)
    if n<=0:break
    ensure(result.len+n<=MaxInput,"input exceeds bound")
    let old=result.len
    result.setLen(old+n)
    copyMem(addr result[old],addr buf[0],n)
proc checkOrigin(o:string):bool =
  if not o.startsWith("https://") or o.len>250:return false
  let host=o[8..^1]
  # Strict known origin set by deployer: ASCII dotted DNS name only,
  # no IPs, credentials, port, path, query, or local suffixes.
  if host.len<3 or not host.allCharsInSet({'a'..'z','0'..'9','-','.'}):return false
  let parts=host.split('.')
  if parts.len<2 or parts[^1].len<2 or parts[^1][0] notin {'a'..'z'}:return false
  for p in parts:
    if p.len==0 or p[0]=='-' or p[^1]=='-':return false
  parts[^1] notin ["local","localhost","internal","lan","home","test","invalid","example"]
proc validPublicUrl(u,scope:string):bool =
  let origin=if scope=="synthetic":SyntheticOrigin else:PublicOrigin
  if scope=="public" and not checkOrigin(origin):return false
  if not u.startsWith(origin & "/") or u.len>2048:return false
  # First version abstains from URLs that may embed credentials or tokens.
  u.allCharsInSet({'a'..'z','A'..'Z','0'..'9','/',':','.','-','_','~'}) and
    not u.contains("/../") and not u.endsWith("/..")
proc field(n:JsonNode,key:string,kind:JsonNodeKind):JsonNode =
  ensure(n!=nil and n.kind==JObject and n.hasKey(key) and n[key].kind==kind,
    "invalid snapshot shape")
  n[key]
proc strictObject(raw:string,maxDepth:int,expectedKeys=0):bool =
  # Bound depth before std/json recursive parsing. Reject malformed top-level,
  # trailing commas/garbage, comments, and duplicate input fields via key count.
  var depth,keys=0
  var quoted,escaped,started:bool
  var prev='\0'
  for c in raw:
    if quoted:
      if escaped:escaped=false
      elif c=='\\':escaped=true
      elif c=='"':quoted=false;prev='"'
      elif ord(c)<32:return false
    else:
      if c in {' ', '\t','\r','\n'}:continue
      if depth==0:
        if started or c!='{':return false
        started=true
      case c
      of '"':quoted=true
      of '{','[':
        inc depth
        if depth>maxDepth:return false
      of '}',']':
        if prev==',':return false
        dec depth
        if depth<0:return false
      of ':':
        if depth==1:inc keys
      of '/':return false
      else:discard
      prev=c
  started and depth==0 and not quoted and (expectedKeys==0 or keys==expectedKeys)

proc obviousCredential(s:string):bool =
  let low=s.toLowerAscii
  for marker in ["-----begin private key", "github_pat_", "ghp_", "gho_",
                 "bearer ", "api_key=", "api_key:", "apikey=", "password=",
                 "password:", "senha=", "senha:", "secret=", "sk-", "xoxb-"]:
    if marker in low: return true
proc safeInput(raw,scope:string):JsonNode =
  ensure(scope in ["synthetic","public"],"explicit scope required")
  ensure(validateUtf8(raw) == -1 and strictObject(raw,2,5),"input is not valid bounded JSON")
  result=parseJson(raw)
  ensure(result.kind==JObject,"snapshot must be JSON object")
  for k in result.keys:
    ensure(k in ["url","body","content_type","view","query"],"unsupported snapshot field")
  ensure(result.len==5,"expected five snapshot fields")
  let u=field(result,"url",JString).getStr
  let b=field(result,"body",JString).getStr
  let q=field(result,"query",JString).getStr
  ensure(validPublicUrl(u,scope),"URL outside configured scope")
  ensure(not u.toLowerAscii.endsWith(".md"),"markdown representation not supported")
  ensure(field(result,"content_type",JString).getStr=="text/plain","only text/plain supported")
  ensure(field(result,"view",JString).getStr=="answer","only answer view supported")
  ensure(b.len in 1..MaxBody and q.len in 1..256,"body/query outside bounds")
  ensure(validateUtf8(b) == -1 and validateUtf8(q) == -1,"snapshot not UTF-8")
  ensure(not obviousCredential(b) and not obviousCredential(q),"credential-like content not supported")
proc verifyResult(raw:string,input:JsonNode):bool =
  try:
    if raw.len==0 or raw.len>MaxResult or not strictObject(raw,16):return false
    let j=parseJson(raw)
    let body=input["body"].getStr
    let digest=computeSHA256(body)
    if field(j,"schema",JString).getStr!="floppy.answer.v1" or
        not field(j,"ok",JBool).getBool or field(j,"fetch_performed",JBool).getBool or
        field(j,"answer_generated",JBool).getBool or
        field(j,"view",JString).getStr!="answer" or
        field(j,"content_type",JString).getStr!="text/plain" or
        field(j,"source_url",JString).getStr!=input["url"].getStr or
        field(j,"source_bytes",JInt).getInt!=body.len or
        field(j,"source_sha256",JString).getStr!=digest or
        field(j,"extracted_text_sha256",JString).getStr!=digest or
        field(j,"offsets",JString).getStr!="extracted text, UTF-8 bytes [start,end)":return false
    let ev=field(j,"evidence",JArray)
    if ev.len>4 or field(j,"evidence_found",JBool).getBool!=(ev.len>0):return false
    for e in ev:
      let a=field(e,"start_byte",JInt).getInt
      let b=field(e,"end_byte",JInt).getInt
      if a<0 or b<=a or b>body.len or field(e,"text",JString).getStr!=body[a..<b]:
        return false
    return true
  except CatchableError:return false
proc checkedReader() =
  ensure(ReaderPath.isAbsolute and hexKey(ReaderSha256) and
    realDirectoryChain(parentDir(ReaderPath)),"reader not pinned")
  let fd=secureOpen(ReaderPath.cstring,O_RDONLY,0)
  ensure(fd>=0,"unsafe reader executable")
  defer:discard posix.close(fd)
  var st:Stat
  ensure(fstat(fd,st)==0 and S_ISREG(st.st_mode) and st.st_nlink==1 and
    (st.st_uid==0 or st.st_uid==geteuid()) and (st.st_mode and Mode(0o022))==0 and
    st.st_size>0 and st.st_size<=16*1024*1024,"unsafe reader executable")
  ensure(computeSHA256(readFd(fd,16*1024*1024))==ReaderSha256,"reader hash mismatch")
proc actualRead(raw:string,input:JsonNode):string =
  let childEnv=newStringTable(modeCaseSensitive)
  childEnv["LANG"]="C"
  let p=startProcess(ReaderPath,args=["--read"],env=childEnv,options={poStdErrToStdOut})
  defer:p.close()
  var buf:array[4096,char]
  try:
    let inp=p.inputStream
    inp.write(raw)
    inp.close()
    let outp=p.outputStream
    while true:
      let n=outp.readData(addr buf[0],buf.len)
      if n<=0:break
      ensure(result.len+n<=MaxResult,"reader output exceeds bound")
      let old=result.len
      result.setLen(old+n)
      copyMem(addr result[old],addr buf[0],n)
    ensure(p.waitForExit()==0,"reader failed")
  except CatchableError:
    if p.running:p.terminate()
    raise
  ensure(verifyResult(result,input),"reader result failed provenance validation")
proc entryName(k:string):string = "snapshot-" & k & ".json"
proc removeOwnFile(p:string) =
  # Unlink only inside the checked private cache dir; never follows symlinks.
  discard posix.unlink(p.cstring)
proc readEntry(path,key,scope:string,input:JsonNode,now:int64):string =
  try:
    let bytes=readPrivate(path,MaxEnvelope)
    if not strictObject(bytes,4,7):return ""
    let env=parseJson(bytes)
    if field(env,"schema",JString).getStr!=CacheSchema or
        field(env,"key",JString).getStr!=key or
        field(env,"scope",JString).getStr!=scope or
        field(env,"reader_sha256",JString).getStr!=ReaderSha256:return ""
    let created=field(env,"created",JInt).getBiggestInt
    if created<0 or created>now or now-created>=TtlSeconds:return ""
    let raw=field(env,"result",JString).getStr
    if field(env,"result_sha256",JString).getStr!=computeSHA256(raw) or not verifyResult(raw,input):
      return ""
    result=raw
  except CatchableError:discard
proc prune(now:int64) =
  var entries:seq[tuple[file:string,created:int64]]
  var visited=0
  for kind,p in walkDir(CacheDir):
    inc visited
    ensure(visited<=1024,"cache scan exceeds bound")
    let name=extractFilename(p)
    if name==TempName:
      removeOwnFile(p)
    elif name.startsWith("snapshot-") and name.endsWith(".json") and
        hexKey(name[9..<name.len-5]):
      try:
        if kind!=pcFile:raise newException(ValueError,"not a regular entry")
        let bytes=readPrivate(p,MaxEnvelope)
        ensure(strictObject(bytes,4,7),"invalid envelope")
        let j=parseJson(bytes)
        let created=field(j,"created",JInt).getBiggestInt
        if created<0 or created>now or now-created>=TtlSeconds:
          removeOwnFile(p)
        else:entries.add((p,created))
      except CatchableError:removeOwnFile(p)
  entries.sort(proc(a,b:typeof(entries[0])):int =
    result=cmp(a.created,b.created)
    if result==0:result=cmp(a.file,b.file))
  # One slot free before writing; lock serializes competing processes.
  while entries.len>=MaxEntries:
    removeOwnFile(entries[0].file)
    entries.delete(0)
proc putEntry(path,key,scope,raw:string,now:int64) =
  let envelope = $(%*{"schema":CacheSchema,"key":key,"scope":scope,
    "reader_sha256":ReaderSha256,"created":now,"result_sha256":computeSHA256(raw),
    "result":raw})
  ensure(envelope.len<=MaxEnvelope,"entry exceeds bound")
  let temp=CacheDir/TempName
  removeOwnFile(temp)
  let fd=secureOpen(temp.cstring,O_WRONLY or O_CREAT or O_EXCL,0o600)
  ensure(fd>=0,"cannot create cache entry")
  try:
    ensure(privateRegular(fd,MaxEnvelope),"unsafe temporary cache entry")
    writeFd(fd,envelope)
  finally:discard posix.close(fd)
  moveFile(temp,path) # same directory atomic rename, serialized by lock
proc acquire():cint =
  if not privateDir(CacheDir):return -1
  try:
    if readPrivate(CacheDir/StoreMarker,128)!=CacheSchema & "\n":return -1
  except CatchableError:return -1
  let fd=secureOpen((CacheDir/LockName).cstring,O_CREAT or O_RDWR,0o600)
  if fd<0:return -1
  if not privateRegular(fd,0):
    discard posix.close(fd)
    return -1
  let deadline=getMonoTime()+initDuration(milliseconds=2000)
  while getMonoTime()<deadline:
    if tryLock(fd)==0:return fd
    sleep(10)
  discard posix.close(fd)
  -1
proc serve(raw,scope:string):tuple[output,status:string] =
  let input=safeInput(raw,scope)
  checkedReader()
  ensure(TtlSeconds>0 and TtlSeconds<=86400 and MaxEntries in 1..256,"invalid cache limits")
  let key=computeSHA256(CacheSchema & "\0" & ReaderSha256 & "\0" & scope & "\0" & raw)
  let fd=acquire()
  if fd<0:return (actualRead(raw,input),"bypass")
  defer:discard posix.close(fd)
  let path=CacheDir/entryName(key)
  let now=getTime().toUnix
  let hit=readEntry(path,key,scope,input,now)
  if hit.len>0:return(hit,"hit")
  removeOwnFile(path)
  let fresh=actualRead(raw,input)
  try:
    prune(now)
    putEntry(path,key,scope,fresh,now)
    result=(fresh,"miss")
  except CatchableError:
    removeOwnFile(CacheDir/TempName)
    result=(fresh,"bypass")
when isMainModule:
  try:
    let args=commandLineParams()
    ensure(args.len==1 and args[0] in ["--public-snapshot","--synthetic-snapshot"],
      "usage: snapshot-cache --public-snapshot|--synthetic-snapshot")
    let scope=if args[0]=="--public-snapshot":"public" else:"synthetic"
    let r=serve(boundedStdin(),scope)
    stdout.write(r.output)
    stderr.writeLine("cache_status=" & r.status & " reader_executions=" &
      (if r.status=="hit":"0" else:"1"))
  except CatchableError:
    # Never log raw request, URL, query, result, exception content or credentials.
    reject("request rejected or reviewed reader unavailable")

