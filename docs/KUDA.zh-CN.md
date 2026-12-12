# FastHs 里的 KUDA 与 GPU 实测

[从零训练 Transformer](LLM_FROM_SCRATCH.zh-CN.md) · [Qwen3.5-2B 后训练](QWEN_LORA.zh-CN.md) · [移植清单与 C 接口](../rt/kuda/README.md)

想用显卡跑矩阵运算，先把输入传入 `withKUDA`，尽量让中间结果留在显存里。想并行执行任意符合 R11 的 FastHs 函数，继续用 [Control.Concurrent](CONCURRENCY.zh-CN.md)。两个模块可以出现在同一程序中，`parMap` 回调里的 FFI 限制保持不变。

## 第一个程序

目前支持 Linux x86-64 和 WSL2。需要 GNU Make、Python 3.9+、带 NVPTX 后端的 Clang 18+ 和项目原有构建工具。编译内核不需要安装 nvcc，也无需在构建机上插显卡。

```sh
clang --print-targets | grep nvptx64
make bin/fhs kuda
```

把下面的内容保存为 `build/matrix.hs`。

```haskell
module Matrix where

import Control.KUDA

main :: IO ()
main = withRegion 1048576 $ withKUDA $ do
  deviceName >>= putStrLn
  x <- upload 2 3 [1, 2, 3, 4, 5, 6]
  gram <- matmulT x x
  download gram >>= print
```

```sh
bin/fhs -O2 build/matrix.hs -o build/matrix
build/matrix
FASTHS_KUDA=cpu build/matrix
FASTHS_KUDA=cuda build/matrix
```

每次运行都会打印设备名和行优先的 `[14.0,32.0,32.0,77.0]`。编译器在可达调用中识别 `withKUDA` 的入口，自动链接 `build/libkuda.a`、libm、libdl 和线程支持。只需在应用中导入模块并调用它。

| `FASTHS_KUDA` | 启动行为 |
|---|---|
| `auto` 或未设置 | 动态加载 `libcuda.so.1`，探测第一张可见设备。驱动不可用、无设备或计算能力低于 7.0 时使用 CPU |
| `cpu` | 直接使用 KUDA 的 CPU 实现。FastHs 矩阵乘法在 `M×N×K ≥ 1,000,000` 时借用现有线程池 |
| `cuda` | 要求可用的 CUDA 设备。适合做 GPU 实测，缺少设备时进程失败 |

用 `CUDA_VISIBLE_DEVICES` 改变首张可见设备。后端在进程首次初始化时确定。选定后出现的显存不足、内核加载错误和启动错误都会报告。同一时刻只允许一个所有者使用上下文。本次没有提供 AMD、Intel GPU、Metal、原生 Windows 或多卡后端。

## 张量生命周期和布局

[Control.KUDA](../lib/Control/KUDA.hs) 提供行优先二维张量，常规元素是 FP32，Qwen 的只读权重还支持 BF16 存储。以下接口都在 `IO` 中使用。

| 任务 | 接口与约定 |
|---|---|
| 初始化 | `zeros m n`，`uniform m n seed amplitude`，`upload m n xs`，元素个数必须是 `m*n` |
| 计算 | `matmul a b`，`matmulT a b` 计算 `a bᵀ`，`matmulLeftT a b` 计算 `aᵀ b`，`matmulInto a b out` 复用独立输出 |
| 逐元素和归一化 | `add`、`multiply`、`siluMul`、`sigmoidMul`、按行 `softmax`、`rmsNorm x gamma`，`gamma` 形状为 `1×cols` |
| 训练 | `causalMask` 原地缩放并屏蔽上三角，`adam` 原地更新权重与两个矩。其余高层组合见 [AI.LLM](../lib/AI/LLM.hs) |
| 主机交互 | `download` 返回列表。`copyIn`、`copyOut` 接受连续 `Ptr Float` 和元素个数，调用方须保证指针指向足量的有效存储 |
| 持久化 | `saveWeights`、`loadWeights` 按列表顺序读写 FP32 矩阵，校验文件头、个数、形状和尾部。`FHK1` 文件不含模型结构和优化器状态 |

