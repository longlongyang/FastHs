# 从零手写一个能训练和续写的 Transformer

这篇教程用 FastHs 写一个自回归语言模型。输入 `fasths `，模型一次预测一个字符，再把预测追加到输入。你会亲手搭起词嵌入、因果注意力和前馈网络，写出每一步反向传播，再用 Adam 训练、保存和重载。

模型只有 **27,264 个可训练参数**，适合看清大语言模型的基本训练流程。语料只有 97 个字符，训练结果主要体现记忆能力。要用真实的十亿参数模型，接着看 [Qwen3.5-2B 后训练](QWEN_LORA.zh-CN.md)。

## 1. 先跑一遍完整程序

完整源码在 [TinyGPT.hs](../examples/llm/TinyGPT.hs)。网络结构、求导顺序、优化循环和解码都用 FastHs 写，底层使用 [KUDA 张量算子](../lib/Control/KUDA.hs)。无需预训练权重、Python 训练框架或外部语料。

在 Linux x86-64 或 WSL2 的仓库根目录执行。需要带 NVPTX 后端的 Clang 18+、Make、gzip 和 Python 3.9+。Python 在构建时生成算子参数表，训练程序是原生可执行文件。

```sh
make -j4 build/tiny
FASTHS_KUDA=cuda build/tiny
FASTHS_KUDA=cpu build/tiny
```

有计算能力 7.0 以上的 NVIDIA 显卡时，第一条运行命令必须打印真实设备名。没有可用显卡时，直接执行 `build/tiny` 走自动选择。两次运行会写同一个 `build/tiny.fhk`，要保留两份权重可在第二次运行前复制第一份。

若想自己逐段改写，可以从现成的可编译入口开始。

```sh
cp examples/llm/TinyGPT.hs build/MyGPT.hs
bin/fhs -O2 build/MyGPT.hs -o build/my-gpt
FASTHS_KUDA=cuda build/my-gpt
```

下文的片段均对应完整文件或 [AI.LLM](../lib/AI/LLM.hs) 中的函数。读代码时把每行看成一组带形状的矩阵运算。

## 2. 把文本变成预测任务

词表包含 `a` 到 `z`、空格和句号。`encode` 把它们映射到整数 0 到 27，`decode` 执行逆变换。比如字符串 `fast` 产生 3 对输入和目标。

| 位置 | 已看到的前缀 | 该行输入 | 目标 |
|---:|---|---|---|
| 0 | `f` | `f` | `a` |
| 1 | `fa` | `a` | `s` |
| 2 | `fas` | `s` | `t` |

每次取 33 个字符，前 32 个作输入，后 32 个作监督信号。最后一个目标需要第 33 个字符，忘了它就会差一行。

```haskell
window :: Int -> IO (Tensor, Tensor)
window offset = do
  let ids = map encode (take (context + 1) (drop offset (corpus ++ corpus)))
  tokens <- oneHot vocab (take context ids)
  targets <- upload context 1 (map fromIntegral (tail ids))
  return (tokens, targets)
```

`corpus ++ corpus` 让末尾可以绕回开头。每个位置对应一个训练窗口。这里数据极小，可以把所有窗口一次上传。第 `step` 步选择 `(step * 37) rem 97`，遍历顺序可复现。扩大语料时按批次上传，避免为每个位置长期保留两块张量。

## 3. 定义参数，先核对形状

设上下文长度 `T=32`，隐藏宽度 `D=48`，前馈宽度 `F=96`，词表大小 `V=28`。每个训练步骤处理一个窗口。`initWeight` 从固定种子初始化均匀分布权重，`parameter` 额外建立两个全零矩阵作为 Adam 的一阶矩和二阶矩。

| 矩阵 | 形状 | 参数数 |
|---|---|---:|
| 词嵌入 E | 28 × 48 | 1,344 |
| 可学习位置 P | 32 × 48 | 1,536 |
| Q、K、V、输出投影 | 4 个 48 × 48 | 9,216 |
| 门控、升维、降维 | 两个 48 × 96 和一个 96 × 48 | 13,824 |
| 词表投影 | 48 × 28 | 1,344 |

三处 RMSNorm 共用全 1 的固定缩放向量，省去可训练的归一化参数。`linear x w` 做 `xW`，没有偏置。把 `32×28` 的独热矩阵乘上 `E` 等价于逐行查词嵌入表。再加 `P`，模型就能区分同一个字符在不同位置的出现。大词表需要直接查表，Qwen 示例中可以看到对应的 `embed_bf16` 内核。

## 4. 让每个位置只看到过去

`forward` 的第一段产生查询、键和值。先对每行做 RMSNorm，再用三个不同的权重投影。

```haskell
emb <- linear tokens e
x <- add emb (value pos)
a <- rmsNorm x gamma
q <- linear a wq
k <- linear a wk
v <- linear a wv
(mix, att) <- attend q k v
proj <- linear mix wo
h <- add x proj
```

`attend` 里有四步。

