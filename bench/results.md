# Benchmark Results

- Host: Linux x86_64, Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: 33c99bf
- GHC: The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102
- Repetitions: fastest whole-process wall time / largest peak RSS of 3 runs

## Runtime performance

| Benchmark | Input | FastHs -O2 (ms / KiB) | FastHs -O0 (ms / KiB) | GHC -O2 (ms / KiB) | GHC -O0 (ms / KiB) | C clang -O2 (ms / KiB) | GHC -O2 / FastHs -O2 | FastHs -O2 / C -O2 |
|---|---|---|---|---|---|---|---|---|
| fib | 32 | 7.48 / 1512 | 22.08 / 1508 | 18.80 / 5292 | 123.71 / 9420 | 8.17 / 1700 | 2.51x | 0.92x |
| loop | 5000000 | 6.98 / 1512 | 60.67 / 1508 | 37.93 / 5056 | 182.89 / 9456 | 6.81 / 1700 | 5.44x | 1.02x |
| adt | 50000 | 6.96 / 1512 | 166.45 / 1512 | 24.76 / 9552 | 302.62 / 9456 | 6.75 / 1700 | 3.56x | 1.03x |
| lists | 50000 | 8.40 / 2484 | 77.05 / 2488 | 25.67 / 11168 | 147.37 / 13176 | 16.39 / 5284 | 3.06x | 0.51x |

## Compile time

| Target | Compiler | Wall time (ms) |
|---|---|---:|
| adt.hs | FastHs -O2 | 1559.7 |
| adt.hs | GHC -O2 | 707.4 |
| adt.hs | GHC -O0 | 624.5 |
| src/Main.hs | FastHs -O1 -S | 2094.4 |
