[English](CONCURRENCY.md) | **简体中文**

# 有作用域的并发

`Control.Concurrent` 支持多核计算和单生产者、单消费者通信。主线程在 `withRegion` 中准备输入和结果空间，所有任务完成后才返回。程序可以借用父区域中的数据，无需给每个任务复制一份输入。

## 并行计算

```haskell
module Main where

import Control.Concurrent

main :: IO ()
main = withRegion (1024 * 1024) $ do
  let xs = parMap 4 (\x -> x * x) [1..1000]
      total = parFoldMap 4 1024 100000 (+) 0 (\i -> i * i)
      (a, b) = parPair (\_ -> sum xs) (\_ -> last xs)
  printInt a
  printInt b
  printInt total
```

| 接口 | 语义 |
|---|---|
| `parGenerate workers n f` | 依次存放 `f 0` 到 `f (n - 1)` 的结果。各下标恰好计算一次。非正长度返回空列表。 |
| `parMap workers f xs` | 保持原顺序。正向和反向连续数组可直接借用。链表先在调用方打包一次。 |
| `parPair left right` | 各执行一次 `left ()` 和 `right ()`，结果类型可以不同。显式传函数可避免严格求值提前计算两个参数。 |
| `parFoldMap workers grain n combine z f` | 将下标区间 `[0,n)` 按 `grain` 个元素一组，各组从 `z` 开始左折叠，再按组的原顺序从 `z` 左折叠。只存每组的部分结果。 |

`workers` 为 1 至 64，包含调用线程。实际参与数最多为元素数或组数。只有一个参与者时直接执行。粒度 `grain` 必须为正。为使结果与顺序折叠相同，`combine` 应满足结合律，`z` 应为单位元。浮点加法不满足结合律，固定粒度可固定分组，改变粒度可能改变舍入。

## 有界消息通道

```haskell
module Main where

import Control.Concurrent

main :: IO ()
main = withRegion 4096 $ do
  value <- withChannel
    (\send -> do
      _ <- send 42
      return ())
    (\receive -> do
      item <- receive
      return (maybe 0 id item))
  printInt value
```

`withChannel :: ((Int -> IO Bool) -> IO ()) -> (IO (Maybe Int) -> IO a) -> IO a`

- 一个辅助线程生产，调用线程消费。FIFO 环形缓冲区有 1024 个 `Int` 槽，所有 64 位取值均可传输。队满时发送端等待，队空时接收端等待。
- 生产者返回后，接收端先读完已有消息，此后每次读取均返回 `Nothing`。消费者提前返回会关闭读端，发送端观察到关闭后返回 `False`。成功发送仅表示消息入队。
- 两端都要返回，调用方才能继续。循环生产者应在 `send` 返回 `False` 时停止。没有异步取消、任意 `forkIO` 或 STM。两个回调中的 `IO` 仅支持通道操作和必要的顺序控制。
- [通道测试](../tests/ok/channel.hs) 展示了如何处理提前关闭、多次 EOF 和反复使用。阻塞时先短暂自旋，在支持的主机上尝试有时限的硬件等待，随后让出 CPU，再短暂休眠。消息延迟会受调度影响。

## 编译期边界和执行模型

1. 特化器把回调提升为以输入元素或下标及捕获值为参数的普通函数。`FParallel` 经 `RParallel` 降低到 LLVM 的分块循环。每块通过一次 C 回调进入，标量循环直接调用静态特化的 `fastcc` 函数。
2. MirCheck R11 在 `-O0` 和 `-O2` 下沿调用图检查所有可达的辅助函数。允许借用只读字符串、列表和代数数据。禁止捕获直接或嵌套的 `Ref`，禁止原地写入、原始内存操作、FFI、普通 I/O、区域分配及嵌套并行。结果必须与区域无关，可用数值、布尔值、这些类型的元组或值类型 ADT。先在调用方完成分配和 I/O，再把输入交给回调。
3. 需要结果数组时，调用方在当前区域中一次分配，以栈上的记录传递捕获值。各线程先各自领取一块，其余块支持工作窃取。每块只写自己的区间。调度器使用互斥量发布任务并等待所有辅助线程完成，然后才允许调用方读取结果或回收区域。相同线程池可用于后续作用域，进程正常退出前会回收辅助线程。
4. 读写游标各有唯一使用者。每个槽位带有独立的原子状态，生产者用 release 发布数据，消费者用 acquire 确认后读取。反向交接保证读完才能重用。观察到生产者关闭后，消费者再次检查当前槽位，避免 EOF 超过最后一条消息。双方汇合后才清理提前关闭时遗留的消息。
5. 只有包含并行调用的可执行文件会链接 `rt/parallel.o`，缺失时回退到 `rt/parallel.c`。FastHs 不为每个任务调用通用堆分配器。系统线程库会管理线程栈和内部资源，辅助线程的栈预留为 16 MiB。深递归仍可能耗尽原生栈。运行时陷阱导致进程退出，多个工作线程同时失败时仅报告首个错误。外部 C 代码必须遵守 FastHs 运行时的单一调用方约定，禁止多个外部线程并发重入。

## SIMD、循环融合与 CPU 选择

```haskell
energy :: Int -> [Int] -> Int
energy workers xs = sum (parMap workers (\x -> x*x + 3) xs)
```

