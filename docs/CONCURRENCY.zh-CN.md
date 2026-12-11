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
- [通道测试](../tests/ok/channel.hs) 展示了如何处理提前关闭、多次 EOF 和反复使用。阻塞时先短暂自旋，随后让出 CPU，再短暂休眠。消息延迟会受调度影响。

## 编译期边界和执行模型

1. 特化器把回调提升为以整数下标和捕获值为参数的普通函数。`FParallel` 经 `RParallel` 降低到 LLVM 的分块循环。每块通过一次 C 回调进入，循环内部直接调用静态特化的 `fastcc` 函数。
2. MirCheck R11 在 `-O0` 和 `-O2` 下沿调用图检查所有可达的辅助函数。允许借用只读字符串、列表和代数数据。禁止捕获直接或嵌套的 `Ref`，禁止原地写入、原始内存操作、FFI、普通 I/O、区域分配及嵌套并行。结果必须与区域无关，可用数值、布尔值、这些类型的元组或值类型 ADT。先在调用方完成分配和 I/O，再把输入交给回调。
3. 调用方在当前区域中一次分配结果数组，以栈上的记录传递捕获值。各线程先各自领取一块，其余块用原子加法分配。每块只写自己的区间。调度器使用互斥量发布任务并等待所有辅助线程完成，然后才允许调用方读取结果或回收区域。相同线程池可用于后续作用域，进程正常退出前会回收辅助线程。
4. 通道的两个游标各有唯一写入者。生产者写入数据后以 release 发布写游标，消费者以 acquire 观察后才能读。消费完成后的读游标以相同方式允许生产者复用槽位。关闭标记与对应游标共用一个原子字，最后一条消息与 EOF 有明确顺序。
5. 只有包含并行调用的可执行文件会链接 `rt/parallel.o`，缺失时回退到 `rt/parallel.c`。FastHs 不为每个任务调用通用堆分配器。系统线程库会管理线程栈和内部资源，辅助线程的栈预留为 16 MiB。深递归仍可能耗尽原生栈。运行时陷阱导致进程退出，多个工作线程同时失败时仅报告首个错误。外部 C 代码必须遵守 FastHs 运行时的单一调用方约定，禁止多个外部线程并发重入。

## 验证与性能

运行 `make bootstrap-check test`，Windows 下运行 `./bootstrap/build.ps1 -Check -Test`。原生测试要求四个线程都抵达同一屏障，并检查 512 轮任务范围、环形缓冲区回绕和关闭行为。Linux CI 还通过 ThreadSanitizer、AddressSanitizer 和 UBSan 运行原生压力测试。测试覆盖已检查的执行路径，无法证明所有可能的线程交错都安全。

运行 `python3 bench/parallel.py` 对比串行、1、2、4、8 个参与者的全进程耗时，逐次核对校验和，并测量通道吞吐量。默认预热一轮，报告后续五轮的中位数。可通过 `RUNS` 和 `COUNT` 修改采样次数与计算规模。小任务应优先测量串行执行的成本。

[GHC 用例与 FastHs 适配说明](CONCURRENCY.md#ghc-regressions)列出了上游源码和保留的断言。
