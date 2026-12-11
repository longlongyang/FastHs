[English](BOOTSTRAP.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 自举指南与不动点验证

## 1. 自举架构与种子文件

FastHs 已实现**完全自举**。仓库中的确定性 LLVM IR 种子文件 `bootstrap/fhs.ll.gz` 由 stage2 的不动点产物经 `gzip -9 -n` 压缩生成，大小为 2.03 MiB（2,132,039 字节）。四个原生目标共用这一份种子。

三阶段自举流程：

```mermaid
flowchart LR
    Seed["bootstrap/fhs.ll.gz + rt/fastrt.c"] -->|"clang -O1"| Fhs0["bin/fhs0 (stage1 种子)"]
    Fhs0 -->|"编译 src/Main.hs"| Fhs["bin/fhs + bin/fhs.ll (stage2)"]
    Fhs -->|"编译 src/Main.hs -S"| Fhs3["build/fhs-stage3.ll (stage3)"]
    Fhs -.->|"cmp 逐字节比对"| Fhs3
    Seed -.->|"cmp 与种子比对"| Fhs
```

## 2. 构建与验证命令

Linux 和 macOS 使用 `make` 构建，`make bootstrap-check test` 验证不动点并运行测试。Windows x64 在 PowerShell 中运行以下命令。省略 `-Check -Test` 可只构建编译器。

```powershell
.\bootstrap\build.ps1 -Check -Test
```

所有平台均从仓库根目录以相同的相对路径编译 `src/Main.hs`，并以二进制模式写入 LLVM IR。Windows 下的 `bootstrap\build.ps1` 自动发现 LLVM `clang.exe`、Visual Studio（含 Insiders/Build Tools）及 Windows SDK，并预编译 `rt/fastrt.o` 和 `rt/parallel.o`，无需 MSYS2 或预先打开开发者命令行；`fhs` 也会自动从可执行文件所在目录定位 `lib/` 与 `rt/`。[平台工具链](../README.zh-CN.md#快速开始)

## 3. 不动点

Linux x86-64、Windows x64、macOS arm64 和 macOS x86-64 均将解压后的种子、`bin/fhs.ll` 和 `build/fhs-stage3.ll` 逐字节比对。三份文件各为 17,871,091 字节，SHA-256 均为

```text
da58d6ba9086f7ab91b3e65d3d6abc960ac80cfb0e5b839a281d36b3ca56f5b8
```

## 4. 修改源码后更新种子（`update-seed`）

当你修改了 `src/` 或 `lib/FastPrelude.hs` 并希望更新仓库中的 `bootstrap/fhs.ll.gz` 时：

```sh
make clean
make                   # 用旧种子 bin/fhs0 编译出新版 bin/fhs
make update-seed       # 用新版 bin/fhs 编译 stage3；若涉及 IR 变动需再迭代一轮至不动点
make clean && make && make bootstrap-check && make test
```

> 注：如果源码改动改变了生成的 IR（导致旧种子编译出的 `bin/fhs.ll` 与新版编译出的 `build/fhs-stage3.ll` 不同），先用 `bin/fhs` 编译出新的 `bin/fhs2`，验证 `bin/fhs2` 与 `fhs3` 达到不动点后，再将 `fhs2.ll` 压缩写入 `bootstrap/fhs.ll.gz` 并运行 `make clean && make && make bootstrap-check`。

## 5. 演进历史与前端替换说明

- **引入 `deriving`** 时，先用上一版种子及其配套的 `FastPrelude` 编译出能解析新语法的编译器，再用它读取新版 `FastPrelude`、重新编译自身并比对不动点。当前种子可以直接编译库中的派生声明。
- **Stage0 原型（标签 `stage0-microhs`）**：FastHs 的首个可用版本（stage0）直接复用 MicroHs 的词法/语法解析器与类型检查器，将其输出桥接到 FastHs 的 `Core -> Spec -> Mir -> MirCheck -> LLVM` 后端。历史代码完整保存在 Git 标签 `stage0-microhs` 中，便于追溯与对比。
- **关于替换 MicroHs 前端的说明**：由于删除 MicroHs 并实现完全自举，FastHs 必须用自身方言实现独立的前端（`Lexer`、`Layout`、`Parser`、`Loader`、`Rename`、`Desugar`、`Types`、`Infer`），因此自举版**必然替换了 MicroHs 原有的解析器与类型检查器前端**，不再复用 MicroHs 代码，同时完整保留了方言 v0.2 语义、类型推导、ADT、模式匹配、泛型与静态高阶函数特化。
