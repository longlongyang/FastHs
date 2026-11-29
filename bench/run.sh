#!/usr/bin/env bash
set -euo pipefail

ulimit -s unlimited 2>/dev/null || true

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BENCH_DIR="$ROOT/bench"
BUILD="$BENCH_DIR/build"
mkdir -p "$BUILD"

FHS="${FHS:-$ROOT/bin/fhs}"
FASTHS_DIR="${FASTHS_DIR:-$ROOT}"
STAGE0_FHS="${STAGE0_FHS:-$ROOT/MicroHs/bin/fhs}"
MHS="${MHS:-$ROOT/MicroHs/bin/mhs}"
MHSDIR="${MHSDIR:-$ROOT/MicroHs}"
GHC="${GHC:-$(command -v ghc || true)}"
RUNS="${RUNS:-3}"

CPU="$(lscpu | awk -F: '/Model name/{gsub(/^[ \t]+/,"",$2); print $2; exit}')"
CLANG_VER="$(clang --version | head -n 1)"
MHS_REV="$(git -C "$ROOT/MicroHs" rev-parse --short HEAD 2>/dev/null || echo "N/A")"
FHS_REV="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo "uncommitted")"
GHC_VER="N/A"
if [ -n "$GHC" ] && [ -x "$GHC" ]; then
  GHC_VER="$("$GHC" --version)"
fi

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

BENCH_LIST="${BENCH_LIST:-fib:32 loop:5000000 adt:50000 lists:50000}"
HAS_MHS=0
if [ -x "$MHS" ]; then
  HAS_MHS=1
fi
HAS_GHC=0
if [ -n "$GHC" ] && [ -x "$GHC" ]; then
  HAS_GHC=1
fi

OUT_MD="$BENCH_DIR/results.md"
{
  echo "# Benchmark Results"
  echo ""
  echo "- CPU: $CPU"
  echo "- Clang: $CLANG_VER"
  echo "- FastHs rev: \`$FHS_REV\` (self-hosted compiler: \`$FHS\`)"
  if [ "$HAS_GHC" -eq 1 ]; then
    echo "- GHC: $GHC_VER"
  fi
  if [ "$HAS_MHS" -eq 1 ]; then
    echo "- MicroHs rev: \`$MHS_REV\` (executable compiled via \`mhs\` + \`cc -O3\`)"
  fi
  echo "- Repetitions: min wall time / max RSS of $RUNS runs"
  echo ""
  echo "## Runtime Performance"
  echo ""
  hdr="| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS)"
  sep="|---|---:|---:|---:"
  if [ "$HAS_GHC" -eq 1 ]; then
    hdr="$hdr | GHC -O2 (ms / RSS) | GHC -O0 (ms / RSS)"
    sep="$sep|---:|---:"
  fi
  if [ "$HAS_MHS" -eq 1 ]; then
    hdr="$hdr | MicroHs (ms / RSS)"
    sep="$sep|---:"
  fi
  hdr="$hdr | C clang -O2 (ms / RSS)"
  sep="$sep|---:"
  if [ "$HAS_GHC" -eq 1 ]; then
    hdr="$hdr | Speedup vs GHC -O2"
    sep="$sep|---:"
  fi
  if [ "$HAS_MHS" -eq 1 ]; then
    hdr="$hdr | Speedup vs MicroHs"
    sep="$sep|---:"
  fi
  hdr="$hdr | Ratio vs C -O2 |"
  sep="$sep|---:|"
  echo "$hdr"
  echo "$sep"
} > "$OUT_MD"

