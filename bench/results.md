# Benchmark Results

- CPU: Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- FastHs rev: `580cbdb` (self-hosted compiler: `/home/longlong/FastHs/bin/fhs`)
- MicroHs rev: `4f06537c` (executable compiled via `mhs` + `cc -O3`)
- Repetitions: min wall time of 3 runs; GHC not installed on this machine

## Runtime Performance

| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs MicroHs | Ratio vs C -O2 |
|---|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | 9.52 ms / 1388 KB | 23.18 ms / 1388 KB | 1204.30 ms / 789624 KB | 9.33 ms / 1700 KB | **126.5x** | 1.02x |
| `loop` | `5000000` | 9.76 ms / 1388 KB | 55.00 ms / 1388 KB | 2618.77 ms / 789544 KB | 8.43 ms / 1700 KB | **268.3x** | 1.16x |
| `adt` | `50000` | 18.75 ms / 1388 KB | 116.86 ms / 1388 KB | 1777.11 ms / 789620 KB | 7.21 ms / 1700 KB | **94.8x** | 2.60x |
| `lists` | `50000` | 35.03 ms / 6580 KB | 114.90 ms / 6580 KB | 1072.20 ms / 789576 KB | 18.27 ms / 5284 KB | **30.6x** | 1.92x |

## Compile Time

| Target | Compiler | Compile Time (ms) |
|---|---|---:|
| `bench/fasths/adt.hs` | FastHs self-hosted (`bin/fhs -O2`) | 360.0 ms |
| `bench/fasths/adt.hs` | FastHs stage0 (MicroHs-hosted, `-O2`) | 1134.1 ms |
| `bench/haskell/adt.hs` | MicroHs (`mhs` + `cc -O3`) | 28467.1 ms |
| `src/Main.hs` (17 modules, `-S`) | FastHs self-hosted (`bin/fhs -O1 -S`) | 1060.3 ms |
| `src/Main.hs` (17 modules, `-S`) | FastHs stage0 (MicroHs-hosted, `-O1 -S`) | 47889.9 ms |
