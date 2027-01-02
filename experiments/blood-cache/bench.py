"""Fixture-harness timing only; not a production cache benchmark."""
from pathlib import Path
import statistics
import subprocess
import time

data = Path("oracle-input.txt").read_bytes()
expected = Path("oracle-output.txt").read_bytes()
samples = {"oracle": [], "replay": []}
for i in range(24):
    names = ("oracle", "replay") if i % 2 == 0 else ("replay", "oracle")
    for name in names:
        start = time.perf_counter_ns()
        proc = subprocess.run(["./" + name], input=data, capture_output=True, check=True)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        assert proc.stdout == expected and not proc.stderr
        if i >= 4:
            samples[name].append(elapsed)
for name, elapsed in samples.items():
    print(name, "fixture_replay_runs=", len(elapsed), "median_ms=", round(statistics.median(elapsed), 3),
          "range_ms=", (round(min(elapsed), 3), round(max(elapsed), 3)),
          "binary_bytes=", Path(name).stat().st_size)
print("No production cache or RAM benchmark; harnesses have different I/O strategies.")
