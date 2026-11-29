# Benchmark Results

- Host: Linux x86_64, Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: 6ee7ac5
- GHC: The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102
- Repetitions: fastest whole-process wall time / largest peak RSS of 5 runs

## Runtime performance

| Benchmark | Input | FastHs -O2 (ms / KiB) | FastHs -O0 (ms / KiB) | GHC -O2 (ms / KiB) | GHC -O0 (ms / KiB) | C clang -O2 (ms / KiB) | GHC -O2 / FastHs -O2 | FastHs -O2 / C -O2 |
|---|---|---|---|---|---|---|---|---|
| fib | 32 | 7.67 / 1380 | 22.64 / 1380 | 21.16 / 5260 | 138.82 / 9636 | 8.63 / 1700 | 2.76x | 0.89x |
| loop | 5000000 | 6.77 / 1380 | 52.21 / 1380 | 39.77 / 5308 | 213.98 / 9680 | 7.27 / 1700 | 5.88x | 0.93x |
| adt | 50000 | 18.21 / 1380 | 118.26 / 1384 | 26.61 / 9432 | 330.21 / 9364 | 6.29 / 1700 | 1.46x | 2.90x |
| lists | 50000 | 20.26 / 2536 | 127.20 / 2672 | 36.83 / 11268 | 182.97 / 13392 | 28.61 / 5284 | 1.82x | 0.71x |

## Compile time

| Target | Compiler | Wall time (ms) |
|---|---|---:|
| adt.hs | FastHs -O2 | 838.4 |
| adt.hs | GHC -O2 | 1057.7 |
| adt.hs | GHC -O0 | 606.4 |
| src/Main.hs | FastHs -O1 -S | 1809.7 |
