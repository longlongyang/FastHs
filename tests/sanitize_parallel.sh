#!/bin/sh
# Linux. Exercise both the C scheduler and the generated load/store loops.
set -eu
cc=${CLANG:-clang}
dir=build/parallel-sanitizers
mkdir -p "$dir"
(ulimit -s unlimited 2>/dev/null || true; FASTHS_DIR=. bin/fhs -O2 -S tests/ok/parallel_simd.hs -o "$dir/input.ll")
for tool in address thread; do
    flags=$tool
    if [ "$tool" = address ]; then flags=address,undefined; fi
    # Handwritten IR must opt in to the corresponding LLVM instrumentation.
    sed -E "s/^(define .*)\\{$/\\1sanitize_$tool {/" "$dir/input.ll" > "$dir/check.ll"
    grep -q "^define .*@range\\..*sanitize_$tool" "$dir/check.ll"
    set -- -O1 -g -pthread -fno-omit-frame-pointer "-fsanitize=$flags" -fno-sanitize-recover=all
    "$cc" "$@" tests/parallel_runtime.c -o "$dir/runtime"
    timeout 60s "$dir/runtime"
    "$cc" "$@" -Wno-override-module -DFAST_POOL_SIZE=8388608ULL "$dir/check.ll" \
        rt/fastrt.c rt/parallel.c -o "$dir/program"
    timeout 60s "$dir/program" > "$dir/actual"
    cmp tests/ok/parallel_simd.out "$dir/actual"
done