1. `matmulT q k` 计算 `QKᵀ`，得到 `32×32` 的分数。
2. `causalMask` 原地除以 `√48`，并把第 `i` 行所有 `j > i` 的位置设成负无穷。
3. 对每行做减去最大值的 softmax。未来位置的概率为零，第一行必须是 `[1,0,...]`。
4. 概率矩阵乘 `V`，得到每个位置汇总的历史信息。记录 `Q、K、V` 和概率矩阵，留给反向传播。

可以试着改动最后一个输入字符。前 31 行的预测应保持不变。如果它们变化，先检查矩阵转置方向和掩码。

## 5. 加上第二条残差路径和损失

前馈层对每个位置分别处理。第一路产生门值，第二路产生内容，`siluMul g u` 计算 `g × sigmoid(g) × u`。

```haskell
b <- rmsNorm h gamma
g <- linear b gate
u <- linear b up
act <- siluMul g u
mlp <- linear act down
out <- add h mlp
z <- rmsNorm out gamma
logits <- linear z headW
```

`logits` 的形状是 `32×28`。第 `i` 行给出那个位置之后的字符分数。标签是一个 `32×1` 的整数 ID 列，以 FP32 精确表示。对目标 `y`，该行交叉熵为 `max(z) − z[y] + log(sum(exp(z − max(z))))`。先减最大值能避免指数溢出。

训练时用 `crossEntropyGrad logits targets` 直接得到 `(softmax(logits) − oneHot(targets)) / T`。每 150 步才用 `evaluate` 读回损失，减少 GPU 等待主机的次数。若每步都需要损失和梯度，可直接调用 `crossEntropy`。

## 6. 不靠自动微分写反向传播

从 `backward` 的顶部向下读，正好是前向计算的逆序。先用最后的投影举例。

```haskell
(dz, dHead) <- linearGrad z headW dy
dOut <- rmsBackward out gamma dz
(dAct, dDown) <- linearGrad act down dOut
(dg, du) <- siluBackward g u dAct
```

若 `Y=XW`，则 `dX=dY Wᵀ`、`dW=Xᵀ dY`。前者用 `matmulT`，后者用 `matmulLeftT`。这两个乘法次序互换后，方阵有时仍能运行，梯度却已经错了。

注意力的反向更容易漏项。令 `p` 为因果 softmax 概率，`dy` 为 `pV` 收到的梯度。`attentionGrad` 执行以下计算。

```haskell
dv <- matmulLeftT p dy
dp <- matmulT dy v
ds <- softmaxBackward p dp scale
dq <- matmul ds k
dk <- matmulLeftT ds q
```

每行 `ds = p × (dp − sum(p × dp)) / √D`，其中乘号表示逐元素乘。因为掩码位置的 `p` 已为零，它们也不会传回梯度。模型还有两条残差路径。对 `h=x+proj`，来自 `h` 的梯度要直接加到 `x`，同时沿 `proj` 分支回传。代码里的 `dh <- add dOut dh1` 和 `dx <- add dh dx1` 就是这两次相加。

等全部参数梯度都算完，再依次 `update step 0.003`。如果在计算 `dX` 前就修改 `W`，梯度会对应不同版本的模型。底层 [train.cu](../rt/kuda/train.cu) 实现 Adam 偏差修正，`β₁=0.9`、`β₂=0.999`、`ε=1e-8`。

## 7. 控制内存，生成文本并检查保存结果

`withKUDA` 持有模型、参数和输入窗口。每步的 `withFrame` 回收中间张量的句柄，让下一个步骤复用存储。每步的 `withRegion` 另外回收 FastHs 的临时列表。把参数建在循环外，否则第一步退出之后就不能继续更新。

生成时先给出 `"fasths "`。短前缀右侧补空格，取最后一个真实字符所对应那一行的最高分 ID。因果掩码保证右侧填充不产生影响。前缀长于 32 时保留最后 32 个字符，再重复 48 次。这个实现每次重算窗口，适合逐行检查。`saveWeights` 按固定顺序写出十个矩阵，程序创建另一个模型，加载后重新生成并比较文本。文件只含权重，继续训练时需要单独处理优化器状态。

## 8. 对照本机结果

2026-12-12，WSL2 Ubuntu 24.04、RTX 2060 6 GB、Clang 18.1.3。在 `FASTHS_KUDA=cuda` 下实测得到以下结果。

```text
NVIDIA GeForce RTX 2060
step=150 loss=0.74852556
step=300 loss=0.14766112
step=450 loss=0.113122925
step=600 loss=0.12237482
window_loss=3.7793474 -> 0.037592717
fasths runs on a gpu. tiny models learn words. fasths r
model reload OK
```

日志里的 `step` 损失来自当步窗口，`window_loss` 始终用窗口 0 做训练前后对比，因此两者不必相等。CPU 最终固定窗口损失是 `0.037501466`，生成文本相同。这里没有独立验证集。要判断泛化能力，应在切窗口前先按文本划分训练和验证集，避免重叠窗口泄漏。

[速度报告](KUDA.zh-CN.md) 记录了训练循环与完整进程耗时。修改求导公式后先运行 `make test-kuda` 和 `make test-kuda-gpu`，它们会把算子梯度与独立计算的有限差分逐项比较。
