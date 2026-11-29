# FastHs: 严格求值、无堆分配、无追踪 GC 的 Haskell 方言编译器

FastHs 基于 [augustss/MicroHs](https://github.com/augustss/MicroHs) 构建，复用 MicroHs 的词法/语法解析器（`MicroHs.Parse`）与类型检查器（`MicroHs.TypeCheck`），绕过原组合子图归约运行时，通过**编译期单态化 + 静态闭包消除 → 带类型与存储信息的 MIR + 静态安全校验 → LLVM IR → 零分配极简运行库**编译为原生可执行文件。

> 注：无通用堆分配、无追踪 GC 约束适用于**生成的目标程序及其运行库调用链**，不限制编译器自身（编译器由 MicroHs 自举构建）。

## 1. 编译管线

```mermaid
flowchart LR
    Src["Haskell 源码 (.hs)"] --> Load["FastHs.Load\n复用 MicroHs Parse + TypeCheck\n注入 FastPrelude / 拒绝不支持语法"]
    Load --> Core["FastHs.Ty + FastHs.Core\n类型同义词/newtype 擦除\n按需转换为 Core + 局部单态推理"]
    Core --> Spec["FastHs.Spec\n单态化 + 静态闭包消除\nη-展开 / 逃逸与递归数据拦截"]
    Spec --> Mir["FastHs.Mir\n降级为 MIR（存储类/ABI）\n标量自尾递归 → SLoop"]
    Mir --> Check["FastHs.MirCheck\nR1–R7 静态校验\n(-O0 也强制执行，不过即报错)"]
    Check --> LLVM["FastHs.LLVM\n生成 LLVM 18 文本 IR (.ll)"]
    LLVM --> Clang["clang + fastrt/fastrt.c\n仅依赖 read/write/_exit\n产出零堆分配本机程序"]
```

核心源码布局（全部新增于 `MicroHs/` 内，不修改原 MicroHs 模块）：

- `src/FastHs/Main.hs`：CLI 驱动、管线调度、`clang` 调用、`--selftest-mircheck` 及各阶段 dump 选项（`--dump-tc`、`--dump-core`、`--dump-first`、`--dump-mir`）
- `src/FastHs/Load.hs`：独立模块加载器（复用 `MicroHs.Parse.parseDie` 与 `MicroHs.TypeCheck.typeCheck`），自动注入 `FastPrelude`，屏蔽自动 `Typeable` 派生并在前端拒绝 `class`/`instance`/`deriving`/`foreign`/record 语法/字符串与列表字面量
- `src/FastHs/Ty.hs`：`Ty` 类型系统、`EType -> Ty`（展开 `type` 同义词并擦除 `newtype`）、合一器、`MTy` 与布局大小计算
- `src/FastHs/Core.hs`：全局符号表（惰性签名转换）、`Expr -> Core` 转换、`stronglyConnComp` 局部绑定依赖分层、顺序模式匹配编译器、局部单态类型推理与 zonking
- `src/FastHs/Spec.hs`：全程序单态化、编译期静态闭包消除、函数值 η-展开、`&&`/`||` 短路特化、非法逃逸/无限特化/递归数据类型静态拒绝
- `src/FastHs/Mir.hs`：带类型与存储类信息的结构化 MIR、`FExp -> MIR` 降级、标量自尾递归转 `SLoop`/`SContinue` 循环、MIR 打印器
- `src/FastHs/MirCheck.hs`：R1–R7 静态安全校验器与 `--selftest-mircheck`（5 项负例自检）
- `src/FastHs/LLVM.hs`：MIR → LLVM 18 文本 IR（opaque pointer `ptr`、flat 结构体布局、`quot`/`rem` 内联除零与溢出守卫）
- `fastlib/FastPrelude.hs`：方言标准库（64 位 `Int`、`Bool`、`World`、`newtype IO a = IO (World -> a)`、`printInt`/`readInt` 等）
- `fastrt/fastrt.c`：极简零分配 C 运行库（静态 8 KiB 输出缓冲 + 4 KiB 输入缓冲，仅调用 `read`/`write`/`_exit`，无 `malloc`/stdio）
- `Makefile.fasths`：构建与测试入口
- `fasttests/`：覆盖正确性、静态拒绝、运行时陷阱与零分配符号校验的完整测试集

## 2. 方言语义

1. **严格求值（Call-by-Value）**：
   - 函数实参在调用前按从左到右顺序严格求值。
   - `let`/`where` 局部绑定按依赖拓扑序积极求值，即使结果未被使用（副作用如 `>>` 依赖此语义）。
   - `case` 审查表达式（scrutinee）总是严格求值。
2. **`&&` 与 `||` 短路**：
   - 当语法上直接饱和应用于 2 个实参时，`FastHs.Spec` 将其特化为条件分支 `FIf`（短路求值，例如 `x /= 0 && 10 \`quot\` x > 1` 在 `x == 0` 时不会触发除零）。
   - 作为一等函数值传递时按普通严格函数处理。
3. **整数与算术语义**：
   - `Int` 为 64 位补码环绕整数（`add`/`sub`/`mul` 不带 `nsw`）。
   - `quot`/`rem` 在除数为 0 时触发运行时陷阱 `"divide by zero"`；`minBound \`quot\` (-1)` 触发 `"arithmetic overflow"`；`x \`rem\` (-1)` 直接返回 `0`（避免 LLVM `srem` UB）。
4. **静态函数值与闭包消除**：
   - 所有函数在编译期按类型全元数 η-展开。
   - 偏应用在参数饱和前不执行计算（无 thunk 共享）。
   - 局部 lambda 与局部递归函数捕获的自由变量直接转换为目标函数的普通参数，运行时不存在堆上闭包对象。
5. **IO 模型**：
   - `data World = World` 与 `newtype IO a = IO (World -> a)`；由于 `newtype` 在类型阶段完全擦除，`IO a` 等价于 `World -> a`，副作用在应用 `World` 令牌时顺序执行。

## 3. 支持与明确拒绝的特性

### M1 已支持
- 64 位 `Int`、`Bool`、`()`、多元元组
- 非递归定长 ADT（含参数化多态 ADT，编译期按单态布局展开）、嵌套模式匹配、守卫、视图/字面量模式
- 顶层与局部函数、自递归与互递归函数（标量自尾递归自动降级为 `SLoop` 循环）
- 顶层泛型函数（单态化特化）
- 可静态特化的高阶函数（含局部 lambda 捕获运行时值、局部递归捕获运行时值、动态条件选择函数如 `if n > 0 then inc else dec`、返回 lambda 的工厂函数如 `mkAdder n = \x -> x + n`）
- `do` 语法块、`printInt`、`readInt`

### M1 明确拒绝（编译期直接报错，绝不回退堆/GC）

| 不支持特性 | 报错信息关键字 |
|---|---|
| 递归数据类型（如 `data List = Nil \| Cons Int List`） | `recursive data type '...' requires region/pool allocation, which is not supported yet` |
| 函数值逃逸进 ADT / 元组 | `function value escapes into data` |
| 递归调用导致闭包结构或类型无限增长 | `unbounded specialization of '...'` |
| 栈帧超出容量上限（`--max-frame=N`） | `stack frame of ... needs N bytes, which exceeds the stack frame limit L` |
| 字符串 / 字符 / 浮点 / ByteString 字面量 | `string literals are not supported` / `char literals are not supported` / `floating-point literals are not supported` |
| 列表语法 `[...]` | `lists are not supported (recursive data needs region allocation)` |
| Type class / instance | `type classes are not supported` |
| `deriving` 子句（除 `deriving ()`） | `deriving is not supported` |
| Record 语法（`data P = P { x :: Int }`） | `record syntax is not supported (use positional constructor fields)` |
| `foreign import/export` | `foreign declarations are not supported` |
| 惰性模式 `~p`（变量/通配符除外） | `lazy patterns (~p) are not supported` |
| 局部递归非函数值绑定（`let x = x + 1`） | `recursive value bindings are not supported` |
| 局部多态绑定以不同类型复用 | `type inference failed (polymorphic local bindings are not supported; move them to top level)` |
| 显式 `import Prelude`（非 `import qualified Prelude()`） | `FastHs has no standard Prelude; use FastPrelude` |
| 不在支持表中的 `_primitive` | `primitive '...' is not supported by the FastHs backend` |

## 4. 静态闭包消除机制

在 `FastHs.Spec` 中，所有函数值在编译期表示为静态闭包 `Clo Head [Val]`（不会落入 MIR 或运行时）：

1. **闭包头（`Head`）**：顶层函数 `HGlobal`、构造器 `HCon`、原语 `HPrim`、或局部 lambda/局部互递归组 `HLam LamGroup idx outerTys capturedEnv`。
2. **动态函数表达式 η-展开**：对于函数类型的 `if`/`case`/`let`/`letrec`/`trap`（如 `if n > 0 then inc else dec`），`transVal` 将其包装为带负编号 `uid` 的 `CLam`，自动捕获其中引用的运行时变量。
3. **特化实例键（Instance Key）**：
   - `key = keyHead h ++ "|" ++ concatMap shapeVal vs`
   - 所有一阶原子值（含字面量）统一按其单态类型 `MTy` 抽象为 `a(ty);`，确保同一函数以不同运行时整数调用共享同一份生成函数；高阶函数实参则将其静态闭包结构编码进键中。
   - **先注册、后翻译函数体**：支持顶层与局部递归/互递归函数在同形调用时直接命中缓存，生成普通 `FCall`（无需内联）。
   - **捕获展平**：`freshenHead`/`freshenVal` 与 `leavesHead`/`leavesVal` 按严格一致的遍历顺序（先捕获环境、后实参）将所有原子叶节点提取为普通函数形参与调用实参。
4. **终止性防线**：每个 `Head` 最多允许 `200` 个特化实例、总实例数上限 `2000`、闭包/类型嵌套深度上限 `30`，超出即报 `unbounded specialization`。

## 5. MIR 规范与静态校验（R1–R7）

### 类型与内存布局
- `MTy` 仅包含一阶值类型：`MInt`（`i64`）、`MBool`（`i1`）、`MUnit`（`i8`）、`MData Int`（定长聚合布局 `%L<n>`）。**MIR 类型系统中不存在通用指针类型。**
- 聚合布局采用 **flat 非重叠结构体**：`%L<n> = type { i64 <tag>, <con0 fields...>, <con1 fields...>, ... }`，嵌套定长 ADT 按值内嵌，并在构造前以 `zeroinitializer` 清零。

### 存储类与调用约定（ABI）
- `SReg`：函数栈帧内的标量局部单元
- `SSlot`：函数栈帧内的定长聚合槽位（入口块静态 `alloca`，无动态 `alloca`）
- `SParamVal`：按值传入的标量参数（只读）
- `SParamRef`：按只读借用指针传入的聚合参数（`ptr`，禁止写入）
- **聚合返回值**：通过调用者提供的预分配输出槽（首个隐式参数 `ptr %out`）写回，函数返回 `void`。
- **标量自尾递归**：当函数全部参数均为标量且尾位置存在自调用时，降级为 `SLoop` + 临时变量并行更新 + `SContinue`，在 `-O0` 下也保证 O(1) 栈空间。

### MirCheck 校验规则（`-O0` 与 `-O2` 均强制执行）
- **R1（类型一致性）**：校验所有原语、函数调用、构造器、字段访问、分支条件、`switch` 与返回值的类型和元数。
- **R2（存储类与不可变性）**：标量绑定 `SReg`/`SParamVal`，聚合绑定 `SSlot`/`SParamRef`；禁止 `SSet` 写入任何参数（含 `SParamRef` 借用参数）。
- **R3（确定性初始化）**：结构化数据流分析（`if`/`switch` 取交集，已终止分支为 $\top$），禁止读取未初始化局部变量。
- **R4（控制流完备性）**：每条路径必须以 `SReturn`/`STrap`/`SContinue` 终止，禁止终止语句后出现死代码，禁止 `SLoop` 穿透或循环外 `SContinue`。
- **R5（聚合无别名冲突）**：写入聚合 `SSlot` 时，目标槽位不得与右值操作数（如调用实参）别名重合。
- **R6（栈帧容量静态检查）**：保守累加函数内所有局部槽位字节数（每个标量/tag 计 8 字节，聚合递归求和），超出 `--max-frame`（默认 `65536` 字节）立即编译报错。
- **R7（引用不逃逸）**：`MTy` 无指针类型，`SSlot`/`SParamRef` 地址仅用于同帧 `RTag`/`RField`、按值拷贝、只读借用传参和调用者输出槽写回，无法逃逸出栈帧。

## 6. 构建、运行与测试命令

在 `MicroHs/` 目录下执行：

```sh
# 1. 构建引导 MicroHs 编译器和 FastHs 编译器 (bin/fhs)
make bin/mhs && make -f Makefile.fasths bin/fhs

# 2. 编译并运行含运行时捕获 lambda 的示例程序（输入 5）
FASTHS_DIR=$PWD bin/fhs -O2 fasttests/ok/lambda.hs -o /tmp/lam && echo 5 | /tmp/lam

# 3. 导出各阶段中间表示（--dump-tc / --dump-core / --dump-first / --dump-mir）
FASTHS_DIR=$PWD bin/fhs -O2 -S --dump-mir fasttests/ok/lambda.hs -o /tmp/lam.ll

# 4. 运行 MirCheck 自检
FASTHS_DIR=$PWD bin/fhs --selftest-mircheck

# 5. 运行完整测试套件（含 -O0/-O2 正确性、非法逃逸拒绝、运行时陷阱与无分配符号校验）
make -f Makefile.fasths fasttest
```

CLI 选项一览：
```
fhs [-iDIR]... [-o OUT] [-O0|-O1|-O2] [-S] [--max-frame=N]
    [--dump-tc|--dump-core|--dump-first|--dump-mir] [--selftest-mircheck]
    FILE.hs|Module
```

## 7. 测试结果

`make -f Makefile.fasths fasttest` 结果：**29 passed, 0 failed**：
- `selftest-mircheck`：5/5 手工构造非法 MIR（R2/R3/R4/R5/R6）全部按预期拒绝
- `ok/`（`-O0` 与 `-O2` 双级别）：`arith`、`bool`、`data`、`fun`、`io`、`lambda`、`tailrec`（1..10,000,000 累加在 `-O0` 下无栈溢出）全部通过
- `err/`：`escape_data`、`escape_tuple`、`escape_grow`、`recursive_data`、`frame`（`--max-frame=16`）、`record`、`string`、`class` 全部按预期编译报错
- `rt/`（`-O0` 与 `-O2`）：`divzero`（`divide by zero`）、`overflow`（`arithmetic overflow`）全部以退出码 1 触发预期陷阱
- 无分配校验：
  - 所有生成 `.ll` 的 `declare` 仅包含 `@fast_rt_*`（或 `@llvm.*`）
  - `nm -D --undefined-only` 检查 `lambda` 可执行文件无 `malloc`/`calloc`/`realloc`/`free`/`mmap`/`sbrk`/`brk`/`memalign`/`aligned_alloc`/`valloc`/`_Zn*`
  - `nm -u fastrt.o` 仅包含 `_exit`、`read`、`write`

## 8. 已知限制

1. **尚无 Region / 对象池**：不支持递归数据类型（链表、树等）及依赖动态分配的列表/字符串。
2. **不支持 Type class 与 `deriving`**（以及 `record` 语法，因 MicroHs 的 `HasField` 依赖 `Mhs.Builtin`）。
3. **模式匹配编译器存在回退分支复制**：多构造器嵌套失败路径会展开后继行，暂未引入 join point。
4. **偏应用无计算共享**：偏应用参数饱和前不会缓存中间工作。
5. **`where` 绑定积极求值**：守卫方程中的 `where` 绑定在模式匹配成功后即求值。
6. **Flat 非重叠 ADT 布局**：不同构造器字段顺序平铺而非 union 复用空间，栈槽偏保守。
7. **非自尾递归栈深度未静态上界化**：标量自尾递归已降级为 O(1) 栈循环，但一般递归与互递归仍使用本机调用栈。
8. **运行时目录与编译速度**：`bin/fhs` 通过环境变量 `FASTHS_DIR`（默认 `.`）定位 `fastlib/`、`lib/` 与 `fastrt/`；由 MicroHs 解释执行的编译器自身编译速度慢于 GHC 原生二进制（配合 `-C` 缓存增量构建约 16–21 秒）。

## 9. 后续路线图

1. **调用者提供预分配区域（Region）与对象池（Pool）**：引入显式区域参数与容量/生命周期静态检查，支持受控递归数据结构与长期共享状态对象。
2. **静态字典特化**：在保持零堆分配前提下支持可静态消解的 Type class 与派生实例。
3. **Join points 与 Tagged-Union 布局**：消除模式匹配回退代码复制，并以重叠 union 布局压缩聚合栈槽占用。
4. **互递归/一般调用图栈深度静态分析**：结合调用图无环段与尾调用循环为实时/嵌入式目标提供全局栈空间上界证明。