for item in $BENCH_LIST; do
  name="${item%%:*}"
  inp="${item#*:}"

  FASTHS_DIR="$FASTHS_DIR" "$FHS" -O2 "$BENCH_DIR/fasths/$name.hs" -o "$BUILD/fhs_o2_$name"
  FASTHS_DIR="$FASTHS_DIR" "$FHS" -O0 "$BENCH_DIR/fasths/$name.hs" -o "$BUILD/fhs_o0_$name"
  clang -O2 "$BENCH_DIR/c/$name.c" -o "$BUILD/c_o2_$name"

  read -r fhs2_ms fhs2_rss <<< "$(measure_bin "$BUILD/fhs_o2_$name" "$inp" "$BUILD/out_fhs2_$name")"
  read -r fhs0_ms fhs0_rss <<< "$(measure_bin "$BUILD/fhs_o0_$name" "$inp" "$BUILD/out_fhs0_$name")"
  read -r c2_ms   c2_rss   <<< "$(measure_bin "$BUILD/c_o2_$name"   "$inp" "$BUILD/out_c2_$name")"

  diff -u "$BUILD/out_c2_$name" "$BUILD/out_fhs2_$name"
  diff -u "$BUILD/out_c2_$name" "$BUILD/out_fhs0_$name"

  ratio_c="$(awk -v f="$fhs2_ms" -v c="$c2_ms" 'BEGIN { printf "%.2fx", (c > 0 ? f / c : 0) }')"
  row="| \`$name\` | \`$inp\` | ${fhs2_ms} ms / ${fhs2_rss} KB | ${fhs0_ms} ms / ${fhs0_rss} KB"

  ghc_speedup="N/A"
  if [ "$HAS_GHC" -eq 1 ]; then
    if [ -f "$BENCH_DIR/haskell/$name.hs" ]; then
      mkdir -p "$BUILD/ghc_o2_${name}_dir" "$BUILD/ghc_o0_${name}_dir"
      "$GHC" -O2 -outputdir "$BUILD/ghc_o2_${name}_dir" "$BENCH_DIR/haskell/$name.hs" -o "$BUILD/ghc_o2_$name" >/dev/null
      "$GHC" -O0 -outputdir "$BUILD/ghc_o0_${name}_dir" "$BENCH_DIR/haskell/$name.hs" -o "$BUILD/ghc_o0_$name" >/dev/null
      read -r ghc2_ms ghc2_rss <<< "$(measure_bin "$BUILD/ghc_o2_$name" "$inp" "$BUILD/out_ghc2_$name")"
      read -r ghc0_ms ghc0_rss <<< "$(measure_bin "$BUILD/ghc_o0_$name" "$inp" "$BUILD/out_ghc0_$name")"
      diff -u "$BUILD/out_c2_$name" "$BUILD/out_ghc2_$name"
      diff -u "$BUILD/out_c2_$name" "$BUILD/out_ghc0_$name"
      ghc_speedup="$(awk -v g="$ghc2_ms" -v f="$fhs2_ms" 'BEGIN { printf "%.2fx", (f > 0 ? g / f : 0) }')"
      row="$row | ${ghc2_ms} ms / ${ghc2_rss} KB | ${ghc0_ms} ms / ${ghc0_rss} KB"
    else
      row="$row | N/A | N/A"
    fi
  fi

  mhs_speedup="N/A"
  if [ "$HAS_MHS" -eq 1 ]; then
    if [ -f "$BENCH_DIR/haskell/$name.hs" ]; then
      MHSDIR="$MHSDIR" "$MHS" -i"$BENCH_DIR/haskell" "$BENCH_DIR/haskell/$name.hs" -o "$BUILD/mhs_$name" >/dev/null
      read -r mhs_ms mhs_rss <<< "$(measure_bin "$BUILD/mhs_$name" "$inp" "$BUILD/out_mhs_$name")"
      diff -u "$BUILD/out_c2_$name" "$BUILD/out_mhs_$name"
      mhs_speedup="$(awk -v m="$mhs_ms" -v f="$fhs2_ms" 'BEGIN { printf "%.1fx", (f > 0 ? m / f : 0) }')"
      row="$row | ${mhs_ms} ms / ${mhs_rss} KB"
    else
      row="$row | N/A"
    fi
  fi

  row="$row | ${c2_ms} ms / ${c2_rss} KB"
  if [ "$HAS_GHC" -eq 1 ]; then
    row="$row | **${ghc_speedup}**"
  fi
  if [ "$HAS_MHS" -eq 1 ]; then
    row="$row | **${mhs_speedup}**"
  fi
  row="$row | ${ratio_c} |"
  echo "$row" >> "$OUT_MD"
