# Optional native Windows snapshot-answer cache and in-process bridge

This is a **separate Windows-only opt-in** from the Linux cache and
FULL_TREE model/result cache. It never fetches a URL, executes JS,
calls a model/provider, stores approvals, or launches a reader process.
The exact existing Floppy reader and SHA-256 modules are linked into
the binary. The in-process bridge adapter imports the same reviewed
module and additionally validates evidence hashes and byte offsets.
No changes to Linux entry points, installed services or client settings.

## Trust and scope

Only explicit `--synthetic-snapshot` or `--public-snapshot`. Synthetic
URLs must use `https://public.example/`. Public scope is disabled by
default and needs a single exact, independently approved compile-time
HTTPS origin (e.g. `https://github.com`); no wildcards, ports, credentials,
query strings or fragments. Caller supplies five exact JSON fields:
`url`, `body`, `content_type=text/plain`, `view=answer` and `query`.
Body <=128 KiB, query 1..256 UTF-8 bytes, raw input <=256 KiB, reader
output <=64 KiB. No new fetch: a URL is a caller-supplied label, not proof
of source authenticity. Use independently verified public/synthetic
snapshots only. Obvious credential filters are defense-in-depth, not
secret detection. No private prompts, account data, credentials or
provider responses.

Windows schema `floppy.snapshot-answer-cache.windows.v2`, marker
`.floppy-snapshot-cache-win-v2`; never mix with the Linux store. The
cache key hashes schema, **reviewed immutable build identity**, explicit
scope and exact input bytes. BuildIdentity is a mandatory lowercase
SHA-256 of a manifest recording hashes of all reviewed linked source
files (including cache/adapter/direct wrapper), upstream revision,
compiler/target/release mode and security-relevant compile defines.
The manifest must be generated from the actual reviewed build inputs,
not supplied by a request. This is a versioned build identity, **not**
a runtime measurement or self-attestation of the loaded executable.
The trusted deployment manager must separately verify the actual
cache and bridge executable SHA-256 from the accepted build manifest
before running, and keep binaries, source and tooling in trusted
directories inaccessible to untrusted writers. Do not re-use a build
identity for modified source/configuration. Both CLIs may share a
dedicated store only when they are built from the same reviewed
manifest with the same trusted config. Different scopes/builds cannot
share a cache entry.

The included adapter is an in-process Nim API/CLI for a Windows build
that explicitly links this source; it is not installed in other IAs,
does not replace nim-ai-bridge's Linux FULL_TREE implementation, and
does not yet establish cross-device messaging or a model-token saving.

## Storage and concurrency

The operator must create a **new dedicated private local NTFS folder**
with protected DACL, current service account as owner, and inheritable
allow ACEs only for that account (SYSTEM/admin are trusted OS principals
also accepted). Cache rejects broad/unprotected DACL, reparse points
in any path component, non-disk objects, hardlinked files and oversized
entries. Parent directory handles remain open without write/delete
sharing during operations. Children are inspected through the actual
opened handle, not only path attributes. Existing marker and lock file
are verified. Use a separate restricted OS service account for
untrusted local processes; no protection is claimed against malicious
same-user processes, administrators, kernel/file-system filters, hostile
toolchains or compromised operator configuration. The test uses a
private synthetic temporary directory only.

An exclusive Win32 lock file handle serializes cooperating processes
with 10-second acquisition bound. File reads/writes are bounded;
temporary envelope is flushed and same-directory MoveFileExW with
replace/write-through publishes it. On subsequent miss, a checked
leftover stage can be removed. This is process-restart recovery evidence,
not a power-loss guarantee or a claim of Windows transactional CAS.
Cache entries are checked for metadata, TTL, result hash, source/body
digest and every evidence byte offset before replay. TTL defaults to
600 s and max entries to 64. At capacity new keys bypass without writing;
existing keys can recompute. No eviction/automatic cleanup of unrelated
files. The CLI accepts bounded stdin but an outer caller deadline is
still needed for a producer that never sends EOF.

Stdout: unchanged `floppy.answer.v1` JSON; stderr: only generic
`cache_status=hit|miss|bypass reader_executions=0|1` or
`bridge_cache_status=...`. Error is generic, nonzero, no raw input.
A hit avoids deterministic reader work only, not model tokens or quotas.

## Native test

From a reviewed checkout using Nim 2.4.2 Windows amd64 (native, not WSL),
trusted compiler and Python 3:

```powershell
.\tests\run_native_tests.ps1
```

The runner copies only named source/test files into a fresh temporary
directory, creates an isolated private test store, computes build
identity, compiles three actual release executables and verifies
synthetic/public runtime parity, mixed cache/bridge concurrency,
input/ACL/path hardening, TTL, corrupt result and identity recovery,
capacity, and leftover stage recovery. The public excerpt is from
the exact public upstream Git blob (verified SHA-1 after undoing Windows
CRLF conversion); no website fetch. It leaves the synthetic directory
and hashes for review. If local execution policy disallows a script,
keep the policy unchanged and review/run its commands interactively.
Do not point this runner at an installed or existing store.

The source modules are opt-in only. To build a deployable instance,
adapt the reviewed manifest/build procedure for your new private store
and independently approved origin, explicitly verify the final binary
hashes, and obtain separate operational review before configuring any
agent. No global registration/service/startup changes are performed
by the test.
