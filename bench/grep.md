# FastHs grep 与 Blood bgrep

2026-12-12 在同一台机器上对比 [FastHs grep](fasths/grep.hs) 和 [Blood](https://github.com/anomalyco/blood) 发布的 [bgrep 0.1.7](https://blood-lang.org/bgrep)。测试沿用 20 个场景。**FastHs 在全部 20 项中的中位耗时都低于 bgrep。加入上一版 FastHs 交叉复测，结果仍为 20/20。**

## 内存验收

上版 20 项中最高的峰值 RSS 为 67,380 KiB，取百分之一向下取整得到 673 KiB。以这个上限检查本轮所有场景。下表中的上版和新版是同轮测量的两个二进制。前三个数值列分别取 20 项中最高的读数。

| 测量方法 | 上版 FastHs | 新版 FastHs | bgrep | 上版 / 新版 |
|---|---:|---:|---:|---:|
| GNU time 峰值 RSS | 67,380 KiB | 264 KiB | 6,712 KiB | 255.2× |
| Linux 逐页统计最高采样值 | 67,548 KiB | 456 KiB | 6,860 KiB | 148.1× |

- GNU time 的 `%M` 沿用上一轮的测量方式。本机内核报告的低内存读数粒度较粗，多项不同负载的读数相同。作为独立核对，每个程序、每个场景再启动 3 次，持续读取 `/proc/<pid>/smaps_rollup` 的 `Rss`，取最高值。采样可能漏掉短暂峰值。验收采用两种读数中较高的一个。所有内存测量均在计时之外，均核对输出和退出码。
- 目标针对测试集整体峰值。原来就只占约 1–2 MiB 的小文件和提前退出场景降幅较小。RSS 包含进程实际驻留的代码、栈、数据和文件页，不包括只预留的虚拟地址或未映射进进程的系统文件缓存。
- 另将 64 MiB 语料每份补一个 LF，分别重复 1、4、8 次。单线程 `Int` 计数的最高采样值均为 280 KiB。四线程类型声明正则在约 64、256、512 MiB 输入上分别为 460、472、472 KiB。三组的计数都与按重复倍数计算的预期值一致。

## 功能一致性

- 对三个程序使用同一批显式路径、线程数、文件顺序和工作目录。bgrep 额外加 `--no-config -a -E none --no-unicode`，关闭配置、二进制文件跳过、转码及 Unicode 匹配。计时不含递归遍历和忽略规则。
- 按 LF 分行，保留 CR 和 NUL，输出时给缺少 LF 的末行补换行。按 ASCII 判断大小写和词边界。`-c` 统计选中行，同一行命中多次只计一次。除非启用 `--include-zero`，零计数不输出。命中、无命中和输入错误的退出码依次为 0、1、2。
- [Python 参考实现](grep.py) 直接从输入字节计算预期结果。每次预热、计时和内存采样都比对完整 stdout、空 stderr 和退出码。对 12 个不同的计数条件还各用 `-n` 替换 `-c`，逐字节核对文件名、行号和原文。四线程计数另外和参考值对照。所有计时项的参数、stdout 哈希和退出码与上一版记录一致。
- 另有 201 组共同用例，覆盖空行、空模式、重复命中、正则可空分支、跨向量和读取窗口边界、跨多个并行分块的长行、无结尾换行、非 ASCII 字节和标准输入。错误用例只要求退出码为 2、stdout 为空且 stderr 有诊断。
- 结论限于这些已验证的搜索。输入为 `aé` 加换行时，`-w '^a'` 在 fhgrep 中命中，bgrep 0.1.7 即使开启上述字节模式也不命中。该组合未计时。fhgrep 尚未实现目录递归、Unicode 折叠、PCRE2、多行和压缩文件搜索。

## 实测

Intel Core i7-9750H，6 核 12 线程，WSL2 Ubuntu 24.04.3，Clang 18.1.3，Python 3.12.3。两版 FastHs 使用 `-O2 -march=x86-64-v3`。新版静态链接 musl 1.2.4，上版沿用先前动态链接系统库的二进制。bgrep 使用原来的 Linux x86-64-v3 官方发布包。[原始样本](grep-results.json)中 `head_to_head` 是双程序对比，`with_baseline` 是三方复测，`input_growth` 是扩容检查。

- **源码**取提交 `eaad7ab52f854155ea47312963913f8192c7a6f3` 中 `lib/` 和 `src/` 的 156 个普通 `.hs` 文件，合计 1,559,625 字节。
- **单文件**按路径顺序在每份源码后追加 LF，拼接后循环重复并截到 64 MiB。SHA-256 为 `b83a8a0d76c0ef66f03b4a3858df0d9a885b827dd495b2aa9b30e6cdcf746ec4`。这是重复源码构造的负载。
- **分文件**把同一串字节按约 256 KiB 切为 256 份，切点延长至行尾。每份独立计数，输出带文件名。
- 每项预热 2 轮，再计时 24 轮。双程序轮换先后顺序。三方复测的六种执行顺序各出现 4 次。计时包括启动、文件读取、匹配、管道接收输出与退出。编译、输入生成、参考计算和输出比对均在计时外。使用热文件缓存，每次启动新进程，不缓存查询结果。

下表为双程序对比。耗时取中位数，耗时比为 FastHs 除以 bgrep。RSS 两列取逐页统计的最高采样值。结果列给出命中行数或完整 stdout 的字节数。

| 语料 | 线程 | 参数与模式 | 结果 | FastHs ms | bgrep ms | 耗时比 | FastHs KiB | bgrep KiB |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| 源码 | 1 | `-F 'import '` | 31839 B | 1.96 | 3.42 | 0.571 | 324 | 4876 |
| 源码 | 1 | `-Fl 'withRegion'` | 155 B | 1.66 | 3.26 | 0.508 | 296 | 4796 |
| 源码 | 1 | `-Fc 'Int'` | 2341 B | 1.88 | 3.48 | 0.540 | 296 | 4920 |
| 源码 | 1 | `-n '^import .* as [A-Z]+$'` | 2580 B | 2.30 | 4.32 | 0.533 | 416 | 5248 |
| 单文件 | 1 | `-Fc 'strSlice'` | 5375 | 12.08 | 13.17 | 0.917 | 280 | 4872 |
| 单文件 | 1 | `-Fc 'Int'` | 123909 | 15.09 | 16.65 | 0.906 | 280 | 5008 |
| 单文件 | 1 | `-Fc 'absent_0b329f19'` | 退出 1 | 11.33 | 12.61 | 0.899 | 272 | 4928 |
| 单文件 | 1 | `-Fic 'int'` | 142274 | 17.94 | 21.20 | 0.846 | 280 | 4920 |
| 单文件 | 1 | `-Fwc 'let'` | 113585 | 15.41 | 26.68 | 0.578 | 280 | 5492 |
| 单文件 | 1 | `-Fvc 'Int'` | 1617390 | 16.48 | 18.73 | 0.879 | 280 | 5084 |
| 单文件 | 1 | `-Fxc 'import FastPrelude'` | 2026 | 11.41 | 13.49 | 0.846 | 280 | 5444 |
| 单文件 | 1 | `-Fq 'module '` | 0 B | 0.64 | 1.84 | 0.350 | 276 | 4884 |
| 单文件 | 1 | `-Fn 'withRegion'` | 108689 B | 12.39 | 13.53 | 0.915 | 344 | 5080 |
| 单文件 | 1 | `-c '^(data\|type\|newtype) [A-Z]'` | 13214 | 14.18 | 19.84 | 0.714 | 300 | 5436 |
| 单文件 | 1 | `-c '[a-zA-Z_][a-zA-Z_0-9]* ::'` | 145762 | 23.70 | 31.39 | 0.755 | 292 | 5628 |
| 单文件 | 4 | `-Fc 'strSlice'` | 5375 | 7.02 | 10.12 | 0.694 | 436 | 6612 |
| 单文件 | 4 | `-Fc 'Int'` | 123909 | 7.82 | 10.95 | 0.714 | 436 | 6676 |
| 单文件 | 4 | `-c '^(data\|type\|newtype) [A-Z]'` | 13214 | 7.35 | 11.31 | 0.650 | 456 | 6956 |
| 分文件 | 1 | `-Fc 'strSlice'` | 3764 B | 13.28 | 14.80 | 0.897 | 420 | 4976 |
| 分文件 | 1 | `-Fc 'Int'` | 4097 B | 15.37 | 18.46 | 0.833 | 420 | 5060 |

耗时比最高的是单文件 1 线程 `-Fc 'strSlice'`，两者分别为 12.08 和 13.17 ms。毫秒级差距可能受调度和处理器频率影响。新版在三方测试中有 10 项比上版 FastHs 快，另 10 项单线程大文件扫描有所减速。分块读取增加了复制开销。20 项耗时比的等权几何平均值为 0.986。所有比较均使用同一轮的时间。

## 实现与限制

- [Data.ByteScan](../lib/Data/ByteScan.hs) 一次比较 32 个字节。[LLVM 后端](../src/Fhs/LLVM.hs) 生成有边界检查的向量比较和位计数。字面量用两个等长的只读切片筛选候选起点，再逐项验证。正则从[自动机](fasths/GrepRegex.hs)推导必要的字节条件，所有候选行仍由 DFA 验证。
- [System.FileView](../lib/System/FileView.hs) 在 POSIX 上为至少 512 KiB 的普通文件保留只读映射和描述符。正常扫描用 `pread` 按偏移读取到可复用的缓冲区，避免整份映射进入 RSS。[C 运行时](../rt/fileview.inc)只负责文件访问。搜索、分行、边界处理、匹配和输出都由 FastHs 完成。运行时将文件描述符元数据与缓冲区分开，启动时无需访问每个缓冲区。
- 单线程计数和文本输出使用 128 KiB 窗口。每次处理到最后一个完整行，下一次从未完成行的开头继续。`-j` 只并行计数，每批至多 2048 个 56 KiB 区间。每个线程复用 60 KiB 栈缓冲区，向前借一个字节并向后多读至多 1023 字节。一行只归首字节所在区间。MIR 检查回调的只读限制、返回类型和栈帧预算。
- 内存结论只覆盖已测输入。超出窗口或前瞻范围的长行可能直接访问原映射。此时 RSS 可以升高。文件借用期间须保持稳定，并发截短可能触发总线错误。标准输入仍读到 EOF，Windows 仍使用区域副本。更多线程、更大正则或更多输出也可能提高 RSS。

## 编译、使用及复现

下列命令在仓库根目录运行。测试脚本面向支持 x86-64-v3 的 Linux，需要 Python 3.9+、Git 和 GNU `/usr/bin/time`。

```sh
make bin/fhs rt/fastrt.o rt/parallel.o
# 若系统已安装 musl-dev，可跳过括号内的命令。Ubuntu x86-64 可在本地解包。
(
  set -eu
  mkdir -p bench/build/grep/sysroot
  cd bench/build/grep/sysroot
  apt-get download musl-dev
  dpkg-deb -x musl-dev_*_amd64.deb .
)
python3 bench/grep.py --libc musl --self-test
bench/build/grep/fhgrep -Fn withRegion lib/FastPrelude.hs
bench/build/grep/fhgrep -j 4 -c '^(data|type|newtype) [A-Z]' src/Main.hs
printf 'Alpha\nalpha alpha\n' | bench/build/grep/fhgrep -Fic alpha
```

支持 `-FivwxnclqHI`、`--include-zero` 和 `-j 1..64`。输入可为一个或多个普通文件，借用期间请保持内容和长度不变。省略文件或使用 `-` 时读取标准输入到 EOF，扩容时新旧缓冲区共用 800 MiB 区域，建议输入小于 256 MiB。正则子集支持 ASCII 模式、分组、分支、字符类与范围、`.`、`^`、`$`、`*+?`、`\d`、`\w`、`\s`、`\r` 和 `\t`，限制为 1024 字节、63 个位置（含锚点）和 254 个 DFA 状态。字面量模式不受这些正则限制。

可使用已有的 `--bgrep PATH`。复现表中版本时，从[官方发布目录的校验清单](https://blood-lang.org/releases/bgrep/v0.1.7/SHA256SUMS.txt)核对下载包，仅解压到构建目录。

```sh
(
  set -eu
  mkdir -p bench/build/grep
  cd bench/build/grep
  archive=bgrep-0.1.7-linux-x86_64.tar.gz
  curl --proto '=https' -fsSLO "https://blood-lang.org/releases/bgrep/v0.1.7/$archive"
  echo "586cddd2dbc54117ced66a79bc00991a5af8ebf37966ae2d01c52ecd222769fe  $archive" | sha256sum -c -
  tar -xzf "$archive" bgrep
  ./bgrep --version
)
python3 bench/grep.py --libc musl --bgrep bench/build/grep/bgrep --check-only
python3 bench/grep.py --libc musl --bgrep bench/build/grep/bgrep --rev eaad7ab --mib 64 --warmups 2 --runs 24 --max-ratio 1.0 --max-rss-kib 673
```

`--self-test` 只与 Python 对照，`--check-only` 同时检查 bgrep。完整运行写入 `bench/build/grep/results.json`。`--rev` 只固定语料，不切换当前编译器。若保留了本轮优化之前的二进制，可追加 `--baseline bench/build/grep/rss-base/fhgrep` 复现三方轮换。上版二进制是本地构建产物，仓库不分发。

`--libc musl` 要求静态链接 musl。默认优先使用本地或系统安装的 musl-dev，缺少时回退到系统库。`--libc system` 可单独测试普通构建，其启动 RSS 在本机已超过上限。编译器默认链接行为未变。

`--max-ratio 1.0` 要求每项中位耗时均不高于 bgrep。`--max-rss-kib 673` 同时启用独立的 Linux RSS 采样，检查 GNU time 及逐页采样两种读数。任一项超出阈值会先保存原始数据，再以非零状态退出。只需采样可用 `--smaps`。
