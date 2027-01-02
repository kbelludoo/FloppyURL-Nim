# Native opt-in Windows MCP smoke. Never points at an installed cache.
$ErrorActionPreference='Stop'
$sourceRoot=Split-Path -Parent $PSScriptRoot
$work=Join-Path $env:TEMP ('floppy-snapshot-mcp-audit-'+[guid]::NewGuid().ToString('N'))
$utf8=[Text.UTF8Encoding]::new($false,$true)
$commit='55c7794a6515a876c14920a70d111f72c19bfdcc'
$origin='https://github.com'
$expected=[ordered]@{
 'src/agent_reader.nim'='a8308800ad809734fb77e1912a2f1d8b64541909'
 'src/reader.nim'='1f81a1eabb938bde1e54a497e4baf27581d4b7e0'
 'src/reader_win_smoke.nim'='2e2d86786ead0b2b981b2c1fa857282809eb3caa'
 'src/sha256.nim'='17e63a2a0364843d974ecd2d16bcaff1fa1fe4c1'
 'src/snapshot_cache_win_candidate.nim'='ad024709db32ccb1a16965fac73728f788f73ec4'
 'src/snapshot_evidence_win_candidate.nim'='39c51fd9b3af8ea1b834ab9f7e314152c8c6b464'
}
$files=@($expected.Keys)+@('src/snapshot_mcp_win_candidate.nim')
$tests=@('test_snapshot_mcp_win.py','probe_snapshot_mcp_acl.py')
$nim=(Get-Command nim -CommandType Application | Select-Object -First 1).Source
$python=(Get-Command python -CommandType Application | Select-Object -First 1).Source
$version=(& $nim --version | Out-String)
if($LASTEXITCODE -or $version -notmatch 'Version 2\.4\.2 \[Windows: amd64\]'){throw 'Native baseline requires Windows amd64 Nim 2.4.2'}
New-Item -ItemType Directory -Path "$work\src" | Out-Null
# Verify the exact committed source blob (allow Git checkout LF/CRLF conversion only).
foreach($f in $files){
 $from=Join-Path $sourceRoot $f; $to=Join-Path $work $f
 if($expected.Contains($f)){
  $txt=[IO.File]::ReadAllText($from,$utf8).Replace("`r`n","`n")
  $bytes=$utf8.GetBytes($txt);$header=$utf8.GetBytes("blob $($bytes.Length)`0")
  $sha=[Security.Cryptography.SHA1]::Create()
  try {$blob=([BitConverter]::ToString($sha.ComputeHash([byte[]]($header+$bytes)))).Replace('-','').ToLowerInvariant()}
  finally {$sha.Dispose()}
  if($blob -ne $expected[$f]){throw "Pinned source mismatch: $f"}
 }
 Copy-Item -LiteralPath $from -Destination $to
}
foreach($f in $tests){Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination (Join-Path $work $f)}
[IO.File]::WriteAllText((Join-Path $work 'fixture-only.txt'),"floppy.snapshot-mcp.synthetic-test.v1`n",$utf8)
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
function New-TestStore([string]$path,[bool]$broad){
 New-Item -ItemType Directory -Path $path | Out-Null
 $acl=New-Object Security.AccessControl.DirectorySecurity
 $acl.SetOwner($sid);$acl.SetAccessRuleProtection($true,$false)
 $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow')))
 if($broad){
  $everyone=New-Object Security.Principal.SecurityIdentifier('S-1-1-0')
  $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($everyone,'ReadAndExecute','None','None','Allow')))
 }
 Set-Acl -LiteralPath $path -AclObject $acl
 $check=Get-Acl -LiteralPath $path
 if(!$check.AreAccessRulesProtected -or $check.Access.Count -ne $(if($broad){2}else{1})){throw 'fixture ACL setup failed'}
 [IO.File]::WriteAllText((Join-Path $path '.floppy-snapshot-cache-win-v2'),"floppy.snapshot-answer-cache.windows.v2`n",$utf8)
}
$store=Join-Path $work 'private-store'; $saved=Join-Path $work 'private-store-saved'
New-TestStore $store $false
$manifest="floppy.snapshot-evidence.mcp.v1`nupstream=$commit`nprotocol=legacy_2024-11-05_2025-03-26_2025-06-18_2025-11-25`nhandshake_bytes=8192`nnim=2.4.2 windows amd64 release orc`nnim_sha256="+(Get-FileHash -Algorithm SHA256 -LiteralPath $nim).Hash.ToLowerInvariant()+"`nPublicOrigin=$origin`nTtlSeconds=600`nMaxEntries=64`nCacheDir=$store`nrequest_bytes=262144`nsnapshot_body_bytes=131072`nquery_bytes=256`nmax_json_depth=12`nevidence_text_bytes=8192`nwire_response_bytes=32768`nscope=explicit_synthetic_or_public`n"
foreach($f in $files){$manifest+="$f="+(Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $work $f)).Hash.ToLowerInvariant()+"`n"}
[IO.File]::WriteAllText((Join-Path $work 'build-manifest.txt'),$manifest,$utf8)
$id=(Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $work 'build-manifest.txt')).Hash.ToLowerInvariant()
$old=Get-Location
try {
 Set-Location -LiteralPath $work
 "BuildIdentity=$id"
 & $nim c -d:release --mm:orc --hints:off --nimcache:./build-reader -o:./direct-reader.exe src/reader_win_smoke.nim
 if($LASTEXITCODE){throw 'direct reader compile failed'}
 & $nim c -d:release --mm:orc --hints:off --nimcache:./build-mcp "-d:BuildIdentity=$id" "-d:CacheDir=$store" "-d:PublicOrigin=$origin" -d:TtlSeconds=600 -d:MaxEntries=64 -o:./snapshot-mcp.exe src/snapshot_mcp_win_candidate.nim
 if($LASTEXITCODE){throw 'MCP compile failed'}
 & $python -I test_snapshot_mcp_win.py
 if($LASTEXITCODE){throw 'MCP tests failed'}
 function FixtureHash([string]$path){
  (Get-ChildItem -LiteralPath $path -Force -File | Sort-Object Name | ForEach-Object {$_.Name+':'+(Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash}) -join ','
 }
 $before=FixtureHash $store
 Rename-Item -LiteralPath $store -NewName 'private-store-saved'
 try {
  New-TestStore $store $true
  & $python -I probe_snapshot_mcp_acl.py
  if($LASTEXITCODE){throw 'broad ACL negative failed'}
  if((Get-ChildItem -LiteralPath $store -Force -File).Count -ne 1){throw 'unsafe test store unexpectedly changed'}
  'PASS broad protected DACL rejected'
 } finally {
  if(Test-Path -LiteralPath $store){Rename-Item -LiteralPath $store -NewName 'private-store-broad-fixture'}
  Rename-Item -LiteralPath $saved -NewName 'private-store'
 }
 Rename-Item -LiteralPath $store -NewName 'private-store-saved'
 try {
  New-Item -ItemType Junction -Path $store -Target $saved | Out-Null
  & $python -I probe_snapshot_mcp_acl.py
  if($LASTEXITCODE){throw 'reparse negative failed'}
  'PASS reparse store root rejected'
 } finally {
  if(Test-Path -LiteralPath $store){[IO.Directory]::Delete($store)}
  Rename-Item -LiteralPath $saved -NewName 'private-store'
 }
 $after=FixtureHash $store
 $acl=Get-Acl -LiteralPath $store
 if($before -ne $after -or !$acl.AreAccessRulesProtected -or $acl.Access.Count -ne 1){throw 'fixture was not restored byte-identical and owner-only'}
 'PASS private fixture restored byte-identical, owner-only DACL'
 Get-FileHash -Algorithm SHA256 -LiteralPath @('direct-reader.exe','snapshot-mcp.exe','build-manifest.txt') | Select-Object Hash,Path
 "ALL_NATIVE_TESTS_PASS (retained isolated fixture: $work)"
} finally {Set-Location $old}
