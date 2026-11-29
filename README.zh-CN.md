[English](README.md) | **简体中文**

> **声明**：本文档提供中英双语版本，**以中文版为准**；若英文与中文表述存在差异，以中文版为准。

# FastHs

**FastHs** 是一个**严格求值、无通用堆分配（无 `malloc`/无追踪 GC）**的 Haskell 方言原生编译器，生成 LLVM IR 并链接极简零分配 C 运行库以产出高性能本机可执行文件。

## 核心特性

- **严格求值（Call-by-Value）**：实参、`let`/`where` 绑定与 `case` 审查表达式均严格求值；`&&`/`||` 在双参直接调用时短路。
- **编译期闭包消除与单态化**：局部 lambda 与可静态特化的高阶函数在编译期将捕获变量展平为普通参数，不产生堆上闭包对象；非法逃逸（闭包存入数据、无限特化）直接编译报错。
- **显式存储与栈帧安全检查（MIR + MirCheck）**：引入带类型与存储类（`reg`/`slot`/`param_val`/`param_ref`）的结构化 MIR，并在 `-O0` 与 `-O2` 下均强制执行静态校验（类型、只读参数、确定性初始化、控制流完备、无聚合别名、栈帧容量上限、引用不逃逸）。
- **零通用堆分配与无追踪 GC**：生成程序及其运行库不依赖 `malloc`/`free`/`mmap` 或任何追踪式 GC。

## 编译管线

```mermaid
flowchart LR
    Src["FastHs 源码 (.hs)"] --> Frontend["解析与类型检查"]
    Frontend --> Core["Core + 单态化 + 闭包消除"]
    Core --> MIR["MIR + 标量尾递归循环化"]
    MIR --> Check["MirCheck 静态安全校验"]
    Check --> LLVM["LLVM 18 IR (.ll)"]
    LLVM --> Native["clang + 零分配运行库 -> 本机程序"]
```

## 当前状态

- **Stage0（基于 MicroHs 引导）**：已跑通端到端编译与 29 项自动化测试（归档于 `stage0/` 与 git tag `stage0-microhs`）。
- **Stage1（自举进行中）**：正在扩展方言 v0.2（显式 Region 递归数据、字符串、列表、文件与进程 IO）并编写自举编译器以移除对 MicroHs 的依赖。

## 基准性能摘要（Stage0）

测试环境：Intel Core i7-9750H，Clang 18.1.3，取 3 次运行最小墙钟时间与最大常驻内存（RSS）。详见 [性能基准](docs/BENCHMARKS.zh-CN.md)。

| 基准测试 | 输入规模 | FastHs -O2 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | 相对 MicroHs 加速比 |
|---|---:|---:|---:|---:|---:|
| `fib`（朴素递归） | `32` | 9.50 ms / 1252 KB | 1222.00 ms / 789560 KB | 9.96 ms / 1700 KB | **128.6x** |
| `loop`（标量尾递归累加） | `5000000` | 8.05 ms / 1252 KB | 2649.63 ms / 789620 KB | 8.38 ms / 1700 KB | **329.1x** |
| `adt`（Collatz + ADT + 泛型高阶函数） | `50000` | 18.79 ms / 1252 KB | 1794.17 ms / 789508 KB | 7.41 ms / 1700 KB | **95.5x** |

## 快速开始（Stage0）

当前快照保留于 `stage0/`，在已有 MicroHs 检出目录内覆盖 `stage0/` 文件后执行：

```sh
make bin/mhs && make -f Makefile.fasths bin/fhs
FASTHS_DIR=$PWD bin/fhs -O2 fasttests/ok/lambda.hs -o /tmp/lam && echo 5 | /tmp/lam
make -f Makefile.fasths fasttest
```

## 文档导航

- [性能基准（中文）](docs/BENCHMARKS.zh-CN.md) | [Benchmarks (English)](docs/BENCHMARKS.md)

## 许可证

本项目采用 [Apache License 2.0](LICENSE)，参见 [NOTICE](NOTICE)。
