[English](LANGUAGE.md) | **简体中文**

> **说明：** 本文档以中文版为准；若中英文版本存在差异，以中文版为准。

# FastHs 语言规范（方言 v0.2）

FastHs 是一门**严格求值（strict / call-by-value）、无通用堆分配、无追踪 GC** 的 Haskell 风格函数式语言。所有不满足静态无分配与区域安全约束的特性都会在编译期明确拒绝，绝不隐式退回堆分配或 GC。

## 1. 支持的语言特性

### 基础类型与字面量

- `Int`：64 位有符号整数（二补码），支持十进制与 `0x...` 十六进制字面量。除法 `quot`/`rem` 在除零或 `INT64_MIN `quot` (-1)` 时触发确定性运行时陷阱。
- `Float` 和 `Double` 分别对应 IEEE 754 binary32 和 binary64，支持十进制小数与科学计数法。
- `Bool`：`False`、`True`；`&&` 与 `||` 为短路求值。
- `Char`：类型别名 `type Char = Int`，字符字面量 `'a'`、`'\n'`、`'\\'`、`'\x41'` 等在词法阶段直接映射为整数编码。
- `Str`：不可变字节切片 `{ ptr, i64 }`，带边界检查；字符串字面量存放在只读常量段。
- 单位与元组：`()` 以及任意元数 `(a, b, ...)`（非装箱栈/寄存器值类型）。

### 浮点数与数值推导

```haskell
half :: Fractional a => a -> a
half x = x / 2

main = do
  printFloat  (half 1.25e2)                 -- 62.5
  printDouble ((16777216.0 + 1) - 16777216.0) -- 1.0
  printFloat  ((16777216.0 + 1) - 16777216.0) -- 0.0
```

- `Num` 提供 `+`、`-`、`*`、`negate`、`abs` 和 `fromInteger`，`Fractional` 提供 `/` 和 `fromDecimal`。顶层函数可以保留数值约束。需要具体类型时，未确定的分数运算或小数字面量默认用 `Double`，仅有整数运算时默认用 `Int`。用类型注解或 `printFloat` 等调用即可选定精度。
- 带小数点或指数的字面量（如 `3.14`、`-0.0`、`1e5`、`2.5E-3`）直接舍入到目标精度，中点取偶。小数点两侧、指数标记及其可选正负号之后都必须有数字。纯整数字面量经 `fromInteger :: Int -> a` 转换，超过有符号 64 位范围的浮点常量可用小数点或指数表示。
- 浮点运算保留正负零，并支持次正规数、无穷和 NaN。与 NaN 比较时，`/=` 为真，`==` 和四个大小比较均为假。数值字面量模式使用 `==` 匹配。
- `floatToDouble` 与 `doubleToFloat` 显式转换精度。`truncateFloat` 和 `truncateDouble` 向零截断为 `Int`，对非有限值或超出 `Int` 范围的值报错。
- `readFloat`、`readDouble` 从标准输入按空白分隔读取数值。`printFloat`、`printDouble` 输出可按原精度读回的十进制文本并换行。`showFloat`、`showDouble` 返回 `Str`，需要在 `withRegion` 内调用。[完整示例](../tests/ok/float.hs)

### 代数数据类型与递归装箱

- 支持 `data`、`newtype` 与 `type` 类型别名，支持参数多态。
- 编译器通过对所有 `data` 声明的类型依赖图计算强连通分量（SCC）自动判断装箱性：
  - **非递归 ADT**（如 `Maybe a`、`Either a b`、`Ordering`、元组）：采用栈/寄存器值表示（`MData`），可在区域外自由构造与返回。
  - 用户声明的递归 ADT（如 `StrMap`、`IntMap` 和语法树）使用 `MBox`。无参构造子共享静态常量单元，带参构造子在当前区域中分配。
- 列表支持 `[]`、`(:)`、`[e1, e2, ...]`。有限区间 `[a..b]` 与 `[a,b..c]` 通过 `Enum` 实例枚举元素，可以用于整数或自定义枚举类型。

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

