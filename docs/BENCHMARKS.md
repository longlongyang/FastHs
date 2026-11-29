**English** | [简体中文](BENCHMARKS.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs benchmarks

## Linux rerun

The November 29, 2026 measurements used an Intel Core i7-9750H running WSL2 Linux x86-64, Ubuntu clang 18.1.3 and GHC 9.12.4.20261102.

### How contiguous arrays affected the list workload

The program builds `[1..n]`, triples each element, keeps the even values, reverses the result and sums it, for 40 rounds. At `c5e4b3d` each integer occupied a 24-byte list node. Both `map` and `filter` built their output backwards and copied it to restore order. The explicit `reverse` copied every retained element again. With 100,000 input elements this took 450,000 nodes per round. [FastHs benchmark](../bench/fasths/lists.hs)

At `6ee7ac5` the range and map each reserve one array, using eight bytes per integer. The filter starts with one slot and doubles its capacity when full. Reverse returns an array view and sum visits its elements in logical order. In a separately instrumented run, region allocations across all 40 rounds fell from 18,000,000 to 760. Peak region use per round fell from 10,800,000 to 2,649,024 bytes. Both versions printed `300006000000`. [List storage and append](LANGUAGE.md#list-storage-and-append)

All four binaries below used `-O2`. Each had one warmup followed by nine measured runs with interleaved execution order. Every output was checked. Each cell gives **median whole-process time (ms) / maximum peak RSS (KiB)**. The C benchmark uses the repository's original linked lists. [Individual samples](../bench/lists-comparison.csv) · [C benchmark](../bench/c/lists.c)

| Input per round | Previous FastHs | Array-backed FastHs | GHC | C | FastHs speedup |
|---|---:|---:|---:|---:|---:|
| 50000 | 39.75 / 6,632 | 18.08 / 2,536 | 27.54 / 11,360 | 20.49 / 5,284 | 2.20× |
| 100000 | 102.45 / 11,880 | 33.63 / 3,816 | 74.39 / 14,416 | 41.46 / 8,740 | 3.05× |

### Standard workloads (5 runs, `-O2`)

Both tables below use `6ee7ac5` and report the fastest whole-process time, including startup. The raw reports also include `-O0` results and maximum peak RSS across repeats. [Standard report](../bench/results.md) · [Heavy report](../bench/results-heavy.md)

| Benchmark | Input | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 32 | 7.67 | 21.16 | 8.63 | 2.76x |
| loop | 5000000 | 6.77 | 39.77 | 7.27 | 5.88x |
| adt | 50000 | 18.21 | 26.61 | 6.29 | 1.46x |
| lists | 50000 | 20.26 | 36.83 | 28.61 | 1.82x |

### Heavy workloads (3 runs, `-O2`)

| Benchmark | Input | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 109.24 | 278.90 | 120.09 | 2.55x |
| loop | 100000000 | 106.99 | 701.09 | 108.94 | 6.55x |
| adt | 500000 | 198.96 | 240.04 | 55.31 | 1.21x |
| lists | 100000 | 30.97 | 60.86 | 36.36 | 1.97x |

In the standard run, compiling and linking `adt.hs` once took 838.4 ms with FastHs `-O2`, 1057.7 ms with GHC `-O2` and 606.4 ms with GHC `-O0`. Emitting the compiler's own LLVM IR (`-O1 -S`) took 1809.7 ms. The four FastHs `-O2` executables ranged from 16,624 to 21,040 bytes and GHC's from 1,335,752 to 1,337,488 bytes. [Platform port measurements](https://github.com/longlong921/FastHs/blob/c5e4b3d/docs/BENCHMARKS.md) · [Historical MicroHs report](https://github.com/longlong921/FastHs/blob/ba31aed/docs/BENCHMARKS.md)

## Native platform measurements

Each cell shows **FastHs / C** in milliseconds at `-O2` on the same runner, using the standard inputs and the fastest of three runs. Each row uses different hardware. Windows used LLVM clang 20.1.8, both macOS targets used Apple clang 17.0.0 and Linux used Ubuntu clang 18.1.3. [Full CI reports](https://github.com/longlong921/FastHs/actions/runs/46256158827)

| Host | fib 32 | loop 5000000 | adt 50000 | lists 50000 |
|---|---:|---:|---:|---:|
| Windows x64 · AMD | 10.70 / 10.05 | 10.26 / 9.80 | 18.53 / 8.33 | 15.94 / 23.96 |
| macOS arm64 · Apple M1 VM | 12.62 / 12.48 | 9.06 / 9.75 | 63.50 / 12.34 | 23.14 / 22.10 |
| macOS x86-64 · Core i7-8700B | 25.72 / 19.83 | 16.03 / 17.39 | 32.42 / 16.63 | 27.88 / 37.56 |
| Linux x86-64 · Xeon 6975P-C | 5.61 / 6.17 | 4.61 / 4.94 | 17.46 / 6.24 | 8.71 / 15.18 |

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
