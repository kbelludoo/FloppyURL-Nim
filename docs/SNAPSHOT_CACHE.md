# Optional deterministic snapshot answer cache (Linux)

This command is an **offline**, opt-in cache of Floppy's deterministic
`--read` result. It is not the web proxy, a model-output cache, a provider
router, a quota bypass, a credential store, or the bridge's FULL_TREE
cache. It does not fetch URLs, run JavaScript, execute arbitrary commands,
dispatch provider jobs, or store approval cards.

## Prepare a reviewed reader and dedicated store

Use Nim 2.4.4 on Linux and an independently reviewed, immutable Floppy
executable that supports `--read`. The path and expected SHA-256 are
compile-time configuration: verify them against your audited build
manifest. Keep the reader and its ancestor directories controlled by
root or the service user. Never point the cache at an executable selected
by an incoming request.

```sh
# Example paths only; run as the intended service user.
export READER=/absolute/path/to/audited/floppy-reader
export AUDITED_SHA256='64-lowercase-hex-from-your-reviewed-build-manifest'
# Verify separately before compiling:
sha256sum "$READER"

umask 077
STORE="$HOME/.floppy-snapshot-cache-v1"
# Create a *new* dedicated directory; do not adopt or chmod existing data.
mkdir -m 700 "$STORE"
printf 'floppy.snapshot-answer-cache.v1\n' > "$STORE/.floppy-snapshot-cache-v1"
nim c -d:release --mm:orc -o:floppy-snapshot-cache \
  -d:ReaderPath="$READER" -d:ReaderSha256="$AUDITED_SHA256" \
  -d:CacheDir="$STORE" -d:PublicOrigin=https://github.com \
  src/snapshot_cache.nim
```

Without `PublicOrigin`, only the explicit synthetic mode can run.
`PublicOrigin` is one approved HTTPS DNS origin, not a wildcard or
credential. The private store needs its exact marker, real directories,
current-user ownership, and no group/other permissions. Do not share it
between users or with FULL_TREE storage. A rejected/locked store may
produce a fresh result without writing.

## Use from a local agent or bridge

Pass the **exact snapshot JSON bytes** to stdin. All five fields are
required; no extra fields are accepted. Only `content_type=text/plain`
and `view=answer` are supported, with a body of at most 128 KiB (raw
request at most 256 KiB). Use the explicit scope for the content:

```sh
printf '%s' '{"url":"https://public.example/","body":"Public synthetic evidence: amber fruit.","content_type":"text/plain","view":"answer","query":"amber fruit"}' \
  > /tmp/floppy-synthetic-snapshot.json
./floppy-snapshot-cache --synthetic-snapshot < /tmp/floppy-synthetic-snapshot.json
./floppy-snapshot-cache --synthetic-snapshot < /tmp/floppy-synthetic-snapshot.json

# For an independently authorized public snapshot from the approved origin:
./floppy-snapshot-cache --public-snapshot < /path/to/public-snapshot.json
```

Stdout is the reader's exact `floppy.answer.v1` JSON. Stderr contains
only a status line `cache_status=hit|miss|bypass reader_executions=0|1`
on success; a generic error and nonzero exit otherwise. A bridge can
consume the evidence and byte offsets without confusing a replay with
a new reader execution. This command never invokes an AI provider. It
does not assert that the caller's supplied snapshot came from that URL:
only use independently verified public or synthetic sources. Credential
pattern checks are defense-in-depth, **not a secret detector**. No
private content, prompts, model responses, approvals or account data.

## Provenance and storage

The key hashes a separate schema, the pinned reader executable SHA-256,
the explicit scope and the exact input bytes. A hit requires matching
entry metadata, TTL and result hash, and revalidates source/body hashes,
source length, extracted-text hash and every evidence byte offset.
Negative evidence is cacheable. Every invocation rechecks the reader
pin before returning a hit or executing it.

Entries are `snapshot-<sha256>.json`, private regular files. A global
OS flock serializes misses, and a same-directory temp file plus fsync
and atomic rename publishes the result; lock timeout bypasses the cache.
No-follow nonblocking opens reject symlinks and FIFOs rather than
following or waiting on them. Only this cache's namespaced entries are
evicted inside the marked store; unrelated file names are left alone.
TTL defaults to 600 seconds and max entries to 64. Expiry uses wall
clock and stale entries are pruned lazily on misses; this is not a
durable time-attestation service. No protection is claimed against a
malicious process running with the same service UID. Use a separate
service owner, immutable audited binaries, and an outer request deadline.

A hit reduces deterministic reader executions only. It does not prove
any reduction in billed model tokens or provider quota. Hashing the
reader on every CLI invocation can make tiny snapshots slower.

## Offline reproducible tests

Use an audited Floppy binary and its independently established pin:

```sh
NIM=nim FLOPPY_READER="$READER" FLOPPY_READER_SHA256="$AUDITED_SHA256" \
  python3 tests/test_snapshot_cache.py
```

The test runner compiles the cache in a new private temporary directory;
it does not use a production store or contact a website. It verifies a
synthetic dataset and an exact public source excerpt copied from this
repository (pinned commit), byte-identical direct/cold/warm output,
12 concurrent identical requests (one actual reader invocation),
expiry, corruption, offset/provenance validation, capacity, unsafe
paths, permissions, marker, symlink/FIFO, and scope/credential negatives.
Timings are measured locally, not promised for all inputs.
