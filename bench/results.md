# Benchmark Results

- Host: Linux x86_64, Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: 8f39a65
- GHC: The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102
- Repetitions: fastest whole-process wall time / largest peak RSS of 5 runs

## Runtime performance

| Benchmark | Input | FastHs -O2 (ms / KiB) | FastHs -O0 (ms / KiB) | GHC -O2 (ms / KiB) | GHC -O0 (ms / KiB) | C clang -O2 (ms / KiB) | GHC -O2 / FastHs -O2 | FastHs -O2 / C -O2 |
|---|---|---|---|---|---|---|---|---|
| fib | 32 | 7.54 / 1380 | 22.88 / 1380 | 19.46 / 5332 | 134.69 / 9604 | 8.10 / 1700 | 2.58x | 0.93x |
| loop | 5000000 | 6.45 / 1380 | 51.28 / 1380 | 38.45 / 5308 | 192.62 / 9504 | 6.96 / 1700 | 5.96x | 0.93x |
| adt | 50000 | 17.53 / 1380 | 117.03 / 1384 | 23.77 / 9312 | 292.53 / 9448 | 5.93 / 1700 | 1.36x | 2.96x |
| lists | 50000 | 33.24 / 6632 | 114.81 / 6636 | 24.19 / 11360 | 134.71 / 13424 | 16.04 / 5284 | 0.73x | 2.07x |

## Compile time

| Target | Compiler | Wall time (ms) |
|---|---|---:|
| adt.hs | FastHs -O2 | 541.7 |
| adt.hs | GHC -O2 | 633.8 |
| adt.hs | GHC -O0 | 573.3 |
| src/Main.hs | FastHs -O1 -S | 1239.7 |
