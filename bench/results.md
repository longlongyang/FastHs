# Benchmark Results

- CPU: Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: `f307ebe` (self-hosted compiler: `/home/longlong/FastHs/bin/fhs`)
- GHC: The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102
- Repetitions: min wall time / max RSS of 5 runs

## Runtime Performance

| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS) | GHC -O2 (ms / RSS) | GHC -O0 (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs GHC -O2 | Ratio vs C -O2 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | 9.48 ms / 1388 KB | 23.17 ms / 1388 KB | 21.13 ms / 5584 KB | 126.79 ms / 9716 KB | 9.23 ms / 1700 KB | **2.23x** | 1.03x |
| `loop` | `5000000` | 8.72 ms / 1388 KB | 51.81 ms / 1388 KB | 40.74 ms / 5696 KB | 195.11 ms / 9684 KB | 8.70 ms / 1700 KB | **4.67x** | 1.00x |
| `adt` | `50000` | 19.92 ms / 1388 KB | 125.08 ms / 1388 KB | 26.91 ms / 9724 KB | 304.69 ms / 9856 KB | 7.97 ms / 1700 KB | **1.35x** | 2.50x |
| `lists` | `50000` | 35.60 ms / 6580 KB | 112.92 ms / 6580 KB | 26.66 ms / 11420 KB | 149.68 ms / 13504 KB | 17.69 ms / 5284 KB | **0.75x** | 2.01x |

## Compile Time

| Target | Compiler | Compile Time (ms) |
|---|---|---:|
| `bench/fasths/adt.hs` | FastHs self-hosted (`bin/fhs -O2`) | 383.8 ms |
| `bench/haskell/adt.hs` | GHC (`ghc -O2`) | 640.7 ms |
| `bench/haskell/adt.hs` | GHC (`ghc -O0`) | 588.6 ms |
| `src/Main.hs` (17 modules, `-S`) | FastHs self-hosted (`bin/fhs -O1 -S`) | 1569.9 ms |
