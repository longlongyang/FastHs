[English](BOOTSTRAP.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 自举指南与不动点验证

## 1. 自举架构与种子文件

FastHs 已实现**完全自举**。仓库中的确定性 LLVM IR 种子文件 `bootstrap/fhs.ll.gz` 由 stage2 的不动点产物经 `gzip -9 -n` 压缩生成，大小为 1.32 MiB。从种子构建编译器仅需 `clang`、`gzip` 与 `make`。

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

```sh
# 1. 从种子构建 bin/fhs0，再用 bin/fhs0 自举编译 bin/fhs
make

# 2. 不动点校验：用 bin/fhs 再次编译自身，逐字节比对 stage2、stage3 与种子
make bootstrap-check

# 3. 使用自举后的 bin/fhs 运行完整测试套件
make test

# 4. 运行基准测试（在无 MicroHs 环境下对比 FastHs 与 C -O2）
make bench

# 5. 清理构建产物
make clean
```

> **栈深度提示**：由于多分支嵌套模式匹配的连接点回退调用为普通函数调用而非循环，运行编译器时建议启用 `ulimit -s unlimited`（`Makefile` 配方已自动设置）。

## 3. 实测不动点证据

在 Linux x86-64（Intel Core i7-9750H，clang 18.1.3）上验证了种子及两轮自编译的结果。

- Stage2 生成 `10.55 MiB` 的 stage3 LLVM IR 用时 `1.45 s`（用户态 `0.78 s`，系统态 `0.64 s`），峰值 RSS 为 `1,278,352 KiB`。
- 编译并链接 stage2 的 `bin/fhs` 用时 `15.06 s`，生成的原生可执行文件大小为 `920 KiB`。
- **逐字节比对结果**：`cmp bin/fhs.ll build/fhs-stage3.ll` 与 `gzip -dc bootstrap/fhs.ll.gz | cmp - bin/fhs.ll` 均以退出码 0 通过。
- **不动点 SHA-256**：

```text
6c16eab886ed3728c3c253711122e9fe4c002976b7073284525cbcf0f71998a4  bin/fhs.ll
6c16eab886ed3728c3c253711122e9fe4c002976b7073284525cbcf0f71998a4  build/fhs-stage3.ll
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
