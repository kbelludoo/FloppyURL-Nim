# Opt-in native Windows snapshot-evidence MCP

This additive, offline helper wraps the reviewed Windows Floppy in-process
snapshot adapter from commit `55c7794a6515a876c14920a70d111f72c19bfdcc`.
It does **not** register an MCP plugin, start a service, fetch URLs,
execute commands, read caller-specified paths, execute JavaScript, call
a model/provider, or offer a generic FULL_TREE result cache.

After initialization, one `tools/call` gives verified evidence and reader
execution counts in one response:

```json
{"name":"snapshot_evidence","arguments":{"scope":"synthetic","snapshot":{"url":"https://public.example/","body":"Synthetic amber fruit evidence.","content_type":"text/plain","view":"answer","query":"amber fruit"}}}
```

The only advertised tool is `snapshot_evidence`. It accepts exactly
`scope` and the five snapshot fields. Scope must be explicit:
`synthetic` uses the fixed synthetic origin; `public` uses one independently
approved compile-time HTTPS origin. Public scope remains disabled with
the module's default empty origin. The isolated test below uses the
user's public FloppyURL-Nim repository at the exact pinned Git blob under
`https://github.com`; it never fetches anything from GitHub.

The caller must independently verify content is public or synthetic: a
URL label is not proof of origin or authenticity. Never submit private
prompts, credentials, private files, account data or model responses. The
existing obvious-credential filter is defense-in-depth, not DLP.

The response includes scope, source URL/byte count/SHA-256, verified
evidence text with exact UTF-8 byte offsets, an omission count, cache
hit/miss/bypass, and deterministic reader execution count. It does not
include a raw source-body field. A valid evidence span may equal a short
source. Spans are kept whole and omitted explicitly if required for the
8 KiB evidence-text or 32 KiB serialized response limit. It cannot
fabricate new evidence or model answers. The normalized five-field JSON
and explicit scope, plus the reviewed native build identity, bind the
cache key. Changed source or query misses.

## Protocol and limits

Supports a deliberately narrow MCP 2024-11-05 handshake (empty client
capabilities); other versions/capabilities are not claimed compatible.
NDJSON and bounded legacy Content-Length framing are accepted. Raw
requests are limited to 256 KiB, body to 128 KiB, query to 256 bytes,
JSON depth to 12. Unknown fields, unsupported methods, duplicate decoded
keys, invalid UTF-8, malformed/truncated framing, and oversized requests
are rejected. Invalid framing closes the connection with a generic
error; malformed bounded JSON returns -32700. A caller watchdog is
required for incomplete live stdio input. Generic cache_get/cache_put,
cache_gc, cache_stats, shell and hash-files remain disabled.

See [Windows snapshot cache](WINDOWS_SNAPSHOT_CACHE.md) for storage
threat model and native security constraints. The cache directory is
compile-time pinned, not requested over MCP. The native module checks
protected owner-only DACL, reparse points, single-link files and bounded
locks. No claim against malicious same-user processes, administrators,
hostile toolchains or power failure. No raw user input in diagnostic
errors. No global installation or automatic registration.

## Reproduce on native Windows

Use a trusted Windows amd64 Nim 2.4.2 compiler and Python 3, from a
reviewed checkout. The runner checks the six linked upstream sources
against exact Git blob hashes (normalizing only checkout line endings),
copies them and the new wrapper/tests into a new GUID-named temporary
directory, creates its own protected test store and marker, and records
actual source SHA-256 hashes, compiler SHA-256, fixed protocol, scope
settings, origin, absolute test-store path, compile settings and limits
in a build manifest. Its SHA-256 is the build identity. The manifest
does not attest to the loaded binary; record and verify executable
hashes separately before any future deployment.

```powershell
.\tests\run_snapshot_mcp_win_tests.ps1
```

If local execution policy disallows a script, leave it unchanged. Review
and execute the individual commands interactively only where permitted.
The runner cannot point at an existing or installed store; it leaves a
synthetic test fixture for review. Do not publish this temporary fixture,
build manifest, or binaries. Production requires separate trusted
build, origin approval, store ACL review and real-client interoperability
tests before configuring any agent.

## Native evidence

Windows native Nim 2.4.2, amd64, release ORC:
- 80 protocol, input, cache and evidence checks; additional protected
  broad-DACL and reparse-root rejection plus original owner-only test
  store restoration byte-for-byte.
- Actual direct reader evidence parity; cold=1 deterministic reader
  execution, warm=0. 12 concurrent identical public snapshots →
  1 miss, 11 hits. Changed body/query both miss. TTL and corruption
  regenerate. Hardlink rejected.
- Synthetic large source: 51,920 source bytes → 704-byte full MCP
  JSON-RPC response; direct reader JSON was 1,029 bytes. Verified
  evidence text and offsets match; no raw source-body field.
- Input/framing rejection did not create/update cache entries.

This is deterministic reader work and payload-byte evidence, **not**
measured billed tokens, provider/model latency, quota savings, general
client compatibility, or live deployment. No provider/network calls
were used in tests.
