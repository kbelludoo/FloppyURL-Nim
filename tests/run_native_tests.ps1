param([string]$SourceRoot="",[string]$TestRoot="")
$ErrorActionPreference='Stop'
if(!$SourceRoot){$SourceRoot=if(Test-Path (Join-Path $PSScriptRoot 'src')){$PSScriptRoot}else{Split-Path $PSScriptRoot -Parent}}
if(!$TestRoot){$TestRoot=$PSScriptRoot}
$work=Join-Path $env:TEMP ('floppy-windows-cache-test-'+[guid]::NewGuid().ToString())
$original=Get-Location
New-Item -ItemType Directory -Path "$work\src" | Out-Null
$files=@('src/agent_reader.nim','src/reader.nim','src/sha256.nim','src/snapshot_cache_win_candidate.nim','src/snapshot_evidence_win_candidate.nim','src/reader_win_smoke.nim')
foreach($f in $files){Copy-Item -LiteralPath (Join-Path $SourceRoot $f) -Destination (Join-Path $work $f)}
foreach($f in @('test_cache_win_v2.py','test_cache_boundary_v2.py')){Copy-Item -LiteralPath (Join-Path $TestRoot $f) -Destination (Join-Path $work $f)}
try{
 Set-Location -LiteralPath $work
 $manifest="floppy.snapshot-answer-cache.windows.v2`nupstream=79e19ffa`nnim=2.4.2 windows amd64 release orc`nPublicOrigin=https://github.com`nTtlSeconds=600`nMaxEntries=4`n"
 $nimVersion=(& nim --version | Out-String)
 if($nimVersion -notmatch 'Version 2\.4\.2 \[Windows: amd64\]'){throw 'This native baseline requires Nim 2.4.2 Windows amd64'}
 foreach($f in $files){$manifest+="$f="+(Get-FileHash -Algorithm SHA256 -LiteralPath $f).Hash.ToLowerInvariant()+"`n"}
 [IO.File]::WriteAllText("$work\build-manifest.txt",$manifest,[Text.UTF8Encoding]::new($false))
 $id=(Get-FileHash -Algorithm SHA256 build-manifest.txt).Hash.ToLowerInvariant()
 "BuildIdentity=$id"
 $store=Join-Path $work 'store'
 New-Item -ItemType Directory -Path $store | Out-Null
 $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
 $acl=New-Object Security.AccessControl.DirectorySecurity
 $acl.SetOwner($sid); $acl.SetAccessRuleProtection($true,$false)
 $rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'); $acl.AddAccessRule($rule)
 Set-Acl -LiteralPath $store -AclObject $acl
 [IO.File]::WriteAllText((Join-Path $store '.floppy-snapshot-cache-win-v2'),"floppy.snapshot-answer-cache.windows.v2`n",[Text.UTF8Encoding]::new($false))
 nim c -d:release --mm:orc --hints:off -o:reader-win.exe src/reader_win_smoke.nim
 if($LASTEXITCODE -ne 0){throw 'reader compile failed'}
 nim c -d:release --mm:orc --hints:off "-d:BuildIdentity=$id" "-d:CacheDir=$store" -d:PublicOrigin=https://github.com -d:MaxEntries=4 -o:cache-win.exe src/snapshot_cache_win_candidate.nim
 if($LASTEXITCODE -ne 0){throw 'cache compile failed'}
 nim c -d:release --mm:orc --hints:off "-d:BuildIdentity=$id" "-d:CacheDir=$store" -d:PublicOrigin=https://github.com -d:MaxEntries=4 -o:bridge-win.exe src/snapshot_evidence_win_candidate.nim
 if($LASTEXITCODE -ne 0){throw 'bridge compile failed'}
 python test_cache_win_v2.py
 if($LASTEXITCODE -ne 0){throw 'cache/bridge tests failed'}
 python test_cache_boundary_v2.py
 if($LASTEXITCODE -ne 0){throw 'boundary test failed'}
 $p=$work; $store=Join-Path $p 'store'; $real=Join-Path $p 'store-real'; $broad=Join-Path $p 'store-broad-test'; $exe=Join-Path $p 'cache-win.exe'
$raw='{"url":"https://public.example/","body":"Public synthetic evidence: amber fruit.","content_type":"text/plain","view":"answer","query":"amber fruit"}'
function Assert-Rejected($label) {
  $ErrorActionPreference='Continue'
  foreach($bin in @($exe,(Join-Path $p "bridge-win.exe"))){
    $r=@($raw | & $bin --synthetic-snapshot 2>$null)
    if($LASTEXITCODE -eq 0 -or $r.Count -ne 0){throw "FAIL $label"}
  }
  "PASS rejected $label"
}
Rename-Item -LiteralPath $store -NewName 'store-real'
try {
 New-Item -ItemType Directory -Path $store | Out-Null
 $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
 $acl=New-Object Security.AccessControl.DirectorySecurity
 $acl.SetOwner($sid); $acl.SetAccessRuleProtection($true,$false)
 $rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'); $acl.AddAccessRule($rule)
 $everyone=New-Object Security.Principal.SecurityIdentifier('S-1-1-0')
 $rule=New-Object Security.AccessControl.FileSystemAccessRule($everyone,'ReadAndExecute','None','None','Allow');$acl.AddAccessRule($rule)
 Set-Acl -LiteralPath $store -AclObject $acl
 [IO.File]::WriteAllText((Join-Path $store '.floppy-snapshot-cache-win-v2'),"floppy.snapshot-answer-cache.windows.v2`n",[Text.UTF8Encoding]::new($false))
 $check=Get-Acl -LiteralPath $store
 if(!$check.AreAccessRulesProtected -or $check.Access.Count -ne 2){throw 'test ACL setup failed'}
 Assert-Rejected 'protected broad root DACL'
}finally{
 if(Test-Path -LiteralPath $store){Rename-Item -LiteralPath $store -NewName 'store-broad-test'}
 Rename-Item -LiteralPath $real -NewName 'store'
}
Rename-Item -LiteralPath $store -NewName 'store-real'
try {
 New-Item -ItemType Junction -Path $store -Target $real | Out-Null
 Assert-Rejected 'reparse store root'
}finally{
 if(Test-Path -LiteralPath $store){[IO.Directory]::Delete($store)}
 Rename-Item -LiteralPath $real -NewName 'store'
}

 $acl=Get-Acl -LiteralPath (Join-Path $work 'store')
 if(!$acl.AreAccessRulesProtected -or $acl.Access.Count -ne 1){throw 'test-store ACL verification failed'}
 "PASS owner-only test-store ACL restored"
 Get-FileHash -Algorithm SHA256 -LiteralPath @('reader-win.exe','cache-win.exe','bridge-win.exe','build-manifest.txt') | Select-Object Hash,Path
 "ALL_NATIVE_TESTS_PASS"
 "Retained isolated synthetic test workspace: $work"
}finally{Set-Location $original}
