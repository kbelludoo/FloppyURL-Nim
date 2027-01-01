## Numeric measurements of the native packager; no page, URL or content hash.
import std/[json, os, times, locks]

const PackObservationLog* = "mini_ia.observations.jsonl"
const MaxLogBytes = 16 * 1024 * 1024

var observationLock: Lock
initLock(observationLock)

proc observePack*(originalBytes, strippedBytes, injectedBytes,
                  packedInputBytes, compressedBytes, encodedChars,
                  suggestedLevel, suggestedTimeoutMs: int,
                  minified: bool, elapsedUs: int64,
                  path = PackObservationLog) =
  let line = $(%*{
    "schema": 1, "kind": "floppy_pack_observation", "ts": epochTime(),
    "inputs": [clamp(originalBytes.float / 500000.0, 0.0, 1.0)],
    "original_bytes": originalBytes, "stripped_bytes": strippedBytes,
    "injected_bytes": injectedBytes, "packed_input_bytes": packedInputBytes,
    "compressed_bytes": compressedBytes, "encoded_chars": encodedChars,
    "suggested_level": suggestedLevel,
    "action": (if minified: "minify" else: "skip_minify"),
    "action_applied": minified,
    "timeout_suggested_ms": suggestedTimeoutMs, "timeout_applied": false,
    "compressed_to_original": (if originalBytes > 0:
      %(compressedBytes.float / originalBytes.float) else: newJNull()),
    "elapsed_us": elapsedUs, "reward": newJNull()
  }) & "\n"
  withLock observationLock:
    try:
      if symlinkExists(path) or dirExists(path): return
      if fileExists(path):
        let info = getFileInfo(path, followSymlink = false)
        if info.kind != pcFile or info.size > MaxLogBytes - line.len: return
      let f = open(path, fmAppend)
      defer: f.close()
      f.write(line)
    except CatchableError:
      discard
