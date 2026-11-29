**English** | [简体中文](BENCHMARKS.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs benchmarks

## Linux rerun

Measurements were taken on November 29, 2026 on an Intel Core i7-9750H running WSL2 Linux x86-64, Ubuntu clang 18.1.3 and GHC 9.12.4.20261102. Both revisions were checked for output agreement between FastHs, GHC and C.

Before the port, the benchmark script at `ba31aed` measured FastHs `-O2` at 8.96, 8.17, 19.63 and 36.12 ms for `fib`, `loop`, `adt` and `lists` respectively (fastest of five standard runs). The corresponding heavy times were 109.14, 100.74, 198.41 and 93.56 ms (fastest of three). The following tables use the portable timer at `8f39a65` on the same machine. The timing wrappers have different startup costs.

### Standard workloads (5 runs, `-O2`)

| Benchmark | Input | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 32 | 7.54 | 19.46 | 8.10 | 2.58x |
| loop | 5000000 | 6.45 | 38.45 | 6.96 | 5.96x |
| adt | 50000 | 17.53 | 23.77 | 5.93 | 1.36x |
| lists | 50000 | 33.24 | 24.19 | 16.04 | 0.73x |

### Heavy workloads (3 runs, `-O2`)

| Benchmark | Input | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 106.76 | 273.03 | 115.15 | 2.56x |
| loop | 100000000 | 104.31 | 682.02 | 105.68 | 6.54x |
| adt | 500000 | 196.46 | 224.18 | 54.91 | 1.14x |
| lists | 100000 | 81.32 | 52.92 | 32.82 | 0.65x |

Each result reports minimum whole-process wall time and maximum peak RSS across repeats. Both workload sizes include startup. A GHC / FastHs ratio above one means FastHs finished sooner. On the heavy list workload FastHs took 28.40 ms longer and used 11,880 KiB peak RSS against GHC’s 14,384 KiB. [Standard report](../bench/results.md) · [Heavy report](../bench/results-heavy.md)

In the standard run a single compilation and link of `adt.hs` took 541.7 ms with FastHs `-O2`, 633.8 ms with GHC `-O2` and 573.3 ms with GHC `-O0`. Emitting the compiler's own LLVM IR (`-O1 -S`) took 1239.7 ms. The four FastHs `-O2` executables ranged from 16,616 to 16,808 bytes and GHC's from 1,335,752 to 1,337,488 bytes. Older MicroHs measurements remain in the [historical report](https://github.com/longlong921/FastHs/blob/ba31aed/docs/BENCHMARKS.md).

## Native platform measurements

Each cell shows **FastHs / C** in milliseconds at `-O2` on the same runner, using the standard inputs and the fastest of three runs. Each row uses different hardware. Windows used LLVM clang 20.1.8, both macOS targets used Apple clang 17.0.0 and Linux used Ubuntu clang 18.1.3. [Full CI reports](https://github.com/longlong921/FastHs/actions/runs/46252693027)

| Host | fib 32 | loop 5000000 | adt 50000 | lists 50000 |
|---|---:|---:|---:|---:|
| Windows x64 · AMD | 7.42 / 6.94 | 6.86 / 6.58 | 14.81 / 6.41 | 21.98 / 14.44 |
| macOS arm64 · Apple M1 VM | 15.30 / 16.04 | 10.46 / 11.67 | 55.77 / 12.32 | 37.55 / 20.74 |
| macOS x86-64 · Core i7-8700B | 14.18 / 13.96 | 11.53 / 12.24 | 22.65 / 11.46 | 40.43 / 20.30 |
| Linux x86-64 · EPYC 7763 | 7.76 / 8.28 | 7.31 / 7.91 | 17.37 / 6.53 | 26.88 / 19.50 |

## Reproducing the results

On Linux or macOS, run these commands from the checkout. The benchmark requires Python 3.9+ and `/usr/bin/time`. GHC is an optional comparison.

```sh
RUNS=5 make bench
RUNS=3 BENCH_LIST='fib:38 loop:100000000 adt:500000 lists:100000' \
  BENCH_OUT=bench/results-heavy.md make bench
```

The same runner works from Windows PowerShell. `BENCH_OUT` selects the report path and defaults to `bench/results.md`. Memory is the maximum working set on Windows or peak RSS on POSIX, expressed in KiB. Every measured execution is checked against the numeric C output.

```powershell
$env:RUNS = '5'
python bench/run.py
```
