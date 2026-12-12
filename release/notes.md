**FastHs v0.3.0-rc.1 是公开候选版。** [P0 生产验收](https://github.com/longlongyang/FastHs/blob/v0.3.0-rc.1/qa/README.md)仍待完成，包括完整的跨平台验证、分片语料检查和连续 168 小时运行。

### 本版变化

- 用 FastHs 实现了 [fhgrep](https://github.com/longlongyang/FastHs/blob/v0.3.0-rc.1/bench/fasths/grep.hs)，支持固定字符串、ASCII 正则子集、行号输出和并行计数。
- 新增 `Data.ByteScan` 和 `System.FileView`。LLVM 后端生成带边界检查的 SIMD 字节扫描。MIR 检查并行回调的只读限制和栈帧预算。
- 更新自举种子。`fhs`、`fhsi`、`fhsfmt` 和 `fhsls` 现在通过 `--version` 报告同一版本。

### 测试与性能

Linux 本地自举检查通过，293 项回归测试通过。201 组共同用例与 bgrep 0.1.7 和 Python 参考实现核对通过。

在一台 i7-9750H 的 WSL2 主机上，20 个共同字节搜索场景中，fhgrep 的中位耗时均低于 bgrep 0.1.7。每项预热 2 次，计时 24 次，校验完整输出和退出码。与优化前的本地 FastHs 构建相比，整套测试中最高的 Linux RSS 采样值从 67,548 KiB 降至 456 KiB，约为原来的 1/148。旧版动态链接系统库，新版静态链接 musl。

[测试方法和全部结果](https://github.com/longlongyang/FastHs/blob/v0.3.0-rc.1/bench/grep.md)包含适用范围和已知差异。上述数据只覆盖指定的共同功能和输入。fhgrep 暂不支持目录递归、Unicode 折叠和 PCRE2。请保持搜索中的文件稳定，超长行和标准输入可能使用更多内存。

### 下载和运行

工具链包面向 Linux x86-64，构建环境为 Ubuntu 24.04。编译程序需要 Clang 18 或更新版本。请保留解压后的目录结构。独立的 fhgrep 包需要支持 x86-64-v3 的 Linux 机器。

```sh
# 下载两个压缩包、grep-results.json 和 SHA256SUMS 后校验
sha256sum -c SHA256SUMS
tar -xzf FastHs-0.3.0-rc.1-linux-x86_64.tar.gz
tar -xzf fhgrep-0.3.0-rc.1-linux-x86_64-v3.tar.gz
./FastHs-0.3.0-rc.1-linux-x86_64/bin/fhs --version
printf 'Alpha\nalpha alpha\n' | ./fhgrep-0.3.0-rc.1-linux-x86_64-v3/fhgrep -Fic alpha
```

最后一条命令应输出 `2`。[从源码构建](https://github.com/longlongyang/FastHs/blob/v0.3.0-rc.1/README.zh-CN.md)也适用于 macOS 和 Windows。
