# Benchmark Results

- Host: Linux x86_64, Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: 8f39a65
- GHC: The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102
- Repetitions: fastest whole-process wall time / largest peak RSS of 3 runs

## Runtime performance

| Benchmark | Input | FastHs -O2 (ms / KiB) | FastHs -O0 (ms / KiB) | GHC -O2 (ms / KiB) | GHC -O0 (ms / KiB) | C clang -O2 (ms / KiB) | GHC -O2 / FastHs -O2 | FastHs -O2 / C -O2 |
|---|---|---|---|---|---|---|---|---|
| fib | 38 | 106.76 / 1380 | 370.95 / 1380 | 273.03 / 5376 | 2181.10 / 9500 | 115.15 / 1700 | 2.56x | 0.93x |
| loop | 100000000 | 104.31 / 1380 | 980.87 / 1380 | 682.02 / 5124 | 3825.20 / 9448 | 105.68 / 1700 | 6.54x | 0.99x |
| adt | 500000 | 196.46 / 1380 | 1437.47 / 1384 | 224.18 / 9412 | 3702.49 / 9496 | 54.91 / 1700 | 1.14x | 3.58x |
| lists | 100000 | 81.32 / 11880 | 230.82 / 11884 | 52.92 / 14384 | 302.60 / 15032 | 32.82 / 8740 | 0.65x | 2.48x |

## Compile time

| Target | Compiler | Wall time (ms) |
|---|---|---:|
| adt.hs | FastHs -O2 | 545.1 |
| adt.hs | GHC -O2 | 639.7 |
| adt.hs | GHC -O0 | 574.5 |
| src/Main.hs | FastHs -O1 -S | 1258.8 |