- 顶层函数支持多方程、守卫（`| cond = rhs`）、`where` 子句、中缀优先级声明（`infix`/`infixl`/`infixr`）以及 Hindley-Milner 顶层类型推导（可省略顶层类型签名，按 SCC 自动泛化）。
- 支持高阶函数与捕获运行时参数的局部 lambda（`\x -> ...`）及局部递归函数（`let`/`where`）。
- 所有闭包在编译期通过静态特化（`Spec`）消除：捕获变量转为普通参数，不产生任何堆闭包对象。允许普通函数调用与递归，不要求全部内联；纯标量参数的自尾递归函数自动降级为 MIR 循环（`SLoop`/`SContinue`）。
- 支持表达式与模式上的类型注解 `(e :: T)`、操作符节 `(1 +)`、`(+ 1)`、`do` 语法糖、`if/then/else`、`case ... of`、as-模式 `xs@(y:ys)` 与字面量模式。

### 单参数类型类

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

- 类参数是一阶类型。方法可以有默认实现，也可以通过返回类型选定实例。支持超类、多个约束（如 `(Score a, Score b) => ...`）和顶层函数的约束推导。
- 实例头须为完整类型，例如 `Int`、`[a]` 或 `Maybe a`。实例上下文中的每个约束都使用实例头里的一个类型变量。`type` 别名与展开后的类型共享实例。
- 所有实例方法都会经过类型检查，只有沿调用关系可达的方法才会生成 LLVM 定义。导入 `M ()` 可以只引入模块中的实例。
- 调用处缺少实例时，编译器报告 `no instance for`。同一类型类的两个实例头能匹配同一个类型时，编译器报告 `overlapping instances for`。[缺少实例示例](../tests/err/class.hs) · [实例重叠示例](../tests/err/class_overlap.hs)

### 自动派生实例