在 `withKUDA` 外层创建参数和优化器状态，在每次前向和反向传播外包一层 `withFrame`。退出该层后，临时句柄失效，底层存储可在同一执行流上顺序复用，`trimCache` 可以释放未使用的缓存。最多同时保留 1024 个张量，形状必须为正。即使后续步骤复用了原存储，旧句柄也会被拒绝。`withRegion` 管理列表等主机对象，和设备上的 `withFrame` 分开计量。KUDA 的原生句柄和模拟内存会调用外部 C 分配器。

CUDA 内核按序提交，计时结束前要调用 `synchronize`，或读回结果。`withKUDA` 结束时会同步并销毁上下文。`withFrame` 内的张量不要带出该帧。

## 本机加速比

2026-12-12，WSL2 Ubuntu 24.04，Clang 18.1.3，Intel Core i7-9750H（6 核 12 线程），NVIDIA GeForce RTX 2060（6144 MiB，SM 7.5，驱动 581.57）。复现时从仓库根目录运行以下命令。

```sh
make test-kuda
make test-kuda-gpu
RUNS=9 TINY_RUNS=5 python3 bench/kuda.py
```

[测试程序](../bench/fasths/kuda.hs) 对同一份 FastHs 可执行文件分别强制 CPU 和 CUDA。比较对象是本库的 CPU 内核和 GPU 内核。CPU 使用 Clang `-O3` 的行循环和线程池，GPU 使用 16×16 分块。两组均预分配空间，预热两次，记录 9 次单次同步调用的中位数，单位为毫秒。常驻列包含提交与同步。含拷贝列额外计入两次输入复制和一次结果读回，CPU 同样复制输入输出。两组均排除驱动初始化、构建、列表转换和保存文件。

| FP32 方阵边长 | CPU 常驻 | GPU 常驻 | 加速比 | CPU 含拷贝 | GPU 含拷贝 | 加速比 | 最大绝对误差 |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 32 | 0.0055 | 0.0451 | 0.12× | 0.0056 | 0.1347 | 0.04× | 9.5e-7 |
| 128 | 0.5485 | 0.0547 | 10.03× | 0.6005 | 0.1894 | 3.17× | 2.9e-6 |
| 512 | 4.4403 | 0.8184 | 5.43× | 5.0794 | 1.7077 | 2.97× | 1.1e-5 |
| 1024 | 40.3662 | 5.8751 | 6.87× | 42.6500 | 9.4387 | 4.52× | 1.9e-5 |

[基准脚本](../bench/kuda.py) 读回每种尺寸的最后一次完整矩阵，逐元素检查相对容差 `1e-5`、绝对容差 `1e-4`。32 阶时 CPU 避免了内核提交和设备同步的固定成本。128 阶时 CPU 已启用线程池，调度开销占比较大。加速比会随形状、机器负载和电源策略变化。

再运行完整 TinyGPT，每端 5 个进程，交替启动，取中位数。训练循环的 600 步从 CPU 的 **727.52 ms** 降至 GPU 的 **573.24 ms**，加速 **1.27×**。包括上下文创建、准备训练数据、生成、写盘与重载的整进程耗时分别为 **763.29 ms** 和 **1034.57 ms**，GPU 为 **0.74×**。小模型短任务优先关注整进程耗时，常驻服务可单独看训练循环。Qwen 示例要求 CUDA，仅报告 GPU 耗时。

## 实现范围

本库移植自 [EwokOS KUDA](https://github.com/MisaZhu/ewokos/blob/master/README.zh.md) 的 [projects 固定版本](https://github.com/MisaZhu/ewokos.projects/tree/4f31cad6ba5899ce7db02a850832fb79d36b7293/kuda/libs/kuda)。保留驱动 API、参数布局、生命周期、流、事件、占用率估算、CPU 模拟器和选用的算子，新增 Linux CUDA 驱动后端。C 调用者可直接加载受信任的 PTX 或 cubin，在支持参数查询的驱动上执行自定义内核。具体接口和上游改动见[移植清单](../rt/kuda/README.md)。板级驱动、量化推理栈、PyTorch 和 vLLM 均不随本库分发。
