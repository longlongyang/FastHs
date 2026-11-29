# Benchmark Results

- CPU: Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz
- Clang: Ubuntu clang version 18.1.3 (1ubuntu1)
- MicroHs rev: `4f7ba83a` (executable compiled via `mhs` + `cc -O3`)
- FastHs rev: `uncommitted` (compiler: `/home/longlong/FastHs/MicroHs/bin/fhs`)
- Repetitions: min wall time of 3 runs; GHC not installed on this machine

## Runtime Performance

| Benchmark | Input | FastHs -O2 (ms / RSS) | FastHs -O0 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs MicroHs | Ratio vs C -O2 |
|---|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | 9.50 ms / 1252 KB | 58.80 ms / 1252 KB | 1222.00 ms / 789560 KB | 9.96 ms / 1700 KB | **128.6x** | 0.95x |
| `loop` | `5000000` | 8.05 ms / 1252 KB | 88.62 ms / 1252 KB | 2649.63 ms / 789620 KB | 8.38 ms / 1700 KB | **329.1x** | 0.96x |
| `adt` | `50000` | 18.79 ms / 1252 KB | 182.64 ms / 1380 KB | 1794.17 ms / 789508 KB | 7.41 ms / 1700 KB | **95.5x** | 2.54x |

## Compile Time (`adt.hs`)

| Compiler | Compile Time (ms) |
|---|---:|
| FastHs (`/home/longlong/FastHs/MicroHs/bin/fhs`, -O2) | 589.4 ms |
| MicroHs (`/home/longlong/FastHs/MicroHs/bin/mhs`) | 28467.5 ms |
