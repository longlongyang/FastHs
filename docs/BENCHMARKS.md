**English** | [简体中文](BENCHMARKS.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Benchmarks

## 1. Environment & Methodology

- **CPU**: Intel(R) Core(TM) i7-9750H @ 2.60GHz (6 cores / 12 threads)
- **OS / Arch**: Linux x86-64
- **C / LLVM Toolchain**: Ubuntu clang version 18.1.3
- **Compared Implementations**:
  - **Self-hosted FastHs** (`bin/fhs` at `-O2` and `-O0`)
  - **GHC 9.12.4** (installed via Nix `nixpkgs#ghc`: `The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102`, default native code generator, `-O2` and `-O0`)
  - **MicroHs** (measured prior to deletion, rev `4f06537c`, native executable via `mhs` + `cc -O3`)
  - **Reference C** (`clang -O2`)
- **Methodology**: 5 runs for the standard suite (3 runs for the heavy steady-state suite and historical MicroHs measurements), reporting min wall time (`date +%s%N` / `perf_counter`) and max peak RSS (`/usr/bin/time -f %M`, KB); outputs cross-checked via `diff -u` / exact match across all implementations. See [bench/run.sh](../bench/run.sh).

## 2. Standard Workload Performance (FastHs vs. GHC vs. MicroHs vs. C)

| Benchmark | Description | Input | FastHs `-O2` (ms / RSS) | FastHs `-O0` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | GHC 9.12 `-O0` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | vs. GHC `-O2` | vs. MicroHs | vs. C `-O2` |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | Recursive Fibonacci | `32` | **9.48 ms** / 1388 KB | 23.17 ms / 1388 KB | 21.13 ms / 5584 KB | 126.79 ms / 9716 KB | 1204.30 ms / 789624 KB | 9.23 ms / 1700 KB | **2.23x** | **127.0x** | 1.03x |
| `loop` | Tail-recursive integer sum loop | `5000000` | **8.72 ms** / 1388 KB | 51.81 ms / 1388 KB | 40.74 ms / 5696 KB | 195.11 ms / 9684 KB | 2618.77 ms / 789544 KB | 8.70 ms / 1700 KB | **4.67x** | **300.3x** | 1.00x |
| `adt` | Collatz + unboxed ADT `Step` + HOF `iterateUntil` | `50000` | **19.92 ms** / 1388 KB | 125.08 ms / 1388 KB | 26.91 ms / 9724 KB | 304.69 ms / 9856 KB | 1777.11 ms / 789620 KB | 7.97 ms / 1700 KB | **1.35x** | **89.2x** | 2.50x |
| `lists` | 40 region-reused rounds of `[1..n]` → `map` → `filter` → `reverse` → `sum` (~216 MB) | `50000` | 35.60 ms / **6580 KB** | 112.92 ms / 6580 KB | **26.66 ms** / 11420 KB | 149.68 ms / 13504 KB | 1072.20 ms / 789576 KB | 17.69 ms / 5284 KB | **0.75x** | **30.1x** | 2.01x |

## 3. Heavy Steady-State Comparison (Eliminating Startup Overhead: FastHs `-O2` vs. GHC 9.12 `-O2` vs. C `-O2`)

To factor out GHC RTS startup overhead (~4–5 ms), below are larger inputs running in the 50–700 ms range (min of 3 runs):

| Benchmark | Input | FastHs `-O2` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | C `clang -O2` (ms / RSS) | vs. GHC `-O2` | vs. C `-O2` |
|---|---:|---:|---:|---:|---:|---:|
| `fib` | `38` | **119.09 ms** / 1388 KB | 265.28 ms / 5652 KB | 113.12 ms / 1700 KB | **2.23x** | 1.05x |
| `loop` | `100000000` | **114.13 ms** / 1388 KB | 682.10 ms / 5552 KB | 105.50 ms / 1700 KB | **5.98x** | 1.08x |
| `adt` | `500000` | **192.79 ms** / 1388 KB | 232.00 ms / 9756 KB | 53.90 ms / 1700 KB | **1.20x** | 3.58x |
| `lists` | `100000` | 77.58 ms / **11828 KB** | **53.21 ms** / 14596 KB | 32.04 ms / 8740 KB | **0.69x** | 2.42x |

### Analysis

- **vs. GHC 9.12.4 `-O2`**:
  - On `fib`, `loop`, and `adt`, FastHs `-O2` outperforms GHC `-O2` even in heavy steady-state runs by **2.23x, 5.98x, and 1.20x** respectively while using **4.0x – 7.0x less RSS** (1.35 MB vs. 5.5–9.5 MB). Key contributors are LLVM backend optimizations (e.g., strength-reducing `rem 7` to multiply-shift vs. hardware `idiv` in GHC's default NCG), compact native calling conventions, zero RTS/GC heap-check overhead, static closure elimination, and stack-allocated unboxed ADTs.
  - On `lists`, GHC `-O2` wins by ~1.34x–1.46x via `foldr/build` list fusion eliminating intermediate lists (FastHs strictly materializes `[1..n]`, `map`, `filter`, and `reverse` in the region with an 8-byte tag per node); FastHs still uses **19% – 42% less RSS** with zero GC pauses.
  - At `-O0`, FastHs `-O0` is faster than GHC `-O0` across all 4 benchmarks (**1.33x – 5.47x**).
- **vs. MicroHs**: FastHs `-O2` achieves **30.1x – 300.3x** speedup and **120x – 570x** lower peak RSS.
- **vs. C `-O2`**: Scalar recursion (`fib`) and tail-recursive loops (`loop`) nearly match hand-written C (1.00x – 1.08x).

## 4. Compile Time & Binary Size

| Target | Compiler | Compile Time | Binary Size (`-O2`) |
|---|---|---:|---:|
| `bench/fasths/adt.hs` | **FastHs self-hosted (`bin/fhs -O2`)** | **383.8 ms** | **27 KB** |
| `bench/haskell/adt.hs` | GHC 9.12.4 (`ghc -O2`) | 640.7 ms | 1.3 MB |
| `bench/haskell/adt.hs` | GHC 9.12.4 (`ghc -O0`) | 588.6 ms | — |
| `bench/fasths/adt.hs` | FastHs stage0 (MicroHs-hosted, `-O2`) | 1134.1 ms | — |
| `bench/haskell/adt.hs` | MicroHs (`mhs` + `cc -O3`) | 28467.1 ms | — |
| `bench/c/adt.c` | C (`clang -O2`) | — | 16 KB |
| `src/Main.hs` (17 modules, `-S`) | **FastHs self-hosted (`bin/fhs -O1 -S`)** | **1060.3 ms** | 762 KB (`bin/fhs`) |
| `src/Main.hs` (17 modules, `-S`) | FastHs stage0 (MicroHs-hosted, `-O1 -S`) | 47889.9 ms | — |

> FastHs `-O2` emits **27–31 KB** executables (~**45x smaller** than GHC `-O2`'s **1.3 MB** and close to C `-O2`'s **16 KB**) and compiles `adt.hs` **1.67x faster** than `ghc -O2`.

## 5. Reproducing

```sh
make bench
```

`bench/run.sh` automatically detects `ghc` on `PATH` (and optional `MicroHs`), benchmarks FastHs (`-O2`/`-O0`), GHC (`-O2`/`-O0`), and C (`-O2`), and writes [bench/results.md](../bench/results.md).
