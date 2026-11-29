[English](BENCHMARKS.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 性能基准测试

## 1. 测试环境与方法

- **CPU**：Intel(R) Core(TM) i7-9750H @ 2.60GHz（6 核 12 线程）
- **操作系统 / 架构**：Linux x86-64
- **C / LLVM 工具链**：Ubuntu clang version 18.1.3
- **对比对象**：
  - **FastHs 自举版**（`bin/fhs`，`-O2` 与 `-O0`）
  - **MicroHs**（删除前实测，rev `4f06537c`，经 `mhs` + `cc -O3` 编译为原生可执行文件）
  - **C 参考实现**（`clang -O2`）
  - **GHC**：本测试机未安装 GHC，因此未列出 GHC 数据。
- **测量方法**：每项运行 3 次取最小墙钟耗时（`date +%s%N`）与最大峰值常驻内存（`/usr/bin/time -f %M`，KB），并 `diff -u` 校验全部实现输出完全一致。脚本见 [bench/run.sh](../bench/run.sh)。

## 2. 运行性能对比

| 基准 | 说明 | 输入 | FastHs `-O2` (ms / RSS) | FastHs `-O0` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | 相对 MicroHs 加速 | 相对 C `-O2` |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| `fib` | 递归斐波那契 | `32` | **9.52 ms** / 1388 KB | 23.18 ms / 1388 KB | 1204.30 ms / 789624 KB | 9.33 ms / 1700 KB | **126.5x** | 1.02x |
| `loop` | 尾递归整数累加循环 | `5000000` | **9.76 ms** / 1388 KB | 55.00 ms / 1388 KB | 2618.77 ms / 789544 KB | 8.43 ms / 1700 KB | **268.3x** | 1.16x |
| `adt` | Collatz + 非装箱 ADT `Step` + 高阶函数 `iterateUntil` | `50000` | **18.75 ms** / 1388 KB | 116.86 ms / 1388 KB | 1777.11 ms / 789620 KB | 7.21 ms / 1700 KB | **94.8x** | 2.60x |
| `lists` | 40 轮区域复用 `[1..n]` → `map` → `filter` → `reverse` → `sum`（累计分配 ~216 MB） | `50000` | **35.03 ms** / 6580 KB | 114.90 ms / 6580 KB | 1072.20 ms / 789576 KB | 18.27 ms / 5284 KB | **30.6x** | 1.92x |

### 结果分析

- **相比 MicroHs**：FastHs `-O2` 在 4 项基准上取得 **30.6x – 268.3x** 运行加速，同时峰值 RSS 降低 **120x – 570x**（1.35 MB – 6.4 MB vs MicroHs 约 771 MB）。
- **相比 C `-O2`**：纯标量递归（`fib`）与尾递归循环（`loop`）与手写 C 几乎持平（1.02x – 1.16x）；列表流水线（`lists`）对比同等算法与静态 arena 的手写 C 链表为 1.92x（主要源于单向链表节点包含 8 字节构造子 tag 与多趟 `reverse`）；`adt` 为 2.60x（主要源于非装箱结构体跨函数按指针 `sret` 传回）。
- **区域复用验证**：`lists` 每轮分配约 5.4 MB，连续执行 40 轮共约 216 MB，在 16 MB 嵌套 `withRegion` 内反复 O(1) 回收，进程峰值 RSS 稳定在 **6.4 MB**。

## 3. 编译速度对比（含自举对比）

| 编译目标 | 编译器 | 编译耗时 | 相对加速 |
|---|---|---:|---:|
| `bench/fasths/adt.hs` | **FastHs 自举版（`bin/fhs -O2`）** | **360.0 ms** | 相对 stage0 **3.15x** / 相对 MicroHs **79.1x** |
| `bench/fasths/adt.hs` | FastHs stage0（MicroHs 宿主，`-O2`） | 1134.1 ms | 相对 MicroHs 25.1x |
| `bench/haskell/adt.hs` | MicroHs（`mhs` + `cc -O3`） | 28467.1 ms | 1.0x |
| `src/Main.hs`（17 模块，`-S`） | **FastHs 自举版（`bin/fhs -O1 -S`）** | **1060.3 ms** | 相对 stage0 **45.2x** |
| `src/Main.hs`（17 模块，`-S`） | FastHs stage0（MicroHs 宿主，`-O1 -S`） | 47889.9 ms | 1.0x |

自举脱离 MicroHs 组合子图归约运行时后，FastHs 编译自身 17 个模块（生成 9.0 MB LLVM IR）仅需 **1.06 秒**，较 MicroHs 宿主的 stage0（47.9 秒）提速 **45.2 倍**。

## 4. 复现基准

```sh
make bench
```

仓库删除 MicroHs 后，`bench/run.sh` 会自动跳过 MicroHs 列并运行 FastHs `-O2`/`-O0` 与 C `-O2` 对比及自编译计时。
