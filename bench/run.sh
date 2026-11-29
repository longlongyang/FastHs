#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BENCH_DIR="$ROOT/bench"
BUILD="$BENCH_DIR/build"
mkdir -p "$BUILD"

FHS="${FHS:-$ROOT/MicroHs/bin/fhs}"
FASTHS_DIR="${FASTHS_DIR:-$ROOT/MicroHs}"
MHS="${MHS:-$ROOT/MicroHs/bin/mhs}"
MHSDIR="${MHSDIR:-$ROOT/MicroHs}"
RUNS="${RUNS:-3}"

CPU="$(lscpu | awk -F: '/Model name/{gsub(/^[ \t]+/,"",$2); print $2; exit}')"
CLANG_VER="$(clang --version | head -n 1)"
MHS_REV="$(git -C "$ROOT/MicroHs" rev-parse --short HEAD 2>/dev/null || echo "N/A")"
FHS_REV="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "uncommitted")"

# Measure wall time (ms) and max RSS (KB) over RUNS iterations, taking min wall ms and max RSS.
measure_bin() {
  local bin="$1"
  local input="$2"
  local out_file="$3"
  local best_ns=""
  local max_rss=0
  local rss_file="$BUILD/rss.tmp"
  for _ in $(seq 1 "$RUNS"); do
    local t0 t1 dt rss
    t0="$(date +%s%N)"
    /usr/bin/time -f "%M" -o "$rss_file" "$bin" <<< "$input" > "$out_file"
    t1="$(date +%s%N)"
    dt=$((t1 - t0))
    rss="$(cat "$rss_file" | tr -d ' \t\r\n')"
    if [ -z "$best_ns" ] || [ "$dt" -lt "$best_ns" ]; then
      best_ns="$dt"
    fi
    if [ "$rss" -gt "$max_rss" ]; then
      max_rss="$rss"
    fi
  done
  local ms
  ms="$(awk -v ns="$best_ns" 'BEGIN { printf "%.2f", ns / 1000000.0 }')"
  echo "$ms $max_rss"
}

measure_compile_ms() {
  local t0 t1
  t0="$(date +%s%N)"
  "$@" >/dev/null 2>&1
  t1="$(date +%s%N)"
  awk -v ns="$((t1 - t0))" 'BEGIN { printf "%.1f", ns / 1000000.0 }'
}

BENCH_LIST="fib:32 loop:5000000 adt:50000"
if [ -f "$BENCH_DIR/fasths/lists.hs" ] && [ "${INCLUDE_LISTS:-0}" = "1" ]; then
  BENCH_LIST="$BENCH_LIST lists:200000"
fi

OUT_MD="$BENCH_DIR/results.md"
{
  echo "# Benchmark Results"
  echo ""
  echo "- CPU: $CPU"
  echo "- Clang: $CLANG_VER"
  echo "- MicroHs rev: \`$MHS_REV\` (executable compiled via \`mhs\` + \`cc -O3\`)"
  echo "- FastHs rev: \`$FHS_REV\` (compiler: \`$FHS\`)"
  echo "- Repetitions: min wall time of $RUNS runs; GHC not installed on this machine"
  echo ""
  echo "## Runtime Performance"
  echo ""
  echo "| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs MicroHs | Ratio vs C -O2 |"
  echo "|---|---:|---:|---:|---:|---:|---:|---:|"
} > "$OUT_MD"

for item in $BENCH_LIST; do
  name="${item%%:*}"
  inp="${item#*:}"

  FASTHS_DIR="$FASTHS_DIR" "$FHS" -O2 "$BENCH_DIR/fasths/$name.hs" -o "$BUILD/fhs_o2_$name"
  FASTHS_DIR="$FASTHS_DIR" "$FHS" -O0 "$BENCH_DIR/fasths/$name.hs" -o "$BUILD/fhs_o0_$name"
  clang -O2 "$BENCH_DIR/c/$name.c" -o "$BUILD/c_o2_$name"

  has_mhs=0
  if [ -x "$MHS" ] && [ -f "$BENCH_DIR/haskell/$name.hs" ]; then
    MHSDIR="$MHSDIR" "$MHS" -i"$BENCH_DIR/haskell" "$BENCH_DIR/haskell/$name.hs" -o "$BUILD/mhs_$name" >/dev/null
    has_mhs=1
  fi

  read -r fhs2_ms fhs2_rss <<< "$(measure_bin "$BUILD/fhs_o2_$name" "$inp" "$BUILD/out_fhs2_$name")"
  read -r fhs0_ms fhs0_rss <<< "$(measure_bin "$BUILD/fhs_o0_$name" "$inp" "$BUILD/out_fhs0_$name")"
  read -r c2_ms   c2_rss   <<< "$(measure_bin "$BUILD/c_o2_$name"   "$inp" "$BUILD/out_c2_$name")"

  diff -u "$BUILD/out_c2_$name" "$BUILD/out_fhs2_$name"
  diff -u "$BUILD/out_c2_$name" "$BUILD/out_fhs0_$name"

  mhs_cell="N/A"
  speedup="N/A"
  if [ "$has_mhs" -eq 1 ]; then
    read -r mhs_ms mhs_rss <<< "$(measure_bin "$BUILD/mhs_$name" "$inp" "$BUILD/out_mhs_$name")"
    diff -u "$BUILD/out_c2_$name" "$BUILD/out_mhs_$name"
    mhs_cell="${mhs_ms} ms / ${mhs_rss} KB"
    speedup="$(awk -v m="$mhs_ms" -v f="$fhs2_ms" 'BEGIN { printf "%.1fx", (f > 0 ? m / f : 0) }')"
  fi

  ratio_c="$(awk -v f="$fhs2_ms" -v c="$c2_ms" 'BEGIN { printf "%.2fx", (c > 0 ? f / c : 0) }')"
  printf '| `%s` | `%s` | %s ms / %s KB | %s ms / %s KB | %s | %s ms / %s KB | **%s** | %s |\n' \
    "$name" "$inp" "$fhs2_ms" "$fhs2_rss" "$fhs0_ms" "$fhs0_rss" "$mhs_cell" "$c2_ms" "$c2_rss" "$speedup" "$ratio_c" >> "$OUT_MD"
done

{
  echo ""
  echo '## Compile Time (`adt.hs`)'
  echo ""
  echo "| Compiler | Compile Time (ms) |"
  echo "|---|---:|"
} >> "$OUT_MD"

fhs_ct="$(measure_compile_ms env FASTHS_DIR="$FASTHS_DIR" "$FHS" -O2 "$BENCH_DIR/fasths/adt.hs" -o "$BUILD/ct_fhs_adt")"
echo "| FastHs (\`$FHS\`, -O2) | ${fhs_ct} ms |" >> "$OUT_MD"

if [ -x "$MHS" ]; then
  mhs_ct="$(measure_compile_ms env MHSDIR="$MHSDIR" "$MHS" -i"$BENCH_DIR/haskell" "$BENCH_DIR/haskell/adt.hs" -o "$BUILD/ct_mhs_adt")"
  echo "| MicroHs (\`$MHS\`) | ${mhs_ct} ms |" >> "$OUT_MD"
fi

cat "$OUT_MD"
