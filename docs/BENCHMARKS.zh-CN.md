[English](BENCHMARKS.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 性能基准

## Linux 复测

测试日期为 2026-11-29。机器为 Intel Core i7-9750H，运行 WSL2 Linux x86-64、Ubuntu clang 18.1.3 和 GHC 9.12.4.20261102。两个版本的测试均校验了 FastHs、GHC 与 C 输出一致。

移植前，使用 `ba31aed` 和当时的计时脚本重跑了基线。标准组运行 5 次，`fib`、`loop`、`adt`、`lists` 的 FastHs `-O2` 最快耗时分别为 8.96、8.17、19.63、36.12 ms。重负载组运行 3 次，分别为 109.14、100.74、198.41、93.56 ms。下表为移植完成后在同一台机器上用跨平台计时脚本测得的数据。两套脚本计入的启动开销有所不同。

### 标准负载（5 次，`-O2`）

| 基准 | 输入 | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 32 | 7.54 | 19.46 | 8.10 | 2.58x |
| loop | 5000000 | 6.45 | 38.45 | 6.96 | 5.96x |
| adt | 50000 | 17.53 | 23.77 | 5.93 | 1.36x |
| lists | 50000 | 33.24 | 24.19 | 16.04 | 0.73x |

### 重负载（3 次，`-O2`）

| 基准 | 输入 | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 106.76 | 273.03 | 115.15 | 2.56x |
| loop | 100000000 | 104.31 | 682.02 | 105.68 | 6.54x |
| adt | 500000 | 196.46 | 224.18 | 54.91 | 1.14x |
| lists | 100000 | 81.32 | 52.92 | 32.82 | 0.65x |

耗时取最快一次，峰值 RSS 取各次的最大值。两组都计入进程启动时间。`GHC / FastHs` 大于 1 表示 FastHs 用时更短。重负载的列表程序使用 FastHs 时比 GHC 多用 28.40 ms，峰值 RSS 分别为 11,880 和 14,384 KiB。[标准组原始报告](../bench/results.md) · [重负载原始报告](../bench/results-heavy.md)

标准组中，编译并链接 `adt.hs` 的单次耗时为 FastHs `-O2` 541.7 ms、GHC `-O2` 633.8 ms、GHC `-O0` 573.3 ms。FastHs 编译自身并输出 LLVM IR（`-O1 -S`）用时 1239.7 ms。四项 FastHs `-O2` 可执行文件为 16,616–16,808 字节，GHC 为 1,335,752–1,337,488 字节。MicroHs 的数据可在[历史报告](https://github.com/longlong921/FastHs/blob/ba31aed/docs/BENCHMARKS.zh-CN.md)查阅。

## 原生平台实测

每个单元格为同一台 CI 主机上 **FastHs / C** 的 `-O2` 耗时（ms，标准输入规模，各运行 3 次取最小值）。各行使用不同硬件。Windows 使用 LLVM clang 20.1.8，两个 macOS 目标使用 Apple clang 17.0.0，Linux 使用 Ubuntu clang 18.1.3。[本次 CI 的完整报告](https://github.com/longlong921/FastHs/actions/runs/46252693027)

| 主机 | fib 32 | loop 5000000 | adt 50000 | lists 50000 |
|---|---:|---:|---:|---:|
| Windows x64 · AMD | 7.42 / 6.94 | 6.86 / 6.58 | 14.81 / 6.41 | 21.98 / 14.44 |
| macOS arm64 · Apple M1 VM | 15.30 / 16.04 | 10.46 / 11.67 | 55.77 / 12.32 | 37.55 / 20.74 |
| macOS x86-64 · Core i7-8700B | 14.18 / 13.96 | 11.53 / 12.24 | 22.65 / 11.46 | 40.43 / 20.30 |
| Linux x86-64 · EPYC 7763 | 7.76 / 8.28 | 7.31 / 7.91 | 17.37 / 6.53 | 26.88 / 19.50 |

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
