[English](BENCHMARKS.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 性能基准测试

## 1. 测试环境与方法

- **CPU**：Intel(R) Core(TM) i7-9750H @ 2.60GHz（6 核 12 线程）
- **操作系统 / 架构**：Linux x86-64
- **C / LLVM 工具链**：Ubuntu clang version 18.1.3
- **对比对象**：
  - **FastHs 自举版**（`bin/fhs`，`-O2` 与 `-O0`）
  - **GHC 9.12.4**（通过 Nix `nixpkgs#ghc` 安装：`The Glorious Glasgow Haskell Compilation System, version 9.12.4.20261102`，默认原生代码生成器，`-O2` 与 `-O0`）
  - **MicroHs**（删除前实测，rev `4f06537c`，经 `mhs` + `cc -O3` 编译为原生可执行文件）
  - **C 参考实现**（`clang -O2`）
- **测量方法**：标准组每项运行 5 次（重负载稳态组与 MicroHs 历史组运行 3 次），取最小墙钟耗时（`date +%s%N` / `perf_counter`）与最大峰值常驻内存（`/usr/bin/time -f %M`，KB），并经 `diff -u` / 精确比对确认所有实现输出完全一致。脚本见 [bench/run.sh](../bench/run.sh)。

## 2. 标准负载运行性能对比（FastHs vs GHC vs MicroHs vs C）

| 基准 | 说明 | 输入 | FastHs `-O2` (ms / RSS) | FastHs `-O0` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | GHC 9.12 `-O0` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | 相对 GHC `-O2` | 相对 MicroHs | 相对 C `-O2` |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | 递归斐波那契 | `32` | **9.48 ms** / 1388 KB | 23.17 ms / 1388 KB | 21.13 ms / 5584 KB | 126.79 ms / 9716 KB | 1204.30 ms / 789624 KB | 9.23 ms / 1700 KB | **2.23x** | **127.0x** | 1.03x |
| `loop` | 尾递归整数累加循环 | `5000000` | **8.72 ms** / 1388 KB | 51.81 ms / 1388 KB | 40.74 ms / 5696 KB | 195.11 ms / 9684 KB | 2618.77 ms / 789544 KB | 8.70 ms / 1700 KB | **4.67x** | **300.3x** | 1.00x |
| `adt` | Collatz + 非装箱 ADT `Step` + 高阶函数 `iterateUntil` | `50000` | **19.92 ms** / 1388 KB | 125.08 ms / 1388 KB | 26.91 ms / 9724 KB | 304.69 ms / 9856 KB | 1777.11 ms / 789620 KB | 7.97 ms / 1700 KB | **1.35x** | **89.2x** | 2.50x |
| `lists` | 40 轮区域复用 `[1..n]` → `map` → `filter` → `reverse` → `sum`（~216 MB） | `50000` | 35.60 ms / **6580 KB** | 112.92 ms / 6580 KB | **26.66 ms** / 11420 KB | 149.68 ms / 13504 KB | 1072.20 ms / 789576 KB | 17.69 ms / 5284 KB | **0.75x** | **30.1x** | 2.01x |

## 3. 重负载稳态对比（排除进程启动开销：FastHs `-O2` vs GHC 9.12 `-O2` vs C `-O2`）

为排除 GHC RTS 启动开销（约 4–5 ms），下面给出更大输入规模下的稳态运行时间（约 50–700 ms 量级，3 次取最小值）：

| 基准 | 输入 | FastHs `-O2` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | C `clang -O2` (ms / RSS) | 相对 GHC `-O2` | 相对 C `-O2` |
|---|---:|---:|---:|---:|---:|---:|
| `fib` | `38` | **119.09 ms** / 1388 KB | 265.28 ms / 5652 KB | 113.12 ms / 1700 KB | **2.23x** | 1.05x |
| `loop` | `100000000` | **114.13 ms** / 1388 KB | 682.10 ms / 5552 KB | 105.50 ms / 1700 KB | **5.98x** | 1.08x |
| `adt` | `500000` | **192.79 ms** / 1388 KB | 232.00 ms / 9756 KB | 53.90 ms / 1700 KB | **1.20x** | 3.58x |
| `lists` | `100000` | 77.58 ms / **11828 KB** | **53.21 ms** / 14596 KB | 32.04 ms / 8740 KB | **0.69x** | 2.42x |

### 结果分析

- **相比 GHC 9.12.4 `-O2`**：
  - 在 `fib`、`loop` 与 `adt` 上，即使在重负载稳态下 FastHs `-O2` 也分别领先 GHC `-O2` **2.23x、5.98x 与 1.20x**，且峰值 RSS 低 **4.0x – 7.0x**（1.35 MB vs 5.5–9.5 MB）。主要原因在于 FastHs 依托 LLVM 后端（如将 `rem 7` 强度削减为乘法移位指令、更紧凑的原生调用约定与零 RTS/GC 堆检查开销）以及完全静态化的闭包与栈上非装箱 ADT。
  - 在 `lists` 上，GHC `-O2` 凭借 `foldr/build` 列表融合消除了多趟中间链表，速度领先 FastHs 约 1.34x–1.46x（FastHs 严格物化了 `[1..n]`、`map`、`filter`、`reverse` 四趟链表且每个节点含 8 字节 tag）；但在内存占用上 FastHs 仍比 GHC 低 **19% – 42%** 且全程零 GC 停顿。
  - 在关闭优化（`-O0`）时，FastHs `-O0` 在全部 4 项基准上均快于 GHC `-O0`（**1.33x – 5.47x**）。
- **相比 MicroHs**：FastHs `-O2` 取得 **30.1x – 300.3x** 加速，峰值 RSS 降低 **120x – 570x**。
- **相比 C `-O2`**：标量递归（`fib`）与尾递归循环（`loop`）与手写 C 基本持平（1.00x – 1.08x）。

## 4. 编译速度与产物体积对比

| 编译目标 | 编译器 | 编译耗时 | 可执行文件体积（`-O2`） |
|---|---|---:|---:|
| `bench/fasths/adt.hs` | **FastHs 自举版（`bin/fhs -O2`）** | **383.8 ms** | **27 KB** |
| `bench/haskell/adt.hs` | GHC 9.12.4（`ghc -O2`） | 640.7 ms | 1.3 MB |
| `bench/haskell/adt.hs` | GHC 9.12.4（`ghc -O0`） | 588.6 ms | — |
| `bench/fasths/adt.hs` | FastHs stage0（MicroHs 宿主，`-O2`） | 1134.1 ms | — |
| `bench/haskell/adt.hs` | MicroHs（`mhs` + `cc -O3`） | 28467.1 ms | — |
| `bench/c/adt.c` | C（`clang -O2`） | — | 16 KB |
| `src/Main.hs`（17 模块，`-S`） | **FastHs 自举版（`bin/fhs -O1 -S`）** | **1060.3 ms** | 762 KB（`bin/fhs`） |
| `src/Main.hs`（17 模块，`-S`） | FastHs stage0（MicroHs 宿主，`-O1 -S`） | 47889.9 ms | — |

> FastHs `-O2` 生成的 4 个基准二进制体积为 **27–31 KB**（对比 GHC `-O2` 的 **1.3 MB** 约小 **45 倍**，接近 C `-O2` 的 **16 KB**），且单文件编译比 `ghc -O2` 快 **1.67x**。

## 5. 复现基准

```sh
make bench
```

`bench/run.sh` 会自动检测当前 `PATH` 中的 `ghc`（以及可选的 `MicroHs`），对比 FastHs `-O2`/`-O0`、GHC `-O2`/`-O0` 与 C `-O2` 并生成 [bench/results.md](../bench/results.md)。
