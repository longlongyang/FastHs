[English](README.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs

**FastHs** 是一门**严格求值、无通用堆分配（no-`malloc`）、无追踪 GC（no-GC）**的 Haskell 方言及其**完全自举（self-hosted）**原生编译器。它将源代码经由带类型与存储信息的中间表示（MIR）编译为 LLVM IR，并通过 `clang` 生成原生可执行文件。

FastHs 支持类型推导、代数数据类型（ADT）、模式匹配、泛型、可静态特化的高阶函数与捕获局部变量的 lambda。所有闭包都在编译期消除，动态对象由显式 LIFO 区域（`withRegion`）管理，在 `-O0` 下也会执行完整的静态安全检查（MirCheck R1–R10）。

用 `class` 声明单参数类型类，用 `instance` 为具体类型实现方法。编译器只为从 `main` 可达的方法生成特化代码。[类型类示例](docs/LANGUAGE.zh-CN.md#单参数类型类)

`data` 和 `newtype` 可以用 `deriving (Eq, Ord, Show)` 自动生成结构比较和显示实例。枚举类型还可以派生 `Enum` 和 `Bounded`，直接使用 `[Red..Blue]` 这样的区间。[自动派生实例](docs/LANGUAGE.zh-CN.md#自动派生实例)

`Float` 和 `Double` 分别支持 IEEE 754 单精度和双精度运算。像 `printFloat (1.25e-2 * 2)` 这样的表达式会按目标精度编译成原生浮点指令。[浮点数与数值推导](docs/LANGUAGE.zh-CN.md#浮点数与数值推导)

## 快速开始

| 平台 | 构建工具 |
|---|---|
| Linux x86-64 | Clang 18+、GNU Make、gzip |
| macOS（Apple Silicon 或 Intel） | Xcode 命令行工具（`xcode-select --install`）、Make、gzip |
| Windows x64 | 目标为 `x86_64-pc-windows-msvc` 的 LLVM `clang.exe`、Visual Studio C++ 生成工具和 Windows SDK |

测试与性能基准使用 Python 3.9 或更新版本。在仓库根目录执行相应命令。

**Linux 和 macOS**

```sh
git clone https://github.com/longlong921/FastHs.git
cd FastHs
make bootstrap-check test
```

**Windows PowerShell**

```powershell
git clone https://github.com/longlong921/FastHs.git
cd FastHs
.\bootstrap\build.ps1 -Check -Test
```

只构建编译器时执行 `make` 或 `.\bootstrap\build.ps1`。若 `clang` 未在 `PATH` 中，可将 `CLANG` 设为其可执行文件的路径。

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

Windows PowerShell

```powershell
$env:FASTHS_DIR = $PWD.Path
.\bin\fhs.exe -O2 hello.hs -o hello
.\hello.exe
```

## 文档导航

| 文档 | 中文（权威版） | English |
|---|---|---|
| 项目总览 | [README.zh-CN.md](README.zh-CN.md) | [README.md](README.md) |
| 语言规范（方言 v0.2） | [docs/LANGUAGE.zh-CN.md](docs/LANGUAGE.zh-CN.md) | [docs/LANGUAGE.md](docs/LANGUAGE.md) |
| 编译器与运行时设计 | [docs/DESIGN.zh-CN.md](docs/DESIGN.zh-CN.md) | [docs/DESIGN.md](docs/DESIGN.md) |
| 自举流程与不动点 | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) |
| 性能基准测试 | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) |

## 性能实测

2026-11-29 在 Linux x86-64（WSL2，Core i7-9750H）上测试了 `6ee7ac5`。下表为重负载的整进程耗时，三种编译器均使用 `-O2`，每项运行三次取最快值。

| 基准 | 输入 | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 109.24 | 278.90 | 120.09 | 2.55x |
| loop | 100000000 | 106.99 | 701.09 | 108.94 | 6.55x |
| adt | 500000 | 198.96 | 240.04 | 55.31 | 1.21x |
| lists | 100000 | 30.97 | 60.86 | 36.36 | 1.97x |

单独用同一份列表程序对照改动前后，十万项、40 轮的中位耗时从 102.45 ms 降至 33.63 ms（同机交替运行九次，提速 3.05 倍），峰值 RSS 从 11,880 降至 3,816 KiB。有限区间、`map` 和 `filter` 直接构建连续数组，数组上的 `reverse` 只创建反向视图。[逐次测量与四个平台的结果](docs/BENCHMARKS.zh-CN.md) · [列表存储与追加](docs/LANGUAGE.zh-CN.md#列表存储与追加)

## 项目状态与无分配保证

- FastHs **编译自身的所有模块**（`src/Main.hs` 和 `src/Fhs/*.hs`），stage2 与 stage3 输出的 LLVM IR 逐字节一致。stage0 的历史快照保留在 Git 标签 `stage0-microhs`。
- 所有 FastHs 动态对象均由定容区域池管理。测试分别检查 ELF、Mach-O 和 PE 的外部符号，并校验整数程序已剔除浮点运行时函数。[运行时设计](docs/DESIGN.zh-CN.md)
- **测试套件**（`make test`）覆盖 MirCheck 自检、`-O0` 和 `-O2` 下的程序执行、编译期诊断、运行时陷阱、无分配符号校验，以及 LLVM IR 中实际生成的方法。

## 已知限制

- 记录语法（record）、列表推导式与无限列表区间会在编译期报错。
- 局部 `let`/`where` 绑定保持单态（不支持局部多态，需提升到顶层）；递归局部绑定仅限函数。
- 深层嵌套模式匹配的回退调用会消耗原生栈。Linux 的构建与测试会提高栈限制，macOS 和 Windows 链接的可执行文件预留 256 MiB 主线程栈。

## 许可证与致谢

采用 Apache-2.0 许可证，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。FastHs 最初的 stage0 原型基于 [augustss/MicroHs](https://github.com/augustss/MicroHs) 开发，特此致谢。
