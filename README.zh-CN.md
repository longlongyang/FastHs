[English](README.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs

**FastHs** 是一门**严格求值、无通用堆分配（no-`malloc`）、无追踪 GC（no-GC）**的 Haskell 方言及其**完全自举（self-hosted）**原生编译器。它将源代码经由带类型与存储信息的中间表示（MIR）编译为 LLVM IR，并通过 `clang` 生成原生可执行文件。

FastHs 支持类型推导、代数数据类型（ADT）、模式匹配、泛型、可静态特化的高阶函数与捕获局部变量的 lambda。所有闭包都在编译期消除，动态对象由显式 LIFO 静态池区域（`withRegion`）管理，在 `-O0` 下也会执行完整的静态安全检查（MirCheck R1–R10）。

用 `class` 声明单参数类型类，用 `instance` 为具体类型实现方法。编译器只为从 `main` 可达的方法生成特化代码。[类型类示例](docs/LANGUAGE.zh-CN.md#单参数类型类)

`data` 和 `newtype` 可以用 `deriving (Eq, Ord, Show)` 自动生成结构比较和显示实例。枚举类型还可以派生 `Enum` 和 `Bounded`，直接使用 `[Red..Blue]` 这样的区间。[自动派生实例](docs/LANGUAGE.zh-CN.md#自动派生实例)

`Float` 和 `Double` 分别支持 IEEE 754 单精度和双精度运算。像 `printFloat (1.25e-2 * 2)` 这样的表达式会按目标精度编译成原生浮点指令。[浮点数与数值推导](docs/LANGUAGE.zh-CN.md#浮点数与数值推导)

## 快速开始

仅需 `clang`（18+）、`gzip` 与 POSIX `make`（**不依赖 GHC，也不再依赖 MicroHs**）：

```sh
git clone https://github.com/longlong921/FastHs.git
cd FastHs
make                  # 从 bootstrap/fhs.ll.gz 构建 bin/fhs0，再自举编译 bin/fhs
make bootstrap-check  # 验证 stage2 与 stage3 的 LLVM IR 逐字节一致（不动点）
make test             # 运行完整测试套件
```

### Hello World 示例

创建 `hello.hs`：

```haskell
module Hello where

fib :: Int -> Int
fib 0 = 0
fib 1 = 1
fib n = fib (n - 1) + fib (n - 2)

main :: IO ()
main = withRegion (1024 * 1024) $ do
  putStrLn (strAppend "fib 20 = " (showInt (fib 20)))
```

编译并运行：

```sh
FASTHS_DIR=$PWD bin/fhs -O2 hello.hs -o hello
./hello
```

## 文档导航

| 文档 | 中文（权威版） | English |
|---|---|---|
| 项目总览 | [README.zh-CN.md](README.zh-CN.md) | [README.md](README.md) |
| 语言规范（方言 v0.2） | [docs/LANGUAGE.zh-CN.md](docs/LANGUAGE.zh-CN.md) | [docs/LANGUAGE.md](docs/LANGUAGE.md) |
| 编译器与运行时设计 | [docs/DESIGN.zh-CN.md](docs/DESIGN.zh-CN.md) | [docs/DESIGN.md](docs/DESIGN.md) |
| 自举流程与不动点 | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) |
| 性能基准测试 | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) |

## 性能对比摘要

测试环境：Intel Core i7-9750H @ 2.60GHz、Ubuntu clang 18.1.3、GHC 9.12.4（Nix 安装）、Linux x86-64（详见 [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md)）。

### 运行速度（标准负载）

| 基准 | 输入 | FastHs `-O2` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | 相对 GHC `-O2` | 相对 MicroHs | 相对 C `-O2` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | **9.48 ms** / 1388 KB | 21.13 ms / 5584 KB | 1204.30 ms / 789624 KB | 9.23 ms / 1700 KB | **2.23x** | **127.0x** | 1.03x |
| `loop` | `5000000` | **8.72 ms** / 1388 KB | 40.74 ms / 5696 KB | 2618.77 ms / 789544 KB | 8.70 ms / 1700 KB | **4.67x** | **300.3x** | 1.00x |
| `adt` | `50000` | **19.92 ms** / 1388 KB | 26.91 ms / 9724 KB | 1777.11 ms / 789620 KB | 7.97 ms / 1700 KB | **1.35x** | **89.2x** | 2.50x |
| `lists` | `50000` | 35.60 ms / **6580 KB** | **26.66 ms** / 11420 KB | 1072.20 ms / 789576 KB | 17.69 ms / 5284 KB | **0.75x** | **30.1x** | 2.01x |

> 重负载稳态对比（排除启动开销）：`fib 38` **2.23x**、`loop 100000000` **5.98x**、`adt 500000` **1.20x**、`lists 100000` **0.69x**（相对 GHC 9.12 `-O2`）；产物体积 **27–31 KB** vs GHC **1.3 MB**。

### 编译速度

| 目标 | 编译器 | 编译耗时 |
|---|---|---:|
| `bench/fasths/adt.hs` | FastHs 自举版（`bin/fhs -O2`） | **383.8 ms** |
| `bench/haskell/adt.hs` | GHC 9.12.4（`ghc -O2`） | 640.7 ms |
| `bench/fasths/adt.hs` | FastHs stage0（MicroHs 宿主，`-O2`） | 1134.1 ms |
| `bench/haskell/adt.hs` | MicroHs（`mhs` + `cc -O3`） | 28467.1 ms |
| `src/Main.hs`（17 模块，`-S`） | FastHs 自举版（`bin/fhs -O1 -S`） | **1060.3 ms** |
| `src/Main.hs`（17 模块，`-S`） | FastHs stage0（MicroHs 宿主，`-O1 -S`） | 47889.9 ms |

## 项目状态与无分配保证

- FastHs **编译自身的所有模块**（`src/Main.hs` 和 `src/Fhs/*.hs`），stage2 与 stage3 输出的 LLVM IR 逐字节一致。stage0 的历史快照保留在 Git 标签 `stage0-microhs`。
- **无通用堆分配 / 无追踪 GC**：`tests/run.sh` 通过 `nm` 校验生成的原生二进制与 `rt/fastrt.c` 不包含 `malloc`/`calloc`/`realloc`/`free`/`mmap`/`sbrk`/stdio/GC 符号；自举编译器 `bin/fhs` 自身同样仅依赖原始 POSIX 系统调用。
- **测试套件**（`make test`）覆盖 MirCheck 自检、`-O0` 和 `-O2` 下的程序执行、编译期诊断、运行时陷阱、无分配符号校验，以及 LLVM IR 中实际生成的方法。

## 已知限制

- 记录语法（record）、列表推导式与无限列表区间会在编译期报错。
- 局部 `let`/`where` 绑定保持单态（不支持局部多态，需提升到顶层）；递归局部绑定仅限函数。
- 多分支深度模式匹配生成的 `$fail` 连接点回退调用不会被转换为尾调用循环，深度递归时建议在运行环境设置 `ulimit -s unlimited`（`Makefile` 已自动处理）。
- 编译器自身构建默认保留 4 GiB 静态虚拟 `.bss` 池（按需缺页，自编译实测峰值 RSS 约 1.22 GiB），并在池大小 ≥ 2 GiB 时自动传递 `-mcmodel=medium -no-pie`。
- 当前仅面向 Linux x86-64 + `clang` 工具链。

## 许可证与致谢

采用 Apache-2.0 许可证，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。FastHs 最初的 stage0 原型基于 [augustss/MicroHs](https://github.com/augustss/MicroHs) 开发，特此致谢。
