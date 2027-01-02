## Native Windows explicit public/synthetic offline cache candidate.
## Reader module is linked into this executable (no arbitrary subprocess).
import std/[os,strutils,json,times,monotimes,unicode]
import sha256,reader
when not defined(windows): {.error: "Windows only".}
{.passL: "-ladvapi32".}
const
  CacheDir {.strdefine.} = ""
  PublicOrigin {.strdefine.} = "" # one exact approved origin, not caller-selected
  TtlSeconds {.intdefine.} = 600
  MaxEntries {.intdefine.} = 64
  MaxInput = 256*1024
  MaxBody = 128*1024
  MaxResult = 64*1024
  MaxEnvelope = 2*MaxResult+2048
  CacheSchema = "floppy.snapshot-answer-cache.windows.v2"
  SyntheticOrigin = "https://public.example"
  BuildIdentity {.strdefine.} = "" # SHA-256 of reviewed source/build manifest
  StoreMarker = ".floppy-snapshot-cache-win-v2"
  LockName = ".snapshot-cache.lock"
  TempName = ".snapshot-cache.write.tmp"

{.emit: """
#include <windows.h>
#include <aclapi.h>
static int cache_acl(HANDLE h, int protectedRoot) {
  HANDLE token=NULL;
  BYTE buf[1024]; DWORD size=0;
  PSID owner=NULL; PACL acl=NULL; PSECURITY_DESCRIPTOR sd=NULL;
  SECURITY_DESCRIPTOR_CONTROL control=0; DWORD rev=0;
  int ok=0; ACL_SIZE_INFORMATION info;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) goto done;
  if (!GetTokenInformation(token, TokenUser, buf, sizeof(buf), &size)) goto done;
  PSID user=((TOKEN_USER*)buf)->User.Sid;
  if (GetSecurityInfo(h, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION|DACL_SECURITY_INFORMATION,
      &owner,NULL,&acl,NULL,&sd)!=ERROR_SUCCESS) goto done;
  if (!owner || !EqualSid(owner,user) || !acl || !IsValidAcl(acl)) goto done;
  if (!GetSecurityDescriptorControl(sd,&control,&rev) || !(control&SE_DACL_PRESENT) ||
      (protectedRoot && !(control&SE_DACL_PROTECTED))) goto done;
  if (!GetAclInformation(acl,&info,sizeof(info),AclSizeInformation)) goto done;
  if (info.AceCount<1 || info.AceCount>16) goto done;
  int userAllowed=0;
  for (DWORD i=0;i<info.AceCount;i++) {
    LPVOID ptr=NULL;
    if (!GetAce(acl,i,&ptr)) goto done;
    ACE_HEADER *head=(ACE_HEADER*)ptr;
    if (head->AceType!=ACCESS_ALLOWED_ACE_TYPE) goto done;
    ACCESS_ALLOWED_ACE *ace=(ACCESS_ALLOWED_ACE*)ptr;
    PSID sid=&ace->SidStart;
    if (!IsValidSid(sid)) goto done;
    if (EqualSid(sid,user)) {
      if (!(head->AceFlags&INHERIT_ONLY_ACE)) userAllowed=1;
    } else if (!IsWellKnownSid(sid,WinLocalSystemSid) && !IsWellKnownSid(sid,WinBuiltinAdministratorsSid)) goto done;
  }
  if (userAllowed) ok=1;
done:
  if (sd) LocalFree(sd);
  if(token) CloseHandle(token);
  return ok;
}
static int cache_info(HANDLE h,int dir,int priv,int limit) {
  BY_HANDLE_FILE_INFORMATION i;
  if (GetFileType(h)!=FILE_TYPE_DISK || !GetFileInformationByHandle(h,&i)) return 0;
  if ((i.dwFileAttributes&FILE_ATTRIBUTE_REPARSE_POINT) ||
      !!(i.dwFileAttributes&FILE_ATTRIBUTE_DIRECTORY)!=dir) return 0;
  if (!dir && (i.nNumberOfLinks!=1 || i.nFileSizeHigh || i.nFileSizeLow>(DWORD)limit)) return 0;
  return !priv || cache_acl(h,dir);
}
""".}
type Handle=pointer
proc aclInfo(h:Handle,dir,priv,limit:cint):cint {.importc:"cache_info",nodecl.}
proc openW(p:WideCString,access,share:uint32,sec:pointer,disposition,flags:uint32,h:Handle):Handle {.stdcall,importc:"CreateFileW",dynlib:"kernel32".}
proc closeH(h:Handle):int32 {.stdcall,importc:"CloseHandle",dynlib:"kernel32".}
proc readH(h:Handle,p:pointer,n:uint32,got:ptr uint32,overlap:pointer):int32 {.stdcall,importc:"ReadFile",dynlib:"kernel32".}
proc writeH(h:Handle,p:pointer,n:uint32,got:ptr uint32,overlap:pointer):int32 {.stdcall,importc:"WriteFile",dynlib:"kernel32".}
proc flushH(h:Handle):int32 {.stdcall,importc:"FlushFileBuffers",dynlib:"kernel32".}
proc moveW(a,b:WideCString,flags:uint32):int32 {.stdcall,importc:"MoveFileExW",dynlib:"kernel32".}
proc deleteW(a:WideCString):int32 {.stdcall,importc:"DeleteFileW",dynlib:"kernel32".}
proc errorCode():uint32 {.stdcall,importc:"GetLastError",dynlib:"kernel32".}
proc driveType(p:WideCString):uint32 {.stdcall,importc:"GetDriveTypeW",dynlib:"kernel32".}
const
  ReadAccess=0x80000000'u32
  WriteAccess=0x40000000'u32
  ReadControl=0x20000'u32
  ReadAttributes=0x80'u32
  OpenExisting=3'u32
  OpenAlways=4'u32
  CreateNew=1'u32
  Flags=0x02200000'u32
