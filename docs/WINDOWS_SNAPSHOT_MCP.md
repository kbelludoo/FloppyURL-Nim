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

Supports a narrow legacy MCP initialize handshake for the implemented
tool subset, choosing the requested supported version among
`2024-11-05`, `2025-03-26`, `2025-06-18`, and `2025-11-25`. An
unsupported date-shaped request receives the newest implemented legacy
version; an incompatible client must disconnect. The current stateless
`2026-07-28` lifecycle is not implemented: `server/discover` returns
method-not-found so a client with legacy fallback can initialize.

The bounded handshake accepts standard, narrowly typed roots, sampling,
elicitation, tasks and inert experimental-marker metadata, optional
client identity labels/icons, and progressToken. They are discarded,
never persisted or echoed, never grant permission, and do not enable
roots, network, sampling, elicitation, tasks, icon reads/fetching or
progress callbacks. Unknown/malformed capability markers or request
metadata are rejected. Only the snapshot tool is advertised. Handshake
is limited to 8 KiB. This is a deliberately limited legacy subset, not
a full MCP conformance claim.

Primary references: [legacy lifecycle and version negotiation](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle),
[legacy schema](https://modelcontextprotocol.io/specification/2025-11-25/schema)
and [current stateless changes](https://modelcontextprotocol.io/specification/2026-07-28/changelog).
[OpenCode's documented MCP settings](https://opencode.ai/docs/mcp-servers)
describe legacy fallback; that is not a tested claim about a configured
client on this PC.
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
- 105 protocol, negotiation, input, cache and evidence checks; additional protected
  broad-DACL and reparse-root rejection plus original owner-only test
  store restoration byte-for-byte.
- All four legacy versions negotiate with typed standard client metadata,
  unsupported date offers the latest legacy version, modern discovery
  reports unsupported and permits legacy fallback. Client capability
  declarations never authorize callbacks. Malformed/oversized handshake
  and task/unknown request metadata are rejected.
- Actual direct reader evidence parity; cold=1 deterministic reader
  execution, warm=0. 12 concurrent identical public snapshots →
  1 miss, 11 hits. Changed body/query both miss. TTL and corruption
  regenerate. Hardlink rejected.
- Synthetic large source: 51,920 source bytes → 704-byte full MCP
  JSON-RPC response; direct reader JSON was 1,029 bytes. Verified
  evidence text and offsets match; no raw source-body field.
- Input/framing rejection did not create/update cache entries.

## Optional official SDK interoperability smoke (Windows)

The native JSON-RPC suite above is independent of the provider SDK.
An additional offline smoke uses an **already installed, trusted**
`@modelcontextprotocol/sdk` 1.32.2. It neither installs a package nor
accesses a provider account. `tests/sdk-smoke.cjs` accepts an absolute
SDK package root, an exact reviewed native executable, a fresh fixture,
and the expected executable SHA-256 (all from the operator's own
reviewed build). It invokes the actual SDK Client with stdio, initializes,
lists tools and calls `snapshot_evidence` twice in two independent
processes. It fails if results or offsets differ.

Prerequisites: use a **new** temporary fixture, not an existing cache,
and prepare it by reviewing the test runner's pinned-source, owner-only
ACL, marker, build-manifest and compilation steps through the MCP build
(before running its other smoke tests). The executable must be compiled
for this exact fixture's `private-store` path; that store must contain
only the original marker. Record its executable SHA-256 separately.
Never clear an existing store or change the execution policy to satisfy
this test. Leave existing SDK/client and user profile configuration
unchanged.

Launch the script with a cleared process environment: only trusted
SystemRoot, SystemDrive and PATH plus new, empty, direct-child fixture
directories for HOME, USERPROFILE, APPDATA, LOCALAPPDATA, TEMP, TMP,
XDG_CONFIG_HOME, XDG_DATA_HOME and XDG_CACHE_HOME. The script checks the
absolute paths, fresh directories, manifest/store binding, binary hash
and SDK package identity/version. A process launcher such as PowerShell
ProcessStartInfo (UseShellExecute=false) can supply this environment.
Use only the reviewed installed SDK, no network, package download, or
provider/session startup.

```text
node tests/sdk-smoke.cjs <absolute-installed-sdk-root> <absolute-fixture/snapshot-mcp.exe> <absolute-fresh-fixture> <expected-lowercase-exe-sha256>
```

In two native fresh builds with the official SDK 1.32.2, both actual
sessions listed exactly `snapshot_evidence`. The independent cold/warm
calls returned identical verified evidence, with one reader execution
then zero. Synthetic source: 43,920 bytes; request arguments: 45,068
bytes; SDK result: 654/653 bytes. Both source and evidence SHA-256 and
byte-offset substrings were verified. No fetch, model answer, provider
call or global installation; the parameterized smoke passed again.

This is deterministic reader work and payload-byte evidence, **not**
measured billed tokens, provider/model latency, quota savings, a claim
of universal client compatibility, or live deployment. In particular,
a large source passed in a model-generated tool argument is not itself
a token saving. Actual SDK interoperability does not establish
Antigravity/OpenCode/Kiro registration or operation. OpenCode's isolated
startup attempted external network before the handshake and was stopped;
no connection was forwarded and no handshake was observed. Do not
consider that a Floppy protocol failure or retry a blocked startup as a
workaround.
