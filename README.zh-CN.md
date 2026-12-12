[English](README.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs

[中文官网](https://typed.cn/fasths/) · [从零手写 LLM](https://typed.cn/fasths/llm.html) · [Qwen 后训练](https://typed.cn/fasths/qwen.html)

**FastHs** 是一门**严格求值、无通用堆分配（no-`malloc`）、无追踪 GC（no-GC）**的 Haskell 方言及其**完全自举（self-hosted）**原生编译器。它将源代码经由带类型与存储信息的中间表示（MIR）编译为 LLVM IR，并通过 `clang` 生成原生可执行文件。

FastHs 支持类型推导、代数数据类型（ADT）、模式匹配、泛型、可静态特化的高阶函数与捕获局部变量的 lambda。所有闭包都在编译期消除，动态对象由显式 LIFO 区域（`withRegion`）管理，在 `-O0` 下也会执行完整的静态安全检查（MirCheck R1–R11）。

用 `class` 与 `instance` 声明单参数与多参数类型类，支持函数依赖（`| a -> b`）、类型等式约束（`a ~ b`）、高阶类型（HKT）与 Kind 推导/检查、灵活上下文与灵活实例、Rank-2 CPS `newtype`、内置 CPP 预处理（`-D`）、以及完整的 `Semigroup`/`Monoid`/`Functor`/`Applicative`/`Alternative`/`Monad`/`MonadFail`/`MonadPlus`/`Foldable`/`Traversable` 层次。现已可直接编译真实上游 Hackage 库 `dlist-1.0`、`filepath-1.4.2.2`、`transformers-0.6.1.1` 与 `parsec-3.1.18.0`。[类型类与高阶类型](docs/LANGUAGE.zh-CN.md#类型类高阶类型与-monad)

`data` 和 `newtype` 可以用 `deriving (Eq, Ord, Show, Read, Enum, Bounded)` 自动派生结构化实例。所有 `newtype` 均为统一的标称类型且运行时零开销。[自动派生实例](docs/LANGUAGE.zh-CN.md#自动派生实例)

`Float` 和 `Double` 分别支持 IEEE 754 单精度和双精度运算，提供完整的 `Num`/`Real`/`Integral`/`Fractional`/`RealFrac` 以及零 `libm` 依赖的纯 IEEE-754 `Floating` 数学函数。`lib/` 下不仅提供完整 31/31 Haskell 2010 标准库，还直接**开箱即用内置了日常开发常用库**（核心库共 **123 个模块**，全部零 `malloc`、零 GC、跨 Linux/macOS/Windows 原生运行，可在 `fhsi` 中 Tab 自动补全）：

- **容器、算法与 Monad Transformers**：`Data.Map`、`Data.Set`、`Data.IntMap`、`Data.Sequence`、`Data.DList`、`Data.Heap`（左偏优先队列与堆排序）、`Data.Graph`（BFS/DFS/拓扑排序/Kosaraju SCC/Dijkstra）、`Data.Trie`（前缀树与最长前缀匹配）、`System.FilePath`、`Control.Monad.Trans.{Class,Reader,State,Writer,Except,Maybe}`
- **解析、文本与格式化**：`Text.Parsec`（零分配 Rank-2 CPS 组合子）、`Text.Regex`、`Text.Pretty`（Wadler-Leijen 排版组合子）、`Data.CSV`、`Data.TOML`（TOML v1.0 解析与序列化）
- **JSON、压缩与编解码**：`Data.Aeson` / `Data.JSON`（完整 RFC 8259 与 `ToJSON`/`FromJSON`）、`Codec.Compression.Zlib`（纯 FastHs RFC 1951 Deflate/Inflate 含动态 Huffman、RFC 1950 Zlib 与 RFC 1952 Gzip）、`Data.Digest.CRC32`（CRC-32 IEEE / CRC-32C / Adler-32）、`Data.UUID`（RFC 9562 v4/v5/v7）、`Data.Base64`、`Data.Hex`
- **密码学与哈希（NIST/RFC 标准测试向量验证）**：`Crypto.Hash.{SHA256,SHA512,MD5}`、`Crypto.MAC.HMAC`、`Crypto.KDF.PBKDF2`、`Crypto.Cipher.{AES,ChaCha20}`（含 ChaCha20-Poly1305 AEAD）、`Crypto.Random`（POSIX `/dev/urandom` / Windows CNG `BCryptGenRandom`）
- **网络、日历与工具**：`Network.URI`、`Network.Socket`（原生 POSIX / WinSock2 TCP）、`Network.HTTP`（HTTP/1.1 客户端与服务端）、`System.Time`（POSIX `clock_gettime` / Windows QPC）、`Data.Time.Calendar`（O(1) 公历算法与 ISO-8601/RFC 3339）、`System.Console.GetOpt`。[浮点数与数值层次](docs/LANGUAGE.zh-CN.md#浮点数与数值推导)

## 多线程与通道

[`Control.Concurrent`](docs/CONCURRENCY.zh-CN.md) 通过可复用的原生线程池提供 `parGenerate`、`parMap`、`parPair`、`parFoldMap` 和有界 `withChannel`。任务可以借用只读输入，调用返回前全部结束。编译器检查回调及其调用的函数，拒绝共享写入、捕获 `Ref`、区域分配和 FFI。运行 `python3 bench/parallel.py` 可测量多核加速比与通道吞吐量。

在 x86-64 上，默认 `-O2` 会为并行循环按 CPU 能力选择指令集。可使用 `-march=native` 或固定 x86-64 目标编译。对 `Int` 求和时，`sum (parMap w f xs)` 可以直接归约，省去映射结果数组。

在支持的平台上，运行时默认分散绑定辅助线程，通道等待使用 UMWAIT，窃取任务时尝试 TSX RTM。运行 `FASTHS_HW=off ./app` 可切回系统调度、软件等待、CAS 和基础版 SIMD。也可以分别设置 `FASTHS_AFFINITY=off`、`FASTHS_WAIT=off` 或 `FASTHS_STEAL=off`，仅关闭其中一项。各平台限制见[运行时选项](docs/CONCURRENCY.zh-CN.md)。

## GPU 并行与原生语言模型

Linux 和 WSL2 可选用 [KUDA](docs/KUDA.zh-CN.md)。`make kuda-examples` 构建静态库和两个示例。编译器会为使用 `withKUDA` 的程序自动链接库。默认使用首张可见且计算能力达到 7.0 的 NVIDIA 显卡，缺少兼容驱动或设备时使用 CPU。原有 `Control.Concurrent` 仍在 CPU 上执行。

| 模块 | 入门 |
|---|---|
| `Control.KUDA` | [张量、设备选择、CPU/GPU 实测](docs/KUDA.zh-CN.md) |
| `AI.LLM` | [用 FastHs 从零训练一个字符级 Transformer](docs/LLM_FROM_SCRATCH.zh-CN.md) |
| `AI.Qwen` | [在 6 GB 显卡上对 Qwen3.5-2B 做 LoRA 后训练](docs/QWEN_LORA.zh-CN.md) |

```sh
make kuda-examples
build/tiny
make test-kuda
# 有兼容显卡时
make test-kuda-gpu
python3 bench/kuda.py
```

三个扩展模块共用外部 KUDA 驱动层。它管理原生句柄、CPU 模拟缓冲区和显存，会使用 C 分配器与 libm。核心运行时的零堆分配保证只覆盖 FastHs 管理的对象。Qwen 示例需要另外下载权重且要求 CUDA。

## 快速开始

| 平台 | 构建工具 |
|---|---|
| Linux x86-64 | Clang 18+、GNU Make、gzip |
| macOS（Apple Silicon 或 Intel） | Xcode 命令行工具（`xcode-select --install`）、Make、gzip |
| Windows x64 | 目标为 `x86_64-pc-windows-msvc` 的 LLVM `clang.exe`、Visual Studio C++ 生成工具和 Windows SDK |

测试与性能基准使用 Python 3.9 或更新版本。在仓库根目录执行相应命令。

**Linux 和 macOS**

```sh
git clone https://github.com/longlongyang/FastHs.git
cd FastHs
make bootstrap-check test
```

**Windows PowerShell（原生免 MSYS2，零配置自动发现工具链）**

```powershell
git clone https://github.com/longlongyang/FastHs.git
cd FastHs
.\bootstrap\build.ps1 -Check -Test
```

`bootstrap\build.ps1` 会自动发现 LLVM `clang.exe` 与 Visual Studio / Windows SDK（无需手动打开 Developer Command Prompt，也无需安装 MSYS2），并预编译 `rt/fastrt.o` 复用以加速后续所有编译。`bin/fhs.exe` 与 `bin/fhsi.exe` 也会自动定位安装目录与标准库，并在使用 `Network.Socket` / `Crypto.Random` 时自动链接 `ws2_32` / `bcrypt`。只构建编译器时执行 `make` 或 `.\bootstrap\build.ps1`。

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

Windows PowerShell（无需手动设置 `FASTHS_DIR`）

```powershell
.\bin\fhs.exe -O2 hello.hs -o hello
.\hello.exe
```

### 交互式 Shell（`fhsi`）

`make` / `bootstrap\build.ps1` 会同时构建完全自举的交互式环境 `bin/fhsi`（类似 `ghci`），**在 Linux、macOS 与原生 Windows 终端（PowerShell / Windows Terminal / cmd.exe / ConPTY，零 MSYS2）下均提供一致的原生交互体验**：支持 **Tab 自动补全**（命令、模块、文件路径、当前会话绑定与内置函数）、**上下方向键持久化历史**（`~/.fhsi_history` / `%USERPROFILE%\.fhsi_history`）、**`Ctrl+R` 增量反向历史搜索**、UTF-8/CJK 双宽字符编辑、表达式求值与 `it` 绑定、`let` 遮蔽与多行 `:{ ... :}`、`data`/`class`/`instance`/`import`、`:load`/`:reload`、`:type`、`:kind`、`:info`、`:browse`、`:set` 以及单次求值 `-e`：

```sh
./bin/fhsi
# fhsi> 1 + 2
# 3
# fhsi> :t map
# map :: (a -> b) -> [a] -> [b]
# fhsi> :k Monad
# Monad :: (* -> *) -> Constraint
# fhsi> :load bench/fasths/fib.hs
# fhsi[Fib]> fib 20
# 6765

./bin/fhsi -e "sum [1..100 :: Int]"
```

### 内置代码格式化工具（`fhsfmt`）

`make` 同时构建原生自举格式化工具 `bin/fhsfmt`（类似 `cargo fmt`），零 `malloc`、零 GC、完整保留注释与布局语义，支持一键格式化整个项目、CI 检查（`--check`）、差异预览（`--diff`）、标准输入管道（`-`）及 `.fhsfmtignore`：

```sh
./bin/fhsfmt              # 一键递归格式化当前项目下所有 .hs 文件（也可执行 make fmt）
./bin/fhsfmt --check      # CI 格式检查，若有未格式化文件则返回非零（make fmt-check）
./bin/fhsfmt --diff src/  # 预览变更 diff，不修改文件
./bin/fhsfmt - < Foo.hs   # 从 stdin 读取并输出格式化结果（适合编辑器集成）
```

### 语言服务器（`fhsls` — VS Code & Serena）

`make` 同时构建原生自举 LSP 3.17 语言服务器 `bin/fhsls`（基于内置 `Data.Aeson` 与 `Fmt.Format`，亚秒级索引全仓代码，只读请求采用每请求独立 LIFO 区域管理内存），直接支持 **VS Code 导航**与 **Serena LLM 语义索引/搜索**：

- **核心能力**：层级 `documentSymbol`（完整函数体/类型体 range）、跨项目 `workspace/symbol`、`definition`（本地 `where`/跨模块/`import`/限定名 `M.foo`/内置标准库 `lib/`）、作用域感知的跨文件 `references`、`hover`（签名 + 模块来源 + 注释）、`completion`、`formatting`、`rename` 及实时诊断。
- **VS Code 插件**：见 [editors/vscode/README.md](editors/vscode/README.md)。
- **Serena 接入**：见 [editors/serena/README.md](editors/serena/README.md) 与 [editors/serena/fasths_language_server.py](editors/serena/fasths_language_server.py)。

## 文档导航

| 文档 | 中文（权威版） | English |
|---|---|---|
| 项目总览 | [README.zh-CN.md](README.zh-CN.md) | [README.md](README.md) |
| 语言规范（方言 v0.2） | [docs/LANGUAGE.zh-CN.md](docs/LANGUAGE.zh-CN.md) | [docs/LANGUAGE.md](docs/LANGUAGE.md) |
| 编译器与运行时设计 | [docs/DESIGN.zh-CN.md](docs/DESIGN.zh-CN.md) | [docs/DESIGN.md](docs/DESIGN.md) |
| 多线程与通道 | [docs/CONCURRENCY.zh-CN.md](docs/CONCURRENCY.zh-CN.md) | [docs/CONCURRENCY.md](docs/CONCURRENCY.md) |
| 自举流程与不动点 | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) |
| 性能基准测试 | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) |

## 性能实测

2026-12-11 在 Intel Core i7-13700 上实测最新优化版（线性 `let` 列表管道融合、`reverse`/区间/高阶融合、小值类型 ADT 尾调用循环、内部 `fastcc` + 小结构体寄存器返回、直接原语化与 `rt/fastrt.o` 复用）。下表为 Linux x86-64（WSL2 Ubuntu 24.04，clang 18.1.3，GHC 9.4.7）重负载 5 次运行最快整进程耗时 / 峰值 RSS（全部 `-O2`）：

| 基准 | 输入 | FastHs `-O2` (ms / KiB) | GHC `-O2` (ms / KiB) | C `-O2` (ms / KiB) | GHC / FastHs | FastHs / C |
|---|---:|---:|---:|---:|---:|---:|
| fib | 38 | **61.83** / 1,444 | 161.40 / 6,116 | 75.05 / 1,508 | **2.61x** | **0.82x** |
| loop | 100000000 | **53.72** / 1,448 | 211.33 / 6,280 | 59.56 / 1,512 | **3.93x** | **0.90x** |
| adt | 500000 | **50.12** / 1,448 | 151.50 / 10,344 | 49.90 / 1,512 | **3.02x** | **1.00x** |
| lists | 100000 | **1.43** / 1,452 | 31.53 / 15,304 | 22.81 / 8,552 | **22.10x** | **0.06x** |

- 在原生 Windows x64（i7-13700，LLVM clang 23.1.7 `-O2`）上，四项核心基准全部达到或超越 C（`fib 41` 0.95x、`loop 500M` 0.91x、`adt 500k` 1.00x、`lists 200k` **0.31x** 即比 C 快 3.26x），单文件编译降至 **201–239 ms**（比优化前快约 **4x**），生成 PE 可执行文件仅 **12.8–13.8 KB**；在 4000 万元素多阶段 `let` 列表管道上实现 **0 堆分配**、纯计算 **19.04x 提速**。[完整双平台对比与历史测量](docs/BENCHMARKS.zh-CN.md) · [列表存储与追加](docs/LANGUAGE.zh-CN.md#列表存储与追加)

## 项目状态与无分配保证

- FastHs **编译自身的所有模块**（`src/Main.hs` 和 `src/Fhs/*.hs`），stage2 与 stage3 在 Linux/macOS/Windows 上输出的 LLVM IR 逐字节完全一致。stage0 的历史快照保留在 Git 标签 `stage0-microhs`。
- 所有 FastHs 动态对象均由定容区域池管理。测试分别检查 ELF、Mach-O 和 PE 的外部符号，并校验整数程序已剔除浮点运行时函数。[运行时设计](docs/DESIGN.zh-CN.md)
- **正确性保障与测试套件**（Linux x86-64 上实测 245 项检查，`make test` / `.\bootstrap\build.ps1 -Test`）涵盖：`MirCheck` 16/16 负例自检（完整覆盖规则 R1–R11）、`-O0` 与 `-O2` 差分位级等价测试（含 IEEE-754 非结合性与严格求值除零异常保留）、LLVM IR 优化回归守卫（验证零分配融合与直接 `sdiv`/`srem`/`fastcc`）、确定性随机属性测试（`props_verify.hs`）、与 Python `zlib`/`gzip` 的双向动态 Huffman 互通校验、Windows ConPTY / POSIX PTY 交互式终端测试、编译期诊断、运行时陷阱与无分配符号审计。

## 已知限制

- 无限列表区间与 `foreign`/`default` 声明会在编译期报错（与严格求值、有限区域语义保持一致）；为兼容上游库源码，`~p` 模式按严格模式解析。
- 局部 `let`/`where` 绑定保持单态（不支持局部多态，需提升到顶层）；递归局部绑定仅限函数。
- 传入 `-Wall` 可开启编译期模式完备性与冗余分支警告。
- 深层嵌套模式匹配的回退调用会消耗原生栈。Linux 的构建与测试会提高栈限制，macOS 和 Windows 链接的可执行文件预留 256 MiB 主线程栈。

## 许可证与致谢

采用 Apache-2.0 许可证，详见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。FastHs 最初的 stage0 原型基于 [augustss/MicroHs](https://github.com/augustss/MicroHs) 开发，特此致谢。