proc valid(h:Handle):bool=h!=nil and h!=cast[Handle](-1)
proc ensure(ok:bool,msg:string)=
  if not ok: raise newException(ValueError,msg)
proc hexKey(s:string):bool=s.len==64 and s.allCharsInSet({'0'..'9','a'..'f'})
proc openNode(path:string,dir:bool,access,share,disposition:uint32,priv:bool,limit:int):Handle =
  result=openW(newWideCString(path),access,share,nil,disposition,Flags,nil)
  if valid(result) and aclInfo(result,cint(dir),cint(priv),cint(limit))==0:
    discard closeH(result)
    raise newException(ValueError,"unsafe store node")
proc guardRoot():seq[Handle] =
  let root=CacheDir.replace('/','\\')
  ensure(root.len>=4 and root[0] in Letters and root[1]==':' and root[2]=='\\' and root[^1]!='\\',"invalid store path")
  let drive=root[0..2]
  ensure(driveType(newWideCString(drive))==3,"not fixed drive")
  var path=drive
  try:
    let h=openNode(path,true,ReadControl or ReadAttributes,1,OpenExisting,false,0)
    ensure(valid(h),"drive unavailable")
    result.add h
    let parts=root[3..^1].split('\\')
    for i,s in parts:
      ensure(s.len>0 and s notin [".",".."] and s[^1] notin {'.',' '} and
             not s.contains(':') and not s.contains('~') and '\0' notin s,"bad component")
      path=path/s
      let h=openNode(path,true,ReadControl or ReadAttributes,1,OpenExisting,i==parts.high,0)
      ensure(valid(h),"store directory unavailable")
      result.add h
  except CatchableError:
    for i in countdown(result.high,0): discard closeH(result[i])
    raise
proc readFd(h:Handle,limit:int):string =
  var buf:array[4096,char]
  while true:
    var n:uint32
    ensure(readH(h,addr buf[0],uint32(buf.len),addr n,nil)!=0,"read failed")
    if n==0:break
    ensure(result.len+int(n)<=limit,"file exceeds bound")
    let old=result.len
    result.setLen(old+int(n))
    copyMem(addr result[old],addr buf[0],int(n))
proc readPrivate(path:string,limit:int,missingOk=false):string =
  let h=openNode(path,false,ReadAccess,1,OpenExisting,true,limit)
  if not valid(h):
    let code=errorCode()
    if missingOk and code==2:return ""
    ensure(false,"file unavailable")
  defer:discard closeH(h)
  readFd(h,limit)
proc writeFd(h:Handle,s:string)=
  var i=0
  while i<s.len:
    var n:uint32
    ensure(writeH(h,unsafeAddr s[i],uint32(s.len-i),addr n,nil)!=0 and n>0,"write failed")
    i+=int(n)
  ensure(flushH(h)!=0,"flush failed")
proc acquire():Handle =
  let deadline=getMonoTime()+initDuration(milliseconds=10000)
  while getMonoTime()<deadline:
    result=openNode(CacheDir/LockName,false,ReadAccess or WriteAccess,0,OpenAlways,true,0)
    if valid(result):return
    ensure(errorCode()==32,"lock unavailable")
    sleep(10)
  ensure(false,"lock timeout")

