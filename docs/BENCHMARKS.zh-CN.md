[English](BENCHMARKS.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 性能基准

## Linux 复测

2026-11-29 在同一台 Intel Core i7-9750H 上测量，使用 WSL2 Linux x86-64、Ubuntu clang 18.1.3 与 GHC 9.12.4.20261102。

### 连续数组对列表程序的影响

同一份程序先生成 `[1..n]`，把各项乘三，保留偶数，反转后求和，重复 40 轮。旧版 `c5e4b3d` 为每个整数分配 24 字节的链表节点。`map` 和 `filter` 分别倒序构建再复制一次以恢复顺序，最后的 `reverse` 再复制所有保留项。十万项输入每轮需要 45 万个节点。[FastHs 基准源码](../bench/fasths/lists.hs)

数组版 `6ee7ac5` 为区间和映射结果一次预留空间，按每个整数 8 字节存放。`filter` 从一个槽开始，在容量满时扩至两倍。`reverse` 共享底层数组，`sum` 按视图的逻辑顺序遍历。在单独计数的运行中，十万项的 40 轮从 18,000,000 次区域分配降到 760 次，单轮区域占用峰值从 10,800,000 降到 2,649,024 字节。两版输出均为 `300006000000`。[列表存储与追加](LANGUAGE.zh-CN.md#列表存储与追加)

下表四种程序均以 `-O2` 构建，各预热一次，再交替顺序测九次并逐次校验结果。每格为**整进程耗时中位数（ms）/ 最大峰值 RSS（KiB）**。C 对照使用仓库原有的链表实现。[逐次测量](../bench/lists-comparison.csv) · [C 对照源码](../bench/c/lists.c)

| 每轮输入 | 原 FastHs | 数组版 FastHs | GHC | C | FastHs 提速 |
|---|---:|---:|---:|---:|---:|
| 50000 | 39.75 / 6,632 | 18.08 / 2,536 | 27.54 / 11,360 | 20.49 / 5,284 | 2.20× |
| 100000 | 102.45 / 11,880 | 33.63 / 3,816 | 74.39 / 14,416 | 41.46 / 8,740 | 3.05× |

### 标准负载（5 次，`-O2`）

以下两表均使用数组版 `6ee7ac5`，耗时取含进程启动的最快一次。报告另列 `-O0` 和各次运行的最大峰值 RSS。[标准组原始报告](../bench/results.md) · [重负载原始报告](../bench/results-heavy.md)

| 基准 | 输入 | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 32 | 7.67 | 21.16 | 8.63 | 2.76x |
| loop | 5000000 | 6.77 | 39.77 | 7.27 | 5.88x |
| adt | 50000 | 18.21 | 26.61 | 6.29 | 1.46x |
| lists | 50000 | 20.26 | 36.83 | 28.61 | 1.82x |

### 重负载（3 次，`-O2`）

| 基准 | 输入 | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 109.24 | 278.90 | 120.09 | 2.55x |
| loop | 100000000 | 106.99 | 701.09 | 108.94 | 6.55x |
| adt | 500000 | 198.96 | 240.04 | 55.31 | 1.21x |
| lists | 100000 | 30.97 | 60.86 | 36.36 | 1.97x |

标准组中，编译并链接 `adt.hs` 的单次耗时为 FastHs `-O2` 838.4 ms、GHC `-O2` 1057.7 ms、GHC `-O0` 606.4 ms。FastHs 编译自身并输出 LLVM IR（`-O1 -S`）用时 1809.7 ms。四个 FastHs `-O2` 可执行文件大小为 16,624–21,040 字节，GHC 为 1,335,752–1,337,488 字节。[移植时的测量](https://github.com/longlong921/FastHs/blob/c5e4b3d/docs/BENCHMARKS.zh-CN.md) · [MicroHs 历史报告](https://github.com/longlong921/FastHs/blob/ba31aed/docs/BENCHMARKS.zh-CN.md)

## 原生平台实测

每格为同一台 CI 主机上 **FastHs / C** 的 `-O2` 耗时（ms，标准输入规模，各运行三次取最小值）。各行使用不同硬件。Windows 使用 LLVM clang 20.1.8，两个 macOS 目标使用 Apple clang 17.0.0，Linux 使用 Ubuntu clang 18.1.3。[本次 CI 完整报告](https://github.com/longlong921/FastHs/actions/runs/46256158827)

| 主机 | fib 32 | loop 5000000 | adt 50000 | lists 50000 |
|---|---:|---:|---:|---:|
| Windows x64 · AMD | 10.70 / 10.05 | 10.26 / 9.80 | 18.53 / 8.33 | 15.94 / 23.96 |
| macOS arm64 · Apple M1 VM | 12.62 / 12.48 | 9.06 / 9.75 | 63.50 / 12.34 | 23.14 / 22.10 |
| macOS x86-64 · Core i7-8700B | 25.72 / 19.83 | 16.03 / 17.39 | 32.42 / 16.63 | 27.88 / 37.56 |
| Linux x86-64 · Xeon 6975P-C | 5.61 / 6.17 | 4.61 / 4.94 | 17.46 / 6.24 | 8.71 / 15.18 |

## 复现

在 Linux 或 macOS 仓库根目录运行以下命令。基准使用 Python 3.9+ 和 `/usr/bin/time`，GHC 为可选对照。

```sh
RUNS=5 make bench
RUNS=3 BENCH_LIST='fib:38 loop:100000000 adt:500000 lists:100000' \
  BENCH_OUT=bench/results-heavy.md make bench
```

Windows PowerShell 可直接运行同一个脚本。`BENCH_OUT` 指定报告路径，默认写入 `bench/results.md`。脚本以 Windows 工作集峰值或 POSIX 峰值 RSS 记录内存，统一换算为 KiB。每次运行都会用 C 输出核对数值。

```powershell
$env:RUNS = '5'
python bench/run.py
```
