# Experimental Floppy cache policy in Blood 0.0.30

Nim remains the production implementation. This isolated pilot proves parity for three pure functions, not an alternative cache service. The Blood standard library's SHA-256 is unaudited according to the bundled v0.0.30 skill. Do not use this pilot to protect production cache integrity or authorize requests.

Reference: kbelludoo/FloppyURL-Nim commit c628419f97e894080242ed6933d2e38f8c94c085, independently verified Git blob IDs:

- src/snapshot_cache.nim: e5a44818fa96d42fdcf4adc1413b1d21007c80c5
- src/sha256.nim: 17e63a2a0364843d974ecd2d16bcaff1fa1fe4c1 (exact source copied here; retain original project licensing)
- tests/test_snapshot_cache.py: 45c3cdcd777e3cbd45c6b19219f73636ba148325

Ported: SHA-256 key material (schema, NUL, reader pin, NUL, scope, NUL, exact raw bytes), digest filename key shape, TTL validity predicate. Not ported: safe request parser, provenance verification, filesystem, eviction, cache envelopes, private directories, concurrency/locks, corruption recovery, reader integration, runtime policy or network.

## Run offline

Install/verify releases of Nim 2.4.4 and Blood 0.0.30 via their official release distribution, with Clang >=16 and a compatible linker. Put the executables on PATH, or use absolute NIM and BLOOD environment variables. See Blood's own released README and skill for supported compiler setup; no dependencies needed. Do not run the toolchain downloader as part of the test.

    sha256sum -c SHA256SUMS
    sh run.sh
    RUN_VM=1 sh run.sh

For a manually unpacked Clang, set BLOOD_CC to the verified Clang executable, ensure its linker is on PATH and its verified shared libraries are available. The runner copies only its own source files to a temporary directory, runs offline, regenerates fixture test code and compares it to the checked-in suite, and removes only that directory. It does not read real snapshots, credentials or contact a provider.

The generator verifies 637 fixture results from exact Nim source expressions against independent Python hashlib and arithmetic before generating the parity tests. 160 key vectors include UTF-8, public code excerpt, whitespace/query variation, synthetic reader IDs, byte boundaries, 128/256 KiB deterministic inputs. 267 key-shape vectors include exhaustive single-byte substitutions. 210 timestamp cases include TTL boundary, future time, negative time and maximum signed 64-bit values. An additional smoke test gives 638 checks. All reader pins in fixtures are synthetic; they identify no deployed service.

Replay outputs must be byte-identical and have SHA-256 df24b89a63bb80f5cf20c4dc5a358c0a7da6eaf6e22b76005056e52f184aad00. The benchmark runs the same fixture batch with alternating process order: 4 warmups, 20 measured per executable, exact output checked each time. Wall time and executable size reflect the harness including parsing and I/O, not an equivalent production cache benchmark (Blood buffers input, Nim streams it). No justified RAM saving claim. No model usage or quota saving is established.