proc boundedStdin*():string =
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

proc actualRead(input:JsonNode,scope:string):string =
  let answer=readSnapshot(input,proc(u:string):bool=validPublicUrl(u,scope))
  result = $answer & "\n"
  ensure(verifyResult(result,input),"reader provenance failed")
proc entryName(k:string):string="snapshot-" & k & ".json"
proc readEntry(path,key,scope:string,input:JsonNode,now:int64):string =
  let bytes=readPrivate(path,MaxEnvelope,true)
  if bytes.len==0:return ""
  try:
    if not strictObject(bytes,4,7):return ""
    let env=parseJson(bytes)
    if field(env,"schema",JString).getStr!=CacheSchema or
       field(env,"key",JString).getStr!=key or
       field(env,"scope",JString).getStr!=scope or
       field(env,"build_sha256",JString).getStr!=BuildIdentity:return ""
    let created=field(env,"created",JInt).getBiggestInt
    if created<0 or created>now or now-created>=TtlSeconds:return ""
    let raw=field(env,"result",JString).getStr
    if field(env,"result_sha256",JString).getStr!=computeSHA256(raw) or not verifyResult(raw,input):return ""
    result=raw
  except CatchableError:discard
proc removeTemp() =
  let p=CacheDir/TempName
  let h=openNode(p,false,ReadAccess,1,OpenExisting,true,MaxEnvelope)
  if not valid(h):
    ensure(errorCode()==2,"temp unavailable")
    return
  discard closeH(h)
  ensure(deleteW(newWideCString(p))!=0,"temp cleanup failed")
proc putEntry(path,key,scope,raw:string,now:int64) =
  let envelope = $(%*{"schema":CacheSchema,"key":key,"scope":scope,"build_sha256":BuildIdentity,
    "created":now,"result_sha256":computeSHA256(raw),"result":raw})
  ensure(envelope.len<=MaxEnvelope,"entry too large")
  removeTemp()
  let temp=CacheDir/TempName
  let h=openNode(temp,false,ReadAccess or WriteAccess,0,CreateNew,true,MaxEnvelope)
  ensure(valid(h),"temporary unavailable")
  try:writeFd(h,envelope)
  finally:discard closeH(h)
  ensure(moveW(newWideCString(temp),newWideCString(path),9)!=0,"publication failed")
proc capacity(path:string):bool =
  var visited,count=0
  var exists=false
  for kind,p in walkDir(CacheDir):
    inc visited
    ensure(visited<=1024,"store scan exceeds bound")
    let name=p.extractFilename
    if name.startsWith("snapshot-") and name.endsWith(".json") and hexKey(name[9..<name.len-5]):
      inc count
      if p==path:exists=true
  exists or count<MaxEntries
proc serveSnapshot*(raw,scope:string):tuple[output,status:string] =
  ensure(raw.len in 1..MaxInput,"input outside bounds")
  ensure(hexKey(BuildIdentity),"reviewed build identity required")
  let input=safeInput(raw,scope)
  ensure(TtlSeconds in 1..86400 and MaxEntries in 1..256,"bad limits")
  let key=computeSHA256(CacheSchema & "\0" & BuildIdentity & "\0" & scope & "\0" & raw)
  let roots=guardRoot()
  defer:
    for i in countdown(roots.high,0):discard closeH(roots[i])
  ensure(readPrivate(CacheDir/StoreMarker,128)==CacheSchema & "\n","wrong marker")
  let lock=acquire()
  defer:discard closeH(lock)
  let path=CacheDir/entryName(key)
  let now=getTime().toUnix
  let hit=readEntry(path,key,scope,input,now)
  if hit.len>0:return (hit,"hit")
  let fresh=actualRead(input,scope)
  if not capacity(path):return (fresh,"bypass")
  putEntry(path,key,scope,fresh,now)
  (fresh,"miss")
when isMainModule:
  try:
    let args=commandLineParams()
    ensure(args.len==1 and args[0] in ["--synthetic-snapshot","--public-snapshot"],"explicit scope required")
    let scope=if args[0]=="--public-snapshot":"public" else:"synthetic"
    let r=serveSnapshot(boundedStdin(),scope)
    stdout.write(r.output)
    stderr.writeLine("cache_status=" & r.status & " reader_executions=" & (if r.status=="hit":"0" else:"1"))
  except CatchableError:
    stderr.writeLine("snapshot cache: request rejected or store unavailable")
    quit(2)
