#!/bin/sh
set -eu
SRC=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
NIM=${NIM:-nim}
BLOOD=${BLOOD:-blood}
NIM=$(command -v "$NIM")
BLOOD=$(command -v "$BLOOD")
"$NIM" --version | grep 'Version 2.4.4 '
"$BLOOD" --version | grep 'blood 0.0.30 '
T=$(mktemp -d "${TMPDIR:-/tmp}/floppy-blood-replay.XXXXXX")
trap 'rm -rf -- "$T"' EXIT HUP INT TERM
mkdir "$T/src" "$T/home" "$T/cache"
cp "$SRC"/main.blood "$SRC"/main_tests.blood "$SRC"/package.blood "$SRC"/oracle.nim "$SRC"/sha256.nim "$SRC"/generate_fixtures.py "$SRC"/bench.py "$T/src/"
cd "$T/src"
# Only local, verified toolchain. No dependencies, downloads, or model calls.
export HOME="$T/home" XDG_CACHE_HOME="$T/cache" BLOOD_TOOLCHAIN=local BLOOD_OFFLINE=1 BLOOD_TOOLCHAIN_AUTO=0
"$NIM" c -d:release --hints:off --nimcache:nimcache --out:oracle oracle.nim
python3 generate_fixtures.py
cmp "$SRC/main_tests.blood" main_tests.blood
"$BLOOD" --frozen check
"$BLOOD" --frozen lint
if [ "${RUN_VM:-0}" = 1 ]; then "$BLOOD" --frozen test --engine vm --all-reaching; fi
"$BLOOD" --frozen test --engine native --all-reaching
"$BLOOD" --frozen build -o replay
./replay < oracle-input.txt > blood-output.txt
cmp oracle-output.txt blood-output.txt
printf '%s  %s\n' df24b89a63bb80f5cf20c4dc5a358c0a7da6eaf6e22b76005056e52f184aad00 blood-output.txt | sha256sum -c -
python3 bench.py
