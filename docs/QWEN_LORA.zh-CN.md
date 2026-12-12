# 在 6 GB 显卡上给 Qwen3.5-2B 做 LoRA 后训练

我们要给客服工单分流。用户描述问题，模型只输出一个字母。退款去 A，物流去 B，账号去 C。提示里只列出三个可选字母，具体映射由训练样本教给模型。

本教程使用 [Qwen 官方的 Qwen3.5-2B](https://huggingface.co/Qwen/Qwen3.5-2B) 的文本主干，完成一次**单词元答案的监督微调**。完整 24 层都参与前向计算，只训练最后一层 MLP 降维投影的 LoRA 参数。训练在 FastHs 和 KUDA 中完成。Python 准备分词结果和权重索引，另有可选的 Transformers 独立对照。

[训练入口](../examples/llm/QwenLoRA.hs) · [FastHs LoRA 库](../lib/AI/Qwen.hs) · [原生前向](../rt/kuda/qwen.c) · [示例数据](../examples/llm/tickets.jsonl)

## 1. 准备本机环境

以下命令在仓库根目录执行。实测环境是 Ubuntu 24.04 WSL2、Clang 18.1.3、Python 3.12、RTX 2060 6 GB 和 NVIDIA 驱动 581.57。原生 CUDA 目标是 SM 7.0，RTX 2060 的计算能力是 7.5。预留约 5 GB 磁盘存放模型，以及额外的构建和 Python 环境空间。

```sh
nvidia-smi
clang --print-targets | grep nvptx64
make -j4 build/qwen-lora
make test-kuda-gpu
```

最后一条命令会验证 GPU 设备、算子、反向梯度和微型模型。这里要求真实 CUDA 设备。WSL2 中若只有 CPU，先排查 Windows 主机显卡驱动和 WSL 的 `libcuda.so.1` 可见性。多卡环境可在运行前设 `export CUDA_VISIBLE_DEVICES=0`。

创建独立的分词环境。这里用到 `curl`、Python 的 `venv`、`tokenizers` 和 `jinja2`。

```sh
python3 -m venv build/env-guide
build/env-guide/bin/python -m pip install 'tokenizers==0.22.2' 'jinja2==3.1.6'
build/env-guide/bin/python examples/llm/prepare_qwen.py build/qwen build/qwen.bin --download
```

[准备脚本](../examples/llm/prepare_qwen.py) 从 [指定版本](https://huggingface.co/Qwen/Qwen3.5-2B/tree/15852e8c16360a2fea060d615a32b45270f8a8fc) 下载配置、分词器、聊天模板和单文件权重。权重为 4,548,221,488 字节，SHA-256 为 `aa33250c4fc64891ddfaba3a314fd9542ea371843c387178b425fbcc5ed680b1`。下载中断可以重跑，`.partial` 文件支持续传。已有完整文件可去掉 `--download`。所有文件都通过散列检查后才会解析。

成功时会打印 `train=12 test=6`。`build/qwen.bin` 只包含权重位置、长度、提示词元和目标 ID。原始权重保持不变。`make clean` 会删除整个 `build/`，要长期保留模型可以把第一个路径改成自己的缓存目录，后续也相应调整。

## 2. 先训练，再用另一个进程复核

```sh
WEIGHTS=build/qwen/model.safetensors-00001-of-00001.safetensors
FASTHS_KUDA=cuda build/qwen-lora "$WEIGHTS" build/qwen.bin build/qwen.fhk
FASTHS_KUDA=cuda build/qwen-lora --eval "$WEIGHTS" build/qwen.bin build/qwen.fhk
```

第一条程序命令运行 30 步，写出适配器，并将它读入新建的参数矩阵，检查留出集损失和每一条预测。第二个进程只评估已保存的适配器。如果只想按默认数据重复整个流程，下载完成后可以执行下面这一条。

```sh
make test-qwen QWEN_PYTHON=build/env-guide/bin/python QWEN_DIR=build/qwen
```

## 3. 看懂一个训练样本

```json
{"split":"train","text":"订单取消了，钱什么时候退回？","label":"A"}
```

脚本把用户消息渲染为官方聊天模板，使用 `add_generation_prompt=True` 和 `enable_thinking=False`。用户消息的正文如下。

```text
把工单分到 A、B、C 三个队列之一，只回复一个字母。
工单：订单取消了，钱什么时候退回？
```

先编码提示，再编码“提示加答案”。后者必须恰好多一个词元，而且整个前缀必须逐项一致。这样能避免分词器在拼接边界合并字符，导致训练目标错位。答案本身不放进前向输入，只拿提示最后一行的输出预测它。本版本里 A、B、C 对应 ID 32、33、34。

监督位置只有一个，损失仍覆盖全部 **248,320** 个词表分数，取最高分时也不限制在三个候选字母内。没有训练回答结束符、多轮对话或长答案。部署同样的分类任务时只取第一个预测词元。

## 4. 为什么显存装得下

根据 [官方配置](https://huggingface.co/Qwen/Qwen3.5-2B/blob/15852e8c16360a2fea060d615a32b45270f8a8fc/config.json)，文本隐藏宽度 2048，MLP 中间宽度 6144。每四层由三层线性注意力和一层全注意力组成。这里处理纯文本，跳过视觉编码器和多词元预测分支。

1. 从 safetensors 取出词嵌入和文本权重。大矩阵按原始 BF16 位模式存入显存，在乘法内核里按需扩展到 FP32 并累加。小向量、激活和递归状态用 FP32。
2. 线性注意力依次执行因果深度卷积、Gated Delta Rule、归一化和输出门控。全注意力采用 8 个查询头、2 个 KV 头，每头宽 256，前 64 维使用旋转位置编码。每条工单重新初始化状态。
3. 对每个提示只保留最后一个位置上的两个向量。`x` 是最后一层 SwiGLU 的 6144 维输出，`h` 是经过原始降维投影并加残差后的 2048 维输出。提取完后释放中间层权重和工作区，留下这两组特征、最终归一化权重、标签及共享词嵌入。
4. 更新只影响 `h` 之后的计算，因此之后每一步都能复用 `x` 和 `h`。如果把 LoRA 移到更早一层，下游激活就会随训练改变，必须重算后续网络并增加相应的反向传播。

每条样本这两个缓存向量合计 `(6144 + 2048) × 4 = 32 KiB`。12 条训练样本的全词表 logits 约 11.37 MiB，和完整词表的梯度都能放在卡上。占用最多的是最初的权重装载阶段。

## 5. 手推 LoRA 梯度

权重采用行向量右乘约定。取秩 `r=8`、`alpha=8`，缩放 `alpha/r=1`。随机初始化 `A[6144,8]`，把 `B[8,2048]` 初始化为零。这样第一步前 `xAB` 恰好为零，便于直接比较底座。总计训练 `6144×8 + 8×2048 = 65,536` 个参数。

[AI.Qwen.forward](../lib/AI/Qwen.hs) 对一个批次执行以下操作，`embed` 是冻结且输入输出共享的词嵌入矩阵。

```haskell
z <- matmul x (value a)
delta <- matmul z (value b)
post <- add h delta
hidden <- rmsNorm post gamma
logits <- matmulT hidden embed
```

先计算平均交叉熵对全词表分数的梯度 `dy`，再乘回共享嵌入矩阵，并对最后的 RMSNorm 求导。记 `grad` 为损失对 `post` 的梯度，链式法则给出以下代码。

```haskell
(loss, dy) <- crossEntropy logits targets
dh <- matmul dy embed
grad <- rmsBackward post gamma dh
db <- matmulLeftT z grad
dz <- matmulT grad (value b)
da <- matmulLeftT x dz
update step lr a da
update step lr b db
```

首步因 `B=0`，`da` 为零，`db` 可以非零。先算完两个梯度，再用 Adam 更新。示例用全批次 12 条样本、学习率 `0.003`、30 步。每一步只用训练集计算梯度。

## 6. 核对本机结果

2026-12-12 在本机 RTX 2060 实测。下表的损失是平均交叉熵，命中数指全词表第一名恰好等于目标字母。

| 集合 | 训练前损失 | 训练后损失 | 训练前命中 | 训练后命中 |
|---|---:|---:|---:|---:|
| 训练集 | 1.1920334 | 0.0039727 | 3/12 | 12/12 |
| 留出集 | 1.3740620 | 0.0167936 | 3/6 | 6/6 |

这次权重加载及 18 条提示的特征提取耗时 **7.21 秒**，30 步更新耗时 **2.20 秒**。计时排除下载、校验、聊天模板处理和适配器写盘。`nvidia-smi` 每 200 毫秒采样得到整卡最高读数 **3818 MiB**，包含桌面等其他显存占用，瞬时峰值可能更高。这里只记录 GPU 耗时。

```text
before test loss=1.374062 top1=3/6 ids=[33,32,33,33,32,32]
after test loss=0.016793566 top1=6/6 ids=[32,32,33,33,34,34]
adapter reload OK
loaded test loss=0.016793566 top1=6/6 ids=[32,32,33,33,34,34]
```

适配器 `build/qwen.fhk` 为 262,168 字节。FastHs 的 `FHK1` 格式以小端存储，前 8 字节是魔数与矩阵数，之后按顺序存 A 和 B。每个矩阵有两个 32 位维度及行优先 FP32 数据。它需要配合同一底座、同一目标层使用，不包含优化器状态。Hugging Face PEFT 使用另一套命名、矩阵方向和文件格式，不能直接读取这个文件。

这 6 条留出工单与训练样本主题接近。它们能验证后训练和保存流程，也能检查分类方向是否正确。通用能力和生产准确率需要更大规模、独立来源的评测。

## 7. 选做独立数值对照

要检查权重映射、旋转位置编码和门控注意力是否正确，可以用 CPU 版 Transformers 做参考。额外需要约 10 GiB 可用内存。保持默认工单数据不变，从仓库根目录运行。

```sh
python3 -m venv build/env-llm
build/env-llm/bin/python -m pip install --index-url https://download.pytorch.org/whl/cpu 'torch==2.9.1+cpu'
build/env-llm/bin/python -m pip install 'transformers==5.5.0' 'jinja2==3.1.6' numpy
build/env-llm/bin/python tests/qwen_reference.py build/qwen build/qwen.bin
```

[对照脚本](../tests/qwen_reference.py) 在 GPU 运行 `--logits` 导出尚未更新的底座输出，用 Transformers 在 CPU 以 FP32 计算两组数据各自第一条提示，逐项比较全部词表分数。在本机，42 词元和 41 词元两条提示的最大绝对误差分别为 `5.14984e-5` 和 `4.33922e-5`，两端最高分 ID 均为 33。

## 8. 换成自己的工单

复制 `tickets.jsonl`，保持每行都有 `split`、`text` 和 `label`。支持 `train` 和 `test` 两组，每组 1 到 64 条，渲染后的提示最多 128 个词元，标签仅限单词元 A、B、C。脚本会拒绝完全重复的文本。建议按不同工单来源或时间切分，再检查近重复样本。

```sh
cp examples/llm/tickets.jsonl build/my-tickets.jsonl
# 修改 build/my-tickets.jsonl 后重新准备数据
build/env-guide/bin/python examples/llm/prepare_qwen.py build/qwen build/my.bin --data build/my-tickets.jsonl
FASTHS_KUDA=cuda build/qwen-lora "$WEIGHTS" build/my.bin build/my.fhk
```

如果要预测一段完整回答，需要为每个答案位置准备自回归输入和对应标签，屏蔽提示部分的损失，并在生成时循环追加词元。仅把这里的标签改成一句话会触发单词元检查。