done

{
  echo ""
  echo "## Compile Time"
  echo ""
  echo "| Target | Compiler | Compile Time (ms) |"
  echo "|---|---|---:|"
} >> "$OUT_MD"

fhs_adt_ct="$(measure_compile_ms env FASTHS_DIR="$FASTHS_DIR" "$FHS" -O2 "$BENCH_DIR/fasths/adt.hs" -o "$BUILD/ct_fhs_adt")"
echo "| \`bench/fasths/adt.hs\` | FastHs self-hosted (\`bin/fhs -O2\`) | ${fhs_adt_ct} ms |" >> "$OUT_MD"

if [ "$HAS_GHC" -eq 1 ]; then
  rm -rf "$BUILD/ct_ghc_o2_dir" "$BUILD/ct_ghc_o0_dir"
  mkdir -p "$BUILD/ct_ghc_o2_dir" "$BUILD/ct_ghc_o0_dir"
  ghc_adt_o2_ct="$(measure_compile_ms "$GHC" -O2 -fforce-recomp -outputdir "$BUILD/ct_ghc_o2_dir" "$BENCH_DIR/haskell/adt.hs" -o "$BUILD/ct_ghc_o2_adt")"
  ghc_adt_o0_ct="$(measure_compile_ms "$GHC" -O0 -fforce-recomp -outputdir "$BUILD/ct_ghc_o0_dir" "$BENCH_DIR/haskell/adt.hs" -o "$BUILD/ct_ghc_o0_adt")"
  echo "| \`bench/haskell/adt.hs\` | GHC (\`ghc -O2\`) | ${ghc_adt_o2_ct} ms |" >> "$OUT_MD"
  echo "| \`bench/haskell/adt.hs\` | GHC (\`ghc -O0\`) | ${ghc_adt_o0_ct} ms |" >> "$OUT_MD"
fi

if [ -x "$STAGE0_FHS" ]; then
  s0_adt_ct="$(measure_compile_ms env FASTHS_DIR="$MHSDIR" "$STAGE0_FHS" -O2 "$BENCH_DIR/fasths/adt.hs" -o "$BUILD/ct_s0_adt")"
  echo "| \`bench/fasths/adt.hs\` | FastHs stage0 (MicroHs-hosted, \`-O2\`) | ${s0_adt_ct} ms |" >> "$OUT_MD"
fi

if [ "$HAS_MHS" -eq 1 ]; then
  mhs_adt_ct="$(measure_compile_ms env MHSDIR="$MHSDIR" "$MHS" -i"$BENCH_DIR/haskell" "$BENCH_DIR/haskell/adt.hs" -o "$BUILD/ct_mhs_adt")"
  echo "| \`bench/haskell/adt.hs\` | MicroHs (\`mhs\` + \`cc -O3\`) | ${mhs_adt_ct} ms |" >> "$OUT_MD"
fi

fhs_self_ct="$(measure_compile_ms env FASTHS_DIR="$FASTHS_DIR" "$FHS" -O1 -S --pool=4294967296 -i"$ROOT/src" "$ROOT/src/Main.hs" -o "$BUILD/ct_self.ll")"
echo "| \`src/Main.hs\` (17 modules, \`-S\`) | FastHs self-hosted (\`bin/fhs -O1 -S\`) | ${fhs_self_ct} ms |" >> "$OUT_MD"

if [ -x "$STAGE0_FHS" ]; then
  s0_self_ct="$(measure_compile_ms env FASTHS_DIR="$MHSDIR" "$STAGE0_FHS" -O1 -S --pool=4294967296 -i"$ROOT/src" "$ROOT/src/Main.hs" -o "$BUILD/ct_s0_self.ll")"
  echo "| \`src/Main.hs\` (17 modules, \`-S\`) | FastHs stage0 (MicroHs-hosted, \`-O1 -S\`) | ${s0_self_ct} ms |" >> "$OUT_MD"
fi

cat "$OUT_MD"