```haskell
data Color = Red | Green | Blue deriving (Eq, Ord, Show, Enum, Bounded)
data Tree a = Leaf a | Branch (Tree a) (Tree a) deriving (Eq, Show)
newtype Age = Age Int deriving Show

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
| `Show` | `show` 返回含构造子名称的 `Str`。嵌套构造子和负数字段按需加括号，拼接字符串时需要活动区域。 |
| `Enum` | 所有构造子都须无字段。`fromEnum` 从零编号，`toEnum` 按编号取值，越界会报错。也可使用 `succ`、`pred` 和有限区间。 |
| `Bounded` | 对枚举取首尾构造子。对单构造子类型，分别用各字段的 `minBound` 或 `maxBound` 构造边界值。 |

编译器根据字段的实例和超类推导约束。上例的 `Eq (Tree a)` 只要求 `Eq a`。没有参与字段比较的类型参数可保持无约束，互相递归的类型也能一起派生。缺少字段实例或与手写实例重叠时，在声明处报错。只有实际调用的方法才会生成特化代码。[完整示例](../tests/ok/deriving.hs)

带非空 `deriving` 的 `newtype` 拥有独立的类型和实例，运行时仍使用唯一字段的表示。上例中 `show (Age 7)` 输出 `Age 7`。沿用旧写法的 `newtype`（省略 `deriving` 或写 `deriving ()`）与底层类型共享实例。其他类型类可以通过手写 `instance` 实现。

### 显式区域（`withRegion`）与可变单元（`Ref a`）

- `withRegion :: Int -> IO a -> IO a` 从定容池按 LIFO 栈规则划出一块指定字节容量的区域，离开时 O(1) 整体回收。支持最多 256 层嵌套，超出容量触发确定性运行时陷阱 `region capacity exceeded`。
- 静态逃逸检查：
  - 任何区域分配（装箱构造子、`strAppend`/`showInt`/`readFile`/`newRef` 等）必须在活动区域内进行；
  - `withRegion` 可以返回**区域无关（region-free）**类型，包括 `Int`、`Float`、`Double`、`Bool`、`()` 和仅含区域无关字段的非装箱 ADT。
  - 区域内定义的局部变量离开区域后立即失效。
- `Ref a`：区域内分配的可变引用（`newRef` / `readRef` / `writeRef`），元素类型 `a` 必须为区域无关类型（静态规则 R10 强制检查），彻底杜绝悬空指针。

### 模块与标准库 `FastPrelude`

- 每个模块默认隐式导入 `FastPrelude`（除非显式写 `import qualified Prelude()`）。
- 不存在标准 Haskell `Prelude`；导入其他形式的 `Prelude` 将编译报错。

## 2. 明确拒绝的特性与报错信息

以下特性在词法、语法、核心降级、静态特化或 MIR 验证阶段明确拒绝（无论 `-O0` 还是 `-O2`）：

| 不支持的特性 | 报错信息（子串） | 对应测试 |
|---|---|---|
| 记录语法（`data P = P { x :: Int }`、构造/更新/模式） | `record syntax is not supported` | `tests/err/record.hs` |
| 列表推导式（`[x | x <- xs]`） | `list comprehensions are not supported` | `tests/err/list_comprehension.hs` |
| 无限列表区间（`[1..]`、`[1,2..]`） | `infinite list ranges are not supported` | 语法解析器 |
| 为带字段的构造子派生 `Enum` | `deriving Enum requires constructors with no fields` | `tests/err/derive_enum.hs` |
| `foreign` / `default` 声明 | `foreign declarations are not supported` / `default declarations are not supported` | 语法解析器 |
| 惰性模式（`~p`） / 字符串字面量模式 | `irrefutable patterns (~) are not supported` / `string literal patterns are not supported` | 语法解析器 |
| 顶层模式绑定 / 局部多态绑定 | `top-level pattern bindings are not supported` / `type inference failed (polymorphic local bindings are not supported; move them to top level)` | `tests/core/type_err.hs` |
| 递归非函数局部值绑定 | `recursive value bindings are not supported` | Desugar |
| 函数值逃逸到 ADT 或元组 | `escapes into data` | `tests/err/escape_data.hs`、`escape_tuple.hs` |
| 递归导致闭包/类型无限增长 | `unbounded specialization` | `tests/err/escape_grow.hs` |
| 区域外分配（装箱构造子/字符串/Ref） | `allocation outside of any region` | `tests/err/alloc_outside.hs` |
| 区域指针/装箱值/字符串逃逸出 `withRegion` | `escapes region` | `tests/err/region_escape.hs` |
| `Ref` 存放含区域引用的值 | `Ref contents must be region-free` | `tests/err/ref_boxed.hs` |
| 单函数栈帧超过 `--max-frame` 上限 | `exceeds the stack frame limit` | `tests/err/frame.hs` |
| 导入标准 `Prelude` | `FastHs has no standard Prelude; use FastPrelude` | Loader |

## 3. `FastPrelude` API 概览

`lib/FastPrelude.hs` 提供零 GC 的核心标准库。常用接口的测试见 [prelude_api.hs](../tests/ok/prelude_api.hs) 与 [float.hs](../tests/ok/float.hs)。

- **算术、位运算与比较**：`+`、`-`、`*`、`/`、`quot`、`rem`、`negate`、`abs`、`min`、`max`、`==`、`/=`、`<`、`<=`、`>`、`>=`、`andI`、`orI`、`xorI`、`shlI`、`shrI`
- **布尔与组合子**：`&&`、`||`、`not`、`otherwise`、`id`、`const`、`.`、`flip`、`$`、`fst`、`snd`、`Maybe`、`Either`、`Ordering`
- **字符与字符串**：`ord`、`chr`、`isDigit`、`isUpper`、`isLower`、`isAlpha`、`isAlphaNum`、`isSpace`、`strLen`、`strAt`、`strSlice`、`strEq`、`strCmp`、`strAppend`、`showInt`、`strFromChars`、`strToChars`、`strConcat`、`strNull`
- **尾递归列表库**：`snoc`、`reverse`、`map`、`filter`、`foldl`、`foldr`、`length`、`++`、`concat`、`concatMap`、`zip`、`zipWith`、`unzip`、`null`、`head`、`tail`、`last`、`init`、`take`、`drop`、`splitAt`、`span`、`takeWhile`、`dropWhile`、`replicate`、`sum`、`and`、`or`、`any`、`all`、`elemBy`、`lookupBy`、`enumFromTo`、`enumFromThenTo`
- **I/O、文件、进程与区域**：`>>=`、`>>`、`return`、`mapM_`、`forM_`、`when`、`unless`、`printInt`、`readInt`、`putInt`、`putStr`、`putStrLn`、`ePutStr`、`ePutStrLn`、`putChar`、`openOut`、`hPutStr`、`hPutStrLn`、`hPutInt`、`hClose`、`fileExists`、`readFile`、`getArgs`、`getEnv`、`system`、`exitWith`、`panic`、`withRegion`、`newRef`、`readRef`、`writeRef`

`system [program, arg1, ...]` 直接运行可执行文件，并返回子进程的退出码。每个 `Str` 对应一个参数，空串、空格、引号和反斜杠均可传递。Windows 的文件路径、命令行和环境变量使用 UTF-8 与系统的 UTF-16 接口转换。文件中的字节和换行按原样读写。
