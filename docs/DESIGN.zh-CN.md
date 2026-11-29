[English](DESIGN.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 编译器与运行时设计

## 1. 编译流水线

FastHs 自举编译器由 `src/Main.hs` 与 `src/Fhs/` 下的模块组成。

```mermaid
flowchart LR
    Src["源代码 (.hs)"] --> Lex["Lexer + Layout"]
    Lex --> Parse["Parser (AST)"]
    Parse --> Load["Loader (模块拓扑)"]
    Load --> Ren["Rename (作用域与优先级)"]
    Ren --> Des["Desugar (模式匹配/SCC)"]
    Des --> Inf["Infer (SCC HM 推导)"]
    Inf --> Spec["Spec (静态特化/消闭包)"]
    Spec --> Mir["Mir (存储类/尾调用循环)"]
    Mir --> Chk["MirCheck (R1-R10 验证)"]
    Chk --> LL["LLVM (流式写 .ll)"]
    LL --> Clang["clang + rt/fastrt.c"]
    Clang --> Bin["原生可执行文件"]
```

各阶段职责：

1. **词法与缩进布局（`Fhs.Lexer`、`Fhs.Layout`）** 保留小数和科学计数法字面量的原文，供确定精度后舍入，区分字符编码和数值字面量，并实现 Haskell 2010 缩进布局规则。
2. **语法分析（`Fhs.Syntax`、`Fhs.Parser`）** 解析类、实例和带约束的类型签名，并保留运算符链供后续按优先级重组。
3. **模块加载与重命名（`Fhs.Loader`、`Fhs.Rename`）**：按导入依赖拓扑加载模块，隐式注入 `FastPrelude`，通过调度场算法（shunting-yard）按优先级重组表达式与模式运算符，并区分局部与规范化全局名。
4. **核心降级（`Fhs.Desugar`）**：
   - `Fhs.Derive` 将已解析类名的 `deriving` 子句展开成普通实例方法。不同派生方法可共享同一个构造子编号函数。
   - 将 `do`、运算符节、守卫、列表与元组降级为 Core AST；
   - 通过 Kosaraju 强连通分量（`stronglyConnCompInt`）自动标记递归装箱数据类型，并对局部 `let`/`where` 做依赖分组（拒绝递归非函数值）；
   - 顺序模式匹配编译器引入**连接点（join-point）共享**：当一行模式的失败点数 > 1 且剩余回退分支超过 40 个 AST 节点时，生成局部连接点 `let $fail = \($u :: ()) -> tail`，将多行嵌套模式编译复杂度从指数级降至线性级；同时保留小回退分支内联，确保简单尾递归循环仍能降级为 `SLoop`。
5. **类型推导（`Fhs.Types`、`Fhs.Classes`、`Fhs.Infer`）** 根据实例签名检查每个方法体，在顶层绑定组泛化前利用实例和超类声明化简约束。局部绑定保持单态。
   - 编译器先收集全部实例头，再从空的派生上下文开始，反复化简字段与超类的约束，直到没有新的约束。这样可以处理互相递归的类型，以及手写实例对字段参数的具体要求。
6. **静态闭包消除与单态化（`Fhs.Spec`）**：
   - 从 `main` 开始，根据具体类型选中方法的实例实现或默认实现。该函数进入已有的特化缓存，方法作为高阶参数传递时也走同一路径。
   - 带派生实例的 `newtype` 保留类型身份直到选定实例。构造与模式匹配直接使用唯一字段，MIR 沿用字段的布局和区域属性。
   - 选中内置的 `Float` 或 `Double` 实例后，将十进制字面量一次舍入到对应精度。MIR 保存位宽和精确位模式，LLVM 输出带类型的常量、算术指令及 IEEE 比较指令。
   - 维护编译期值 `Val = VAtom Atom | VClo Clo`，采用直接风格（无嵌套递归 CPS 闭包）进行特化与记忆化（`StrMap` 索引）；
   - 将局部 lambda 与局部递归函数组（`LamGroup`）提升为顶层一阶函数，捕获变量展平为普通参数；
   - 对 `FastPrelude.$` 与 `FastPrelude.withRegion` 做语法级扁平化与 η-展开，确保 `withRegion` 内部体在 `inRegion = True` 上下文中求值；
   - 强制检查函数逃逸、区域分配合法性、区域返回值区域无关性、`Ref` 内容区域无关性以及特化上界（单头 5000、总实例 1,000,000、形状/类型深度 30）。
7. **带存储类的 MIR（`Fhs.Mir`）**：显式区分 4 种存储类 `SReg`（标量寄存器/alloca 槽）、`SSlot`（非装箱聚合栈槽）、`SParamVal`（按值标量参数）与 `SParamRef`（按只读指针借用的聚合参数）；将满足纯标量参数条件的自尾递归函数转换为 `SLoop`/`SContinue`。
8. **MIR 静态安全验证器（`Fhs.MirCheck`）**：在 `-O0` 与 `-O2` 下均强制执行 R1–R10 规则，未通过则直接编译失败（内置 `--selftest-mircheck` 7/7 负例自检）。
9. **流式 LLVM IR 生成（`Fhs.LLVM`）**：按函数逐条写入输出文件描述符（`hPutStrLn`），不在内存中拼接整模块字符串；使用确定性计数器与 `StrMap` + 插入顺序列表确保输出完全确定性（支持自举不动点）。

## 2. MIR 安全规则（R1–R10）

| 规则 | 含义 |
|---|---|
| **R1** | 所有变量与操作数类型有效，存储类与标量/聚合属性严格匹配。 |
| **R2** | 禁止向参数（`SParamVal`/`SParamRef`）写入。 |
| **R3** | 路径敏感初始化检查：读取任何变量前必须在所有可达路径上已赋值。 |
| **R4** | 所有执行路径必须以 `SReturn`、`STrap`、`SPanic`、`SExit`、`SContinue` 或 `SLoop` 终结，禁止控制流落空或终结后不可达语句。 |
| **R5** | 非装箱聚合目标写入（`SSet`）不得与右值操作数发生别名冲突。 |
| **R6** | 单函数局部栈帧总字节数不得超过 `--max-frame`（默认 65536 字节）。 |
| **R7** | 所有 `RPrim`、`RCall`、`RCon`、`RField`、`RTag` 的参数类型、数量、标签与返回类型严格匹配。 |
| **R8** | 区域分配指令（`RAlloc`、分配型原语、调用带 `inRegion` 标记的函数）仅允许在活动区域上下文中执行。 |
| **R9** | `SRegion` 结果变量类型必须区域无关；`SRegion` 体内禁止 `SReturn`/`SContinue`；离开 `SRegion` 后体内定义的全部局部变量出作用域，仅结果变量存活。 |
| **R10** | `Ref` 构造、读取与写入的元素类型必须区域无关，防止悬空引用。 |

## 3. 区域模型、ABI 与零堆运行时

- **静态池与 LIFO 区域（`rt/fastrt.c`）**：
  - 全部动态分配来自全局 `.bss` 静态数组 `static uint8_t fast_pool[FAST_POOL_SIZE]`（默认 1 GiB，可通过 `--pool=BYTES` 调整；≥ 2 GiB 时编译器自动传递 `-mcmodel=medium -no-pie`）。未触碰的虚拟页不占用物理内存（RSS）。
  - 区域栈最大深度 256，8 字节对齐 bump 指针分配，`region_exit` O(1) 复位水位线；溢出即输出诊断并以退出码 1 终止。
- **数据布局与 ABI**：
  - `Int` -> `i64`，`Float` -> `float`，`Double` -> `double`，`Bool` -> `i1`，`()`/`World` -> `i8`，`Str` -> `{ ptr, i64 }`，`MBox`/`MRef` -> `ptr`，非装箱 ADT -> `%Ln = type { i64, ... }`（首个字段为构造子 tag）。
  - 跨 C 运行时边界时，`Str` 拆分为 `(ptr, i64)` 传入，返回 `Str` 通过调用方提供的 `FastStr *out` 指针写回，规避平台结构体传参 ABI 差异。
  - 非装箱聚合参数通过 `ptr` 只读借用传递，非装箱聚合返回值通过隐藏首参 `ptr %out` 写回调用方栈槽。
- **浮点数的文本转换**在编译器和运行时共用同一个十进制解析器。解析器用固定大小的栈缓冲区将输入与精确的二进制舍入中点比较。格式化选择能读回原值的最短有效数字，链接器会移除程序未使用的转换与输入输出函数。
- **无分配安全论证**：
  - `rt/fastrt.c` 不包含 `<stdlib.h>`/`<stdio.h>`，不使用任何堆分配器；`nm -u fastrt.o` 仅包含 11 个 POSIX 底层符号（`write`、`read`、`open`、`close`、`lseek`、`_exit`、`fork`、`execve`、`waitpid`、`environ`、`__errno_location`）。
  - 生成的 LLVM IR 仅允许声明 `@fast_rt_*` 与 `@llvm.*`；`tests/run.sh` 同时使用 `nm -D` 验证最终可执行文件不含任何 `malloc`/`free`/`mmap`/`sbrk`/C++ `operator new` 符号。
  - 由于闭包在 `Spec` 阶段被完全消除，区域生命周期与逃逸在 `Spec` 和 `MirCheck` 两阶段双重检查，且 `MirCheck` 在 `-O0` 下无条件执行，因此程序在关闭所有优化时同样满足无通用堆分配与内存安全保证。
