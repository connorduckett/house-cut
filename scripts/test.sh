#!/bin/bash
# Builds and runs every check section side by side. Exits non-zero if any fails. Name sections to run only those.
set -uo pipefail; cd "$(dirname "$0")/.."
bash scripts/make-media.sh & MEDIA=$!   # media and build don't depend on each other
. scripts/env.sh; swift build -c release --product Checks > build/checks.log 2>&1 || { wait; grep -E "error:|ld:|Undefined|\", ref" build/checks.log | sort -u | head -20; exit 1; }; wait $MEDIA || exit 1
OUT=$(mktemp -d); RC=0; S=("$@"); [ $# = 0 ] && S=(edit picture sound speech sync video formats subject store motion); PIDS=()
for s in "${S[@]}"; do HOUSECUT_HOME="$PWD/build/home-$s" .build/release/Checks "$s" > "$OUT/$s" 2>&1 & PIDS+=("$!"); done
for i in "${!S[@]}"; do wait "${PIDS[$i]}" || { RC=1; echo "== ${S[$i]} FAILED"; }; cat "$OUT/${S[$i]}"; done
rm -rf "$OUT"; [ $RC = 0 ] && echo "All sections passed."; exit $RC
