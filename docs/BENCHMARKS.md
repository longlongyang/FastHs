**English** | [简体中文](BENCHMARKS.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Benchmarks

## 1. Environment & Methodology

- **CPU**: Intel(R) Core(TM) i7-9750H @ 2.60GHz (6 cores / 12 threads)
- **OS / Arch**: Linux x86-64
- **C / LLVM Toolchain**: Ubuntu clang version 18.1.3
- **Compared Implementations**:
  - **Self-hosted FastHs** (`bin/fhs` at `-O2` and `-O0`)
  - **MicroHs** (measured prior to deletion, rev `4f06537c`, native executable via `mhs` + `cc -O3`)
  - **Reference C** (`clang -O2`)
  - **GHC**: not installed on this machine, so no GHC numbers are reported.
- **Methodology**: 3 runs per benchmark taking min wall time (`date +%s%N`) and max peak RSS (`/usr/bin/time -f %M`, KB); outputs cross-checked via `diff -u` across all implementations. See [bench/run.sh](../bench/run.sh).

## 2. Runtime Performance

| Benchmark | Description | Input | FastHs `-O2` (ms / RSS) | FastHs `-O0` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | Speedup vs MicroHs | Ratio vs C `-O2` |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `fib` | Recursive Fibonacci | `32` | **9.52 ms** / 1388 KB | 23.18 ms / 1388 KB | 1204.30 ms / 789624 KB | 9.33 ms / 1700 KB | **126.5x** | 1.02x |
| `loop` | Tail-recursive integer sum loop | `5000000` | **9.76 ms** / 1388 KB | 55.00 ms / 1388 KB | 2618.77 ms / 789544 KB | 8.43 ms / 1700 KB | **268.3x** | 1.16x |
| `adt` | Collatz + unboxed ADT `Step` + HOF `iterateUntil` | `50000` | **18.75 ms** / 1388 KB | 116.86 ms / 1388 KB | 1777.11 ms / 789620 KB | 7.21 ms / 1700 KB | **94.8x** | 2.60x |
| `lists` | 40 region-reused rounds of `[1..n]` → `map` → `filter` → `reverse` → `sum` (~216 MB total alloc) | `50000` | **35.03 ms** / 6580 KB | 114.90 ms / 6580 KB | 1072.20 ms / 789576 KB | 18.27 ms / 5284 KB | **30.6x** | 1.92x |

### Analysis

- **vs. MicroHs**: FastHs `-O2` delivers **30.6x – 268.3x** runtime speedup while cutting peak RSS by **120x – 570x** (1.35 MB – 6.4 MB vs. ~771 MB for MicroHs).
- **vs. C `-O2`**: Scalar recursion (`fib`) and tail-recursive loops (`loop`) nearly match hand-written C (1.02x – 1.16x). The `lists` pipeline is 1.92x compared to an equivalent static-arena linked list in C (mainly due to the 8-byte constructor tag per cons cell and extra `reverse` passes). `adt` is 2.60x (unboxed struct return via hidden `ptr %out` across non-inlined HOFs).
- **Region reuse**: Each `lists` round allocates ~5.4 MB across 40 rounds (~216 MB total) inside a reused 16 MB `withRegion`, keeping peak RSS at **6.4 MB**.

## 3. Compile Time (Stage0 vs. Self-Hosted)

| Target | Compiler | Compile Time | Speedup |
|---|---|---:|---|
| `bench/fasths/adt.hs` | **FastHs self-hosted (`bin/fhs -O2`)** | **360.0 ms** | **3.15x** vs stage0 / **79.1x** vs MicroHs |
| `bench/fasths/adt.hs` | FastHs stage0 (MicroHs-hosted, `-O2`) | 1134.1 ms | 25.1x vs MicroHs |
| `bench/haskell/adt.hs` | MicroHs (`mhs` + `cc -O3`) | 28467.1 ms | 1.0x |
| `src/Main.hs` (17 modules, `-S`) | **FastHs self-hosted (`bin/fhs -O1 -S`)** | **1060.3 ms** | **45.2x** vs stage0 |
| `src/Main.hs` (17 modules, `-S`) | FastHs stage0 (MicroHs-hosted, `-O1 -S`) | 47889.9 ms | 1.0x |

Compiling all 17 modules of FastHs itself (`src/Main.hs` -> 9.0 MB LLVM IR) drops from 47.9 s on MicroHs-hosted stage0 to **1.06 s** on self-hosted `bin/fhs` — a **45.2x** compile-speed speedup.

## 4. Reproducing

```sh
make bench
```

After MicroHs is removed, `bench/run.sh` automatically omits the MicroHs column and benchmarks FastHs (`-O2`/`-O0`) against C `-O2` plus self-compile timing.
