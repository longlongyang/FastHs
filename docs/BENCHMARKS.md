**English** | [简体中文](BENCHMARKS.zh-CN.md)

> **Note**: This documentation is available in English and Chinese. **The Chinese version is authoritative; if the versions differ, the Chinese version prevails.**

# FastHs Benchmarks

## Environment

- **CPU**: Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- **C / LLVM Compiler**: Ubuntu clang version 18.1.3 (1ubuntu1)
- **Compared Systems**:
  - **FastHs `-O2` / `-O0`**: Compiled to LLVM IR and linked via `clang` with the minimal zero-allocation runtime
  - **MicroHs**: Compiled via `bin/mhs` to a native combinator binary (built with `cc -O3`)
  - **C (`clang -O2`)**: Reference C implementation of the same algorithm
  - (Note: GHC is not installed on this machine and is therefore not included.)
- **Methodology**: Every benchmark reads its input size $N$ from `stdin` to prevent constant folding. All outputs are verified byte-identical before timing. Each binary is run 3 times, recording the minimum wall-clock time and maximum RSS.

## Benchmark Descriptions

1. `fib` (`N = 32`): Naive recursive Fibonacci `fib 32`, measuring function call overhead.
2. `loop` (`N = 5000000`): Tail-recursive sum of `acc + (i \`rem\` 7) * i`, measuring scalar arithmetic and self-tail-recursion loop lowering.
3. `adt` (`M = 50000`): Maximum Collatz length for $1..M$ using a fixed-size ADT `data Step = Step Int Int` and generic higher-order function `iterateUntil :: (a -> Bool) -> (a -> a) -> a -> a`, measuring monomorphization, closure elimination, and value-semantic ADT performance.

## Runtime Performance & Memory (Stage0)

| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs MicroHs | Ratio vs C -O2 |
|---|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | 9.50 ms / 1252 KB | 58.80 ms / 1252 KB | 1222.00 ms / 789560 KB | 9.96 ms / 1700 KB | **128.6x** | 0.95x |
| `loop` | `5000000` | 8.05 ms / 1252 KB | 88.62 ms / 1252 KB | 2649.63 ms / 789620 KB | 8.38 ms / 1700 KB | **329.1x** | 0.96x |
| `adt` | `50000` | 18.79 ms / 1252 KB | 182.64 ms / 1380 KB | 1794.17 ms / 789508 KB | 7.41 ms / 1700 KB | **95.5x** | 2.54x |

## Compile Time (`adt.hs`)

| Compiler | Compile Time |
|---|---:|
| FastHs stage0 (hosted on MicroHs, `-O2`) | 589.4 ms |
| MicroHs (`bin/mhs`, uncached standard library + runtime) | 28467.5 ms |

## Analysis

- **95x–329x faster than MicroHs**: Bypassing combinator graph reduction yields two orders of magnitude speedup across recursion, tight loops, and ADT/HOF workloads.
- **>600x lower RSS**: MicroHs reserves ~789 MB for its heap runtime, while FastHs uses ~1.25 MB RSS (even smaller than the stdio-linked C binaries at ~1.70 MB).
- **Compared to C `-O2`**: `fib` (0.95x) and `loop` (0.96x) match C `-O2`; `adt` (2.54x) is slower than C because `iterateUntil` passes an aggregate `Step` parameter (not yet lowered to a tail loop) and keeps inline `quot`/`rem` zero-division guards.

To reproduce: run `./bench/run.sh` (sources in `bench/`).