在 `withRegion` 中调用 `energy`。若输入已连续存储，编译器生成的启动函数从同一个列表视图取得长度与方向。调度器只分配这个范围内互不重叠的区间，所以循环可直接读输入，各线程用私有整数累加，既省去映射结果数组，也省去该输入的逐元素下标检查。回调内自行编写的下标访问仍检查边界。链表需要在调用方打包一次。如果别处还要读取映射结果，就保留原来的数组。

特化器可以融合直接对 `parMap` 或 `parGenerate` 结果求和的 `Int` 表达式，也支持只使用一次、随后直接求和的局部绑定。若输入恰好是 `Int` 区间 `[lo..hi]`，还可省去输入数组。整数加法按模 2^64 运算。浮点求和保留原有顺序。`-O2` 下，当输入、捕获值和结果同为 `Int`、`Float` 或 `Double`，且回调只有受支持的直线算术操作时，编译器显式生成 LLVM 向量指令。每块只读完整的向量，余下元素执行标量代码。复杂回调保留标量实现，LLVM 仍可继续优化。无需开启 fast-math。

对于连续下标，编译器逐条检查运算并推导多项式次数上界。常量与捕获值为零次，下标为一次，加减取最大值，乘法将次数相加。出现分支、位运算、无法识别的操作或次数超过二次时，放弃这个优化。满足条件时，使用有限差分公式 `n*p(0) + C(n,2)*Δp(0) + C(n,3)*Δ²p(0)`。先约分，再按无符号整数模运算相乘，避免溢出后除法产生错误。调用方先检查线程数，然后在常数时间内求值，无需启动线程池。编译器不会根据数组内容猜测多项式。

| 选项 | 行为 |
|---|---|
| x86-64 默认 `-O2` | 为并行循环生成基础版、AVX2 和 AVX-512 版本。缓存 CPUID 与 XCR0 检查结果，每次启动任务时选择一次。 |
| `-march=native` | 让 Clang 针对构建机 CPU 编译。生成的程序只能在兼容的处理器上运行。 |
| `-march=x86-64`、`-march=x86-64-v3`、`-march=x86-64-v4` | 固定目标架构。使用 `-S` 时，最终调用 Clang 也应传入相同的参数。 |
| `FASTHS_SIMD=baseline` 或 `avx2` | 为默认的运行时选择设置上限，便于对照。不能越过硬件能力，也不能降低固定架构程序对 CPU 的要求。 |
| `FASTHS_AFFINITY=spread`（默认）、`compact` 或 `off` | Linux 和单处理器组 Windows 尽量在允许的 CPU 范围内分散或紧凑绑定辅助线程。调用线程保持原有策略。关闭、平台不支持或绑定失败时交给系统调度。 |
| `FASTHS_WAIT=umwait`（默认）或 `off` | x86-64 主机报告支持 WAITPKG 时启用有时限的硬件等待。设置监视地址后和每次唤醒后都重查槽位。关闭或不支持时采用自旋、让出 CPU 和休眠。 |
| `FASTHS_STEAL=rtm`（默认）或 `off` | CPU 支持 TSX RTM 且未声明事务总是中止时，窃取方尝试在事务内领取一块。事务不包含用户代码。关闭、不支持或事务中止时用 CAS 继续窃取。 |
| `FASTHS_HW=off` | 优先于单项设置。同时关闭绑核、UMWAIT、RTM，并将运行时 SIMD 选择限制为基础版。保留多线程、工作窃取和编译期优化。 |

启动程序前设置环境变量。运行时首次选择并行内核或启动线程池时读取并缓存配置。以上四个开关也接受 `0` 和 `false` 作为关闭值。若虚拟机报告的可用指令不可靠，可运行 `FASTHS_HW=off ./app`。固定架构的程序仍需兼容的 CPU。PowerShell 下可在运行前设置 `$env:FASTHS_HW = "off"`，用 `Remove-Item Env:FASTHS_HW` 恢复默认值。

每个参与者保留第一块工作，随后从自己的队首领取任务，空闲时从其他线程的队尾窃取任务。Linux 与 Windows 上优先选择报告同一 NUMA 节点的线程。调度器不迁移内存页，缺少拓扑信息时仍能窃取任务。队首和队尾存放在同一个原子变量中。任务执行过程中只取不放，所有参与者结束后才复用队列。

可查看[回归用例](../tests/ok/parallel_simd.hs)和[性能基准](BENCHMARKS.zh-CN.md)。Linux 下构建完成后运行 `sh tests/sanitize_parallel.sh`，同时检查调度器和生成的 LLVM 代码。

## 验证与性能

运行 `make bootstrap-check test`，Windows 下运行 `./bootstrap/build.ps1 -Check -Test`。原生测试要求四个线程都抵达同一屏障，并检查 512 轮任务范围、环形缓冲区回绕和关闭行为。Linux CI 还通过 ThreadSanitizer、AddressSanitizer 和 UBSan 运行原生压力测试。测试覆盖已检查的执行路径，无法证明所有可能的线程交错都安全。

运行 `python3 bench/parallel.py` 对比串行、1、2、4、8 个参与者的全进程耗时，逐次核对校验和，并测量通道吞吐量。默认预热一轮，报告后续五轮的中位数。可通过 `RUNS` 和 `COUNT` 修改采样次数与计算规模。小任务应优先测量串行执行的成本。

[GHC 用例与 FastHs 适配说明](CONCURRENCY.md#ghc-regressions)列出了上游源码和保留的断言。
