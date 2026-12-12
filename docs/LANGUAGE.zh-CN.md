[English](LANGUAGE.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 语言规范（方言 v0.2）

FastHs 是一门**严格求值（strict / call-by-value）、无通用堆分配、无追踪 GC** 的 Haskell 风格函数式语言。所有不满足静态无分配与区域安全约束的特性都会在编译期明确拒绝，绝不隐式退回堆分配或 GC。

## 1. 支持的语言特性

### 基础类型与字面量

- `Int`：64 位有符号整数（二补码），支持十进制、`0b...` 二进制、`0o...` 八进制与 `0x...` 十六进制字面量（支持任意精度整数字面量直接用于 `Integer`，定宽/浮点/C 标量类型在编译期零分配折叠），以及可选的 `_` 数值下划线分隔（`1_000_000`、`0b1010_0101`）。除法 `quot`/`rem` 在除零或 `INT64_MIN `quot` (-1)` 时触发确定性运行时陷阱。定宽有符号整数（`Int8`..`Int64`）与无符号整数（`Word`、`Word8`..`Word64`）位于 `Data.Int` 与 `Data.Word`；基于区域分配的任意精度 `Integer` 与有理数 `Ratio`/`Rational` 位于 `FastPrelude`、`Data.Integer` 与 `Data.Ratio`。
- `Float` 和 `Double` 分别对应 IEEE 754 binary32 和 binary64，支持十进制小数、下划线分隔与科学计数法。
- `Bool`：`False`、`True`；`&&` 与 `||` 为短路求值。
- `Char`：独立内置 Unicode 标量字符类型（运行时与 64 位标量同表示，零装箱开销，内置 `Eq`/`Ord`/`Enum`/`Bounded`/`Show`/`Read` 与 `ord`/`chr`）；支持 UTF-8 源码、Unicode 标识符与操作符（`α`、`⊕`）、文学 Haskell `.lhs` 文件（同时支持 Bird-track `>` 与 LaTeX `\begin{code}`/`\end{code}` 语法）以及完整的 Haskell 2010 转义序列（`'a'`、`'\n'`、`'\\'`、`'\x41'`、`'\o101'`、`'\^A'`、`'\NUL'`..`'\DEL'` 与十进制转义）。
- `Str`：不可变 UTF-8 字节切片 `{ ptr, i64 }`，带边界检查；字符串字面量存放在只读常量段。
- 单位与元组：`()` 以及任意元数 `(a, b, ...)`（非装箱栈/寄存器值类型），支持元组节 `(1,)`、`(,2)`、`(1,,3)`。

### 浮点数与数值推导

```haskell
half :: Fractional a => a -> a
half x = x / 2

main = do
  printFloat  (half 1.25e2)                 -- 62.5
  printDouble ((16777216.0 + 1) - 16777216.0) -- 1.0
  printFloat  ((16777216.0 + 1) - 16777216.0) -- 0.0
```

- 完整 Haskell 2010 数值类层次：`Num`（`+`、`-`、`*`、`negate`、`abs`、`signum`、`fromInteger :: Integer -> a`）、`Real`（`toRational`）、`Integral`（`quot`、`rem`、`div`、`mod`、`quotRem`、`divMod`、`toInteger`、`toInt`，以及 `fromIntegral`、`even`、`odd`、`gcd`、`lcm`、`^`、`^^`）、`Fractional`（`/`、`recip`、`fromRational`、`fromDecimal`）、`RealFrac`（`properFraction`、`truncate`、`floor`、`ceiling`、`round` 银行家舍入、`realToFrac`）、`Floating`（`pi`、原生 `@llvm.sqrt`，以及零 `libm` 依赖的纯 IEEE-754 `exp`/`log`/`sin`/`cos`/`tan`/`asin`/`acos`/`atan`/`sinh`/`cosh`/`tanh`/`asinh`/`acosh`/`atanh`/`**`/`logBase`）以及 `RealFloat`（`floatRadix`、`floatDigits`、`floatRange`、`decodeFloat`、`encodeFloat`、`exponent`、`significand`、`scaleFloat`、`isNaN`、`isInfinite`、`isDenormalized`、`isNegativeZero`、`isIEEE`、`atan2`）。
- 支持 Haskell 2010 模块级 `default (T1, ...)` 与 `default ()` 声明（省略时默认为 `(Int, Double)`）。顶层函数可以保留数值约束；定宽/浮点/C 标量类型上的整数字面量与 `fromIntegral`/`realToFrac` 均在编译期零分配折叠。
- 带小数点或指数的字面量（如 `3.14`、`-0.0`、`1e5`、`2.5E-3`）直接舍入到目标精度，中点取偶。小数点两侧、指数标记及其可选正负号之后都必须有数字。任意精度整数字面量可直接构造 `Integer`，用于定宽或浮点类型时在编译期折叠为定宽回绕或浮点常量。
- 浮点运算保留正负零，并支持次正规数、无穷和 NaN。与 NaN 比较时，`/=` 为真，`==` 和四个大小比较均为假。数值字面量模式使用 `==` 匹配。
- `floatToDouble` 与 `doubleToFloat` 显式转换精度。`truncateFloat` 和 `truncateDouble` 向零截断为 `Int`，对非有限值或超出 `Int` 范围的值报错。
- `readFloat`、`readDouble` 从标准输入按空白分隔读取数值。`printFloat`、`printDouble` 输出可按原精度读回的十进制文本并换行。`showFloat`、`showDouble` 返回 `Str`，需要在 `withRegion` 内调用。[完整示例](../tests/ok/float.hs)

### 代数数据类型、记录语法与递归装箱

- 支持 `data`（含空数据声明 `data Void`、空 `case x of {}` 与 Haskell 2010 数据类型上下文 `data Eq a => EqBox a = EqBox a`）、`newtype`（含数据类型上下文）与 `type` 类型别名及参数多态与高阶类型多态（`data Compose f g a = Compose (f (g a))`），支持 **Haskell 2010 记录语法**（`data P = P { px, py :: Int }`、自动生成字段访问器、记录构造、支持类型变化的多态记录更新、记录模式、`NamedFieldPuns`、`RecordWildCards` `..`、`newtype` 记录与 `deriving (Show, Read)` 记录格式化/解析）以及**中缀数据构造子**（`Expr :+: Expr`、``a `Con` b``）。记录构造中遗漏字段会在编译期报错（与严格求值语义一致）。
- 编译器通过对所有 `data` 声明的类型依赖图计算强连通分量（SCC）自动判断装箱性：
  - **非递归 ADT**（如 `Maybe a`、`Either a b`、`Ordering`、元组）：采用栈/寄存器值表示（`MData`），可在区域外自由构造与返回。
  - 用户声明的递归 ADT（如 `StrMap`、`IntMap` 和语法树）使用 `MBox`。无参构造子共享静态常量单元，带参构造子在当前区域中分配。
- 列表支持 `[]`、`(:)`、`[e1, e2, ...]`、有限区间 `[a..b]` 与 `[a,b..c]`（通过 `Enum` 实例）以及**列表推导式** `[e | p <- xs, let y = ..., cond]`（支持多生成器、可失败模式过滤，经 `foldl`/`snoc` 直接构建区域连续数组）。

### 列表存储与追加

`xs` 的类型始终是 `[a]`。有限区间、`map`、`filter` 和 `replicate` 将批量结果写入当前区域中的连续数组。已知输出长度时可以一次预留，未知长度从一个元素的容量开始。`snoc :: [a] -> a -> [a]` 在末尾追加元素，适合在循环中从 `[]` 构建列表。

```haskell
let xs = snoc (snoc [] 1) 2
    ys = snoc xs 3
    zs = snoc xs 4
-- xs == [1,2]，ys == [1,2,3]，zs == [1,2,4]
```

顺序追加时，容量满后申请两倍大的连续块，复制已有元素并追加。容量溢出或区域剩余空间不足时，程序输出 `region capacity exceeded`，以状态码 1 退出。旧块在区域结束时统一回收。`x : xs` 以 O(1) 共享尾部。数组上的 `tail` 和 `reverse` 只创建视图，`foldl` 按逻辑顺序访问元素。

### 函数、高阶函数与闭包消除

- 顶层声明支持多方程、**顶层模式绑定**（`(a, b) = (1, 2)`）、**模式守卫**（方程与 `case` 分支均支持 `| p <- e, let d, cond = rhs`）、`where` 子句、顶层与局部中缀优先级声明（`infix`/`infixl`/`infixr`）、**多态与带约束局部 `let`/`where` 绑定**（同时支持遵循 H2010 单态限制的自动泛化与带刚性类型变量检查的显式局部多态签名）、模式变量线性检查以及 Hindley-Milner 顶层类型推导（可省略顶层类型签名，按 SCC 自动泛化）。
- 支持高阶函数与捕获运行时参数的局部 lambda（`\x -> ...`）及局部递归函数（`let`/`where`）。
- 所有闭包在编译期通过静态特化（`Spec`）消除：捕获变量转为普通参数，不产生任何堆闭包对象。允许普通函数调用与递归，不要求全部内联；纯标量参数的自尾递归函数自动降级为 MIR 循环（`SLoop`/`SContinue`）。
- 支持表达式与模式上的类型注解 `(e :: T)`、可见类型应用（`read @Int`、`Left @_ @Int`）、操作符节 `(1 +)`、`(+ 1)`、元组节 `(1,)`、`(,2)`、`LambdaCase`（`\case`）、`MultiWayIf`（`if | ... -> ...`）、适用于任意 `Monad` 的泛型 `do` 语法糖（含可失败模式的 `fail` 降级）、`if/then/else`、`case ... of`、as-模式 `xs@(y:ys)` 与数值、字符、字符串字面量模式。传入 `-Wall` 可开启编译期模式完备性与冗余分支警告。

### 类型类、高阶类型与 Monad

```haskell
class Score a where
  score :: a -> Int

instance Score Int where
  score n = n

instance Score a => Score (Maybe a) where
  score Nothing  = 0
  score (Just x) = score x

twice :: Score a => a -> Int
twice x = score x + score x

main = printInt (twice (Just 21))
```

这个程序输出 `42`。编译器从 `main` 开始，生成 `twice (Maybe Int)`、`score (Maybe Int)` 和 `score Int` 的特化。重复调用复用已生成的函数。实例选择在编译期完成，运行时直接调用选中的方法。

- 支持**单参数与多参数类型类**、**函数依赖（`FunctionalDependencies`，如 `| s -> t`）**、**类型等式约束（`a ~ b`）**、**高阶类型变量与高阶类型构造子**及完整的编译期 Kind 推导与检查（`kind mismatch` 诊断）、**灵活上下文与灵活实例**（带深度上限的上下文归约）、默认方法、按返回类型分派、超类与顶层函数约束推导。
- 支持 **Rank-2 CPS 函数封装 `newtype`**（如 `newtype ParsecT s u m a = ParsecT { unParser :: forall b . ... -> m b }`）、内置 **CPP 预处理器**（`#if`/`#ifdef`/`#ifndef`/`#elif`/`#else`/`#endif`/`#define`/`#undef`/`#include`/`MIN_VERSION_base`、自动预定义宿主平台宏 `mingw32_HOST_OS`/`_WIN32`、`darwin_HOST_OS`/`__APPLE__`、`linux_HOST_OS`/`__linux__` 及 `-DNAME[=VAL]`）、**重载字符串字面量**（`IsString`，按上下文零开销解析为 `Str` 或 `[Char]`）以及 `deriving (Typeable, Data)` 标记派生。
- `FastPrelude` 与标准 `Prelude` 提供完整的现代 `base-4.13` 类型类层次：`Semigroup` -> `Monoid`、`Functor` -> `Applicative` -> `Alternative`/`Monad`/`MonadFail`/`MonadPlus`、`Foldable`、`Traversable`、标准 `Show`（`ShowS`/`showsPrec`/`showList`）与 `Read`（`ReadS`/`readsPrec`/`ReadPrec`/`lexP`）。泛型 `do` 语法适用于任意 `Monad`（包括封装函数的标称 `newtype` 如 `StateT`、`ReaderT`、`ParsecT`，全程零堆闭包），可失败的 `<-` 绑定自动降级为 `MonadFail.fail`。
- 所有实例方法都会经过类型检查，只有沿调用关系可达的方法才会生成 LLVM 定义。导入 `M ()` 可以只引入模块中的实例。
- 调用处缺少实例时，编译器报告 `no instance for`。同一类型类的两个实例头能匹配同一个类型时，编译器报告 `overlapping instances for`。[高阶类型与 Monad 示例](../tests/ok/hkt_monad.hs) · [缺少实例示例](../tests/err/class.hs) · [实例重叠示例](../tests/err/class_overlap.hs)

### 自动派生实例

```haskell
data Color = Red | Green | Blue deriving (Eq, Ord, Show, Read, Enum, Bounded)
data Tree a = Leaf a | Branch (Tree a) (Tree a) deriving (Eq, Show, Read)
newtype Age = Age Int deriving (Eq, Show, Read)

main = withRegion 4096 $ do
  putStrLn (show [Green..maxBound])          -- [Green,Blue]
  putStrLn (show (Leaf (Age 7)))            -- Leaf (Age 7)
  putStrLn (show (Leaf Red == Leaf Blue))   -- False
```

可为至少有一个构造子的类型派生实例。单个类可以写成 `deriving Eq`，多个类写在括号内。类名可带模块限定，`deriving ()` 表示不派生实例。

| 类型类 | 派生规则 |
|---|---|
| `Eq` | 构造子相同时从左到右比较字段，在第一处差异停止。 |
| `Ord` | 先按构造子的声明顺序排序，同一构造子按字段的 `compare` 逐项比较。类型须有对应的 `Eq` 实例。 |
| `Show` | `show` / `showPrec` / `showsPrec` 按需加括号并格式化构造子、记录、中缀构造子与元组，拼接字符串时需要活动区域。 |
| `Read` | `readsPrec` / `read` / `readMaybe` 解析构造子、记录、中缀构造子、元组与任意嵌套括号，且不在数据中存储闭包。 |
| `Enum` | 所有构造子都须无字段。`fromEnum` 从零编号，`toEnum` 按编号取值，越界会报错。也可使用 `succ`、`pred` 和有限区间。 |
| `Bounded` | 对枚举取首尾构造子。对单构造子类型，分别用各字段的 `minBound` 或 `maxBound` 构造边界值。 |
| `Ix` | 支持枚举类型与单构造子积类型（按 H2010 第 11 章与第 19.2 节生成 `range`、`index`、`inRange`、`rangeSize`）。 |

编译器根据字段的实例和超类推导约束。上例的 `Eq (Tree a)` 只要求 `Eq a`。没有参与字段比较的类型参数可保持无约束，互相递归的类型也能一起派生。缺少字段实例或与手写实例重叠时，在声明处报错。只有实际调用的方法才会生成特化代码。[完整示例](../tests/ok/deriving.hs) · [数值与 Read 示例](../tests/ok/numeric_read.hs)

所有 `newtype` 声明在类型检查与实例选择阶段均**统一为标称类型**（包括封装函数的 `IO`、`State`、`Reader` 等），而在特化阶段直接擦除为底层字段表示，零运行时开销。

### 显式区域（`withRegion`）与可变单元（`Ref a`）

- `withRegion :: Int -> IO a -> IO a` 从定容池按 LIFO 栈规则划出一块指定字节容量的区域，离开时 O(1) 整体回收。支持最多 256 层嵌套，超出容量触发确定性运行时陷阱 `region capacity exceeded`。
- 静态逃逸检查：
  - 任何区域分配（装箱构造子、`strAppend`/`showInt`/`readFile`/`newRef` 等）必须在活动区域内进行；
  - `withRegion` 可以返回**区域无关（region-free）**类型，包括 `Int`、`Float`、`Double`、`Bool`、`()` 和仅含区域无关字段的非装箱 ADT。
  - 区域内定义的局部变量离开区域后立即失效。
- `Ref a` 是区域内分配的可变单元。规则 R10 要求 `newRef`、`readRef` 和 `writeRef` 操作的元素类型 `a` 必须与区域无关。
- 编译器保守地禁止 `withRegion` 返回值和 `Ref` 元素含有 `Ptr`、`FunPtr`、`IntPtr`、`WordPtr` 或 `StablePtr`。检查会穿透 `newtype` 包装和非装箱 ADT 的字段。

普通模式下，将指针转为 `Int` 会丢失来源信息。保存地址的数值无法延长分配的生命周期。调用方须确保 `Foreign.Marshal.Alloc` 返回的地址只在所属区域存活期间使用，并确保外部代码遵守缓冲区的边界、对齐和生命周期约定。

[生产验证指南](../qa/README.md)介绍了 `--safe` 的限制。该选项禁止使用原始指针模块、用户自定义原语和外部函数导入。导出函数的 C 参数和返回值都必须降为 `i64`，且结果不能是 `IO` 类型。编译器还会检查所有可达函数的副作用。验证资源预算需要独立分析指定入口。

### 模块、外部函数接口（FFI）与标准库（31/31 Haskell 2010 模块）

- 支持 Haskell 2010 模块导出列表（`module M (x, T, T(..), T(C, f), module N) where`）、**相互递归（循环）模块导入**、显式导入列表（`import M (...)`）、隐藏列表（`import M hiding (...)`）、`qualified` 导入、`as` 别名与文学 Haskell（`.lhs`）模块。
- 每个模块默认隐式导入 `FastPrelude`（除非显式写 `import qualified Prelude()`、显式导入 `Prelude` 或显式导入 `FastPrelude`）。
- 支持 **Haskell 2010 FFI（第 8 章）**：`foreign import ccall`（静态 C 函数、`&symbol` 全局符号/函数地址、`"dynamic"` `FunPtr` 间接调用）、`foreign export ccall`（C 可回调的 Haskell 导出函数）、命令行直接链接 `.c`/`.o`/`.a`/`.so`/`.dylib` 与 `-l`/`-L`/`-Wl,` 参数，以及全部 14 个零 `malloc`、零 GC、基于显式区域的 `Foreign.*` 模块。
- `lib/Prelude.hs` 与 `lib/` 提供**全部 31/31 Haskell 2010 标准库模块**（`Control.Monad`、`Data.Array`、`Data.Bits`、`Data.Char`、`Data.Complex`、`Data.Int`、`Data.Ix`、`Data.List`、`Data.Maybe`、`Data.Ratio`、`Data.Word`、`Foreign`、`Foreign.C`、`Foreign.C.{Error,String,Types}`、`Foreign.ForeignPtr`、`Foreign.Marshal`、`Foreign.Marshal.{Alloc,Array,Error,Utils}`、`Foreign.Ptr`、`Foreign.StablePtr`、`Foreign.Storable`、`Numeric`、`Prelude`、`System.Environment`、`System.Exit`、`System.IO`、`System.IO.Error`）以及现代 `base-4.13`/`mtl` 兼容模块，可直接编译真实 Hackage 上游库（`dlist`、`filepath`、`transformers`、`parsec`）。

## 2. 明确拒绝的特性与严格求值 / 零 GC 边界

以下诊断适用于所有优化级别。为兼容已有源码，FastHs 接受 `~pat` 模式并按严格模式匹配。

| 不支持的特性 | 报错信息（子串） | 对应测试 |
|---|---|---|
| 无限列表区间（`[1..]`、`[1,2..]`） | `infinite list ranges are not supported` | 语法解析器 |
| 为带字段的构造子派生 `Enum` | `deriving Enum requires constructors with no fields` | `tests/err/derive_enum.hs` |
| 为含字段的多构造子类型派生 `Ix` | `deriving Ix requires an enumeration or a single constructor` | `tests/err/derive_ix.hs` |
| `default ()` 下的歧义 `Num` 约束 | `ambiguous class constraint: FastPrelude.Num` | `tests/err/default_ambiguous.hs` |
| 局部多态签名缺少类约束 | `missing constraint` | `tests/err/local_sig_constraint.hs` |
| Kind 不匹配（如 `instance Functor Int`） | `kind mismatch` | `tests/err/kind_mismatch.hs` |
| 显式类型应用过多（如 `id @Int @Bool`） | `too many type applications` | `tests/err/type_app_too_many.hs` |
| 同一模式中重复变量（`f x x = ...`） | `conflicting definitions for pattern variable` | `tests/err/pat_dup_var.hs` |
| 记录构造/更新缺字段、未知字段或重复字段 | `missing field` / `has no field` / `duplicate field` | `tests/err/record_*.hs` |
| 递归非函数局部值绑定 | `recursive value bindings are not supported` | Spec |
| 函数值逃逸到 ADT 或元组 | `escapes into data` | `tests/err/escape_data.hs`、`escape_tuple.hs` |
| 递归导致闭包/类型无限增长 | `unbounded specialization` | `tests/err/escape_grow.hs` |
| 区域外分配（装箱构造子/字符串/列表推导式/Ref） | `allocation outside of any region` | `tests/err/alloc_outside.hs`、`list_comp_region.hs` |
| 区域指针/装箱值/字符串逃逸出 `withRegion` | `escapes region` | `tests/err/region_escape.hs`、`tests/err/region_ptr.hs` |
| `Ref` 存放含区域引用的值 | `Ref contents must be region-free` | `tests/err/ref_boxed.hs`、`tests/err/ref_ptr.hs` |
| 同一外部符号的函数声明冲突 | `conflicting foreign signatures` | `tests/err/ffi_conflicting_import.hs` |
| 导出签名与函数定义不一致 | `foreign export type mismatch` | `tests/err/ffi_export_mismatch.hs` |
| MIR 单函数栈帧估算值超过 `--max-frame` 上限 | `exceeds the stack frame limit` | `tests/err/frame.hs` |

## 3. `FastPrelude` 与标准库模块概览

`lib/FastPrelude.hs` 提供零 GC 的核心前置库，`lib/` 下共内置 **123 个模块**，包含**全部 31/31 Haskell 2010 标准库模块**、`base`/`mtl` 兼容模块以及开箱即用的实用库（全部零 `malloc`、零 GC、跨 Linux/macOS/Windows 原生可用）：核心与标准模块含 `Data.Array`、`Data.Ix`、`Data.Complex`、`Numeric`、`Data.Maybe`、`Data.Either`、`Data.List`、`Data.List.NonEmpty`、`Data.Char`、`Data.String`、`Data.Bits`、`Data.Int`、`Data.Word`、`Data.Integer`、`Data.Ratio`、`Data.Void`、`Data.Function`、`Data.Ord`、`Data.Tuple`、`Data.Proxy`、`Data.Semigroup`、`Data.Monoid`、`Data.Foldable`、`Data.Traversable`、`Data.Functor`、`Data.Functor.{Identity,Const,Compose,Product,Sum,Classes,Contravariant}`、`Data.Bifunctor`、`Data.Bifoldable`、`Data.Bitraversable`、`Data.Typeable`、`Data.Data`、`Data.ByteString.Char8`、`Data.ByteString.Lazy.Char8`、`Data.Text`、`Data.Text.Lazy`、`Control.Applicative`、`Control.Monad`、`Control.Monad.{Fail,Fix,Zip,Trans,Identity}`、`Control.Monad.IO.Class`、`Control.Monad.{Reader,State,Cont,Error}.Class`、[`Control.Concurrent`](CONCURRENCY.zh-CN.md)、`Control.Exception`、`Control.DeepSeq`、`Foreign`、`Foreign.{Ptr,ForeignPtr,StablePtr,Storable,Marshal,C}`、`Foreign.Marshal.{Alloc,Array,Error,Utils}`、`Foreign.C.{Types,String,Error}`、`Text.Show`、`Text.Read`、`Debug.Trace`、`System.Environment`、`System.Exit`、`System.IO`、`System.IO.Error`；开箱实用库含 `Data.Map`、`Data.Set`、`Data.IntMap`、`Data.Sequence`、`Data.DList`、`Data.Heap`、`Data.Graph`、`Data.Trie`、`Data.Aeson`、`Data.JSON`、`Data.CSV`、`Data.TOML`、`Data.Base64`、`Data.Hex`、`Data.Digest.CRC32`、`Data.UUID`、`Data.Time.Calendar`、`Codec.Compression.Zlib`、`Text.Parsec`、`Text.Regex`、`Text.Pretty`、`Crypto.Hash.{SHA256,SHA512,MD5}`、`Crypto.MAC.HMAC`、`Crypto.KDF.PBKDF2`、`Crypto.Cipher.{AES,ChaCha20}`、`Crypto.Random`、`Network.{URI,Socket,HTTP}`、`System.Time`、`System.FilePath` 与 `System.Console.GetOpt`。测试覆盖见 [strict_h2010.hs](../tests/ok/strict_h2010.hs)、[new_libs.hs](../tests/ok/new_libs.hs)、[opt_equiv.hs](../tests/ok/opt_equiv.hs)、[props_verify.hs](../tests/ok/props_verify.hs)、[prelude_api.hs](../tests/ok/prelude_api.hs)、[hkt_monad.hs](../tests/ok/hkt_monad.hs)、[stdlib_modules.hs](../tests/ok/stdlib_modules.hs) 与 [hackage_compat.hs](../tests/ok/hackage_compat.hs)。

- **数值、位运算与比较**：`Num`、`Real`、`Integral`（`quot`、`rem`、`div`、`mod`、`quotRem`、`divMod`、`fromIntegral`、`even`、`odd`、`gcd`、`lcm`、`^`、`^^`）、`Fractional`（`/`、`recip`）、`RealFrac`（`properFraction`、`truncate`、`floor`、`ceiling`、`round`）、`Floating`（`pi`、`sqrt`、`exp`、`log`、`sin`、`cos`、`tan`、`asin`、`acos`、`atan`、`sinh`、`cosh`、`tanh`、`asinh`、`acosh`、`atanh`、`**`、`logBase`）、`min`、`max`、`==`、`/=`、`<`、`<=`、`>`、`>=`、`andI`、`orI`、`xorI`、`shlI`、`shrI`、`ashrI`
- **布尔、函数组合子与 Functor/Applicative/Monad**：`&&`、`||`、`not`、`otherwise`、`id`、`const`、`.`、`flip`、`$`、`fst`、`snd`、`curry`、`uncurry`、`maybe`、`either`、`until`、`error`、`undefined`、`Maybe`、`Either`、`Ordering`、`fmap`、`<$>`、`<$`, `pure`、`liftA2`、`(<*>)`、`(*>)`、`(<*)`、`>>=`、`>>`、`return`、`fail`、`=<<`、`mapM`、`mapM_`、`forM`、`forM_`、`sequence`、`sequence_`、`when`、`unless`、`void`
- **字符、字符串、Show 与 Read**：`Char`、`ord`、`chr`、`isDigit`、`isUpper`、`isLower`、`isAlpha`、`isAlphaNum`、`isSpace`、`strLen`、`strAt`、`strSlice`、`strEq`、`strCmp`、`strAppend`、`showInt`、`strFromChars`、`strToChars`、`strConcat`、`strNull`、`lines`、`unlines`、`words`、`unwords`、`ShowS`、`show`、`showPrec`、`showsPrec`、`shows`、`showString`、`showChar`、`showParen`、`readsPrec`、`read`、`readMaybe`、`readParen`
- **尾递归列表库**：`snoc`、`reverse`、`map`、`filter`、`foldl`、`foldl1`、`foldr`、`foldr1`、`scanl`、`scanr`、`length`、`++`、`concat`、`concatMap`、`zip`、`zip3`、`zipWith`、`zipWith3`、`unzip`、`unzip3`、`null`、`head`、`tail`、`last`、`init`、`!!`、`take`、`drop`、`splitAt`、`span`、`break`、`takeWhile`、`dropWhile`、`replicate`、`sum`、`product`、`maximum`、`minimum`、`and`、`or`、`any`、`all`、`elem`、`notElem`、`elemBy`、`lookup`、`lookupBy`、`enumFromTo`、`enumFromThenTo`
- **I/O、文件、进程与区域**：`print`、`printInt`、`readInt`、`printFloat`、`printDouble`、`readFloat`、`readDouble`、`putInt`、`putStr`、`putStrLn`、`ePutStr`、`ePutStrLn`、`putChar`、`openOut`、`hPutStr`、`hPutStrLn`、`hPutInt`、`hClose`、`fileExists`、`readFile`、`writeFile`、`getArgs`、`getEnv`、`system`、`exitWith`、`panic`、`withRegion`、`newRef`、`readRef`、`writeRef`

`system [program, arg1, ...]` 直接运行可执行文件，并返回子进程的退出码。每个 `Str` 对应一个参数，空串、空格、引号和反斜杠均可传递。Windows 的文件路径、命令行和环境变量使用 UTF-8 与系统的 UTF-16 接口转换。文件中的字节和换行按原样读写。

### 字节扫描和区域内文件访问

[`Data.ByteScan`](../lib/Data/ByteScan.hs) 提供 `mask32 s i value mask`。当第 `i + k` 个字节与 `value` 在 `mask` 指定的各位上相等时，结果的第 `k` 位置 1，`0 <= k < 32`。`value` 和 `mask` 只使用低 8 位。切片无需对齐，32 个字节中有任何一个越界都会触发运行时错误。剩余不足 32 字节时可逐字节检查。`leadingZeros` 和 `trailingZeros` 对零都返回 64。`population` 和 `Data.Bits.popCount` 对 `Int` 统计 64 位中 1 的个数。这些操作可用于并行任务和 `--safe` 模式。[示例](../tests/ok/bytescan.hs)

[`System.FileView.readFileView`](../lib/System/FileView.hs) 接收普通文件路径，在当前区域内返回 `IO (Maybe Str)`。打开、获取长度、映射或读取失败时返回 `Nothing`。POSIX 上至少 512 KiB 的文件使用私有只读映射，退出区域时解除映射。小文件和 Windows 上的文件直接读入区域。借用期间须保持文件不变，并发截短文件可能触发总线错误。如需私有副本，可使用 `readFile`。打开文件视图只能由主调线程在 `--safe` 模式之外完成，并行任务可以在汇合前读取视图。编译器按需链接映射支持。若手动链接使用文件视图的 `-S` 输出，编译 `rt/fastrt.c` 时需加 `-DFAST_FILE_VIEWS`。[示例](../tests/ok/file_view.hs)

文件映射的描述符保留到区域退出。顺序读取时，在新的内层区域中把定长切片传给 `readWindow :: Str -> IO Str`，并在该区域内处理结果。并行归约时，`parWindowSum workers f slices` 对每个切片调用 `f slice index`，下标从零开始，结果按 `Int` 求和。每个工作线程用一个 60 KiB 的栈缓冲区按偏移读取映射文件。编译器会检查缓冲区是否符合 `--max-frame`，并对回调执行只读限制。非映射字符串、超过缓冲区的并行切片及定位读取失败时沿用原视图。[文件搜索示例](../bench/fasths/grep.hs)
