**English** | [简体中文](LANGUAGE.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Language Reference (Dialect v0.2)

FastHs is a **strict (call-by-value), no-general-heap-allocation, no-tracing-GC** Haskell-style functional language. Any feature that violates static no-allocation or region-safety invariants is explicitly rejected at compile time—never silently falling back to heap allocation or GC.

## 1. Supported Features

### Primitive Types & Literals

- `Int`: 64-bit signed two's-complement integer; decimal and `0x...` hex literals. `quot`/`rem` trap deterministically on division by zero or `INT64_MIN `quot` (-1)`.
- `Float` and `Double` use IEEE 754 binary32 and binary64 respectively and accept decimal fractions and scientific notation.
- `Bool`: `False`, `True`; `&&` and `||` short-circuit.
- `Char`: type synonym `type Char = Int`; character literals (`'a'`, `'\n'`, `'\\'`, `'\x41'`, etc.) map directly to integer codes in the lexer.
- `Str`: immutable bounds-checked byte slice `{ ptr, i64 }`; string literals live in read-only static storage.
- Unit & tuples: `()` and arbitrary-arity tuples `(a, b, ...)` (unboxed stack/register value types).

### Floating point and numeric inference

```haskell
half :: Fractional a => a -> a
half x = x / 2

main = do
  printFloat  (half 1.25e2)                 -- 62.5
  printDouble ((16777216.0 + 1) - 16777216.0) -- 1.0
  printFloat  ((16777216.0 + 1) - 16777216.0) -- 0.0
```

- `Num` provides `+`, `-`, `*`, `negate`, `abs`, and `fromInteger`. `Fractional` provides `/` and `fromDecimal`. Top-level functions can retain numeric constraints. When a concrete type is needed, an unresolved fractional operation or fractional literal defaults to `Double`, and integer-only arithmetic defaults to `Int`. A type annotation or a call such as `printFloat` selects the precision.
- Literals with a decimal point or exponent, such as `3.14`, `-0.0`, `1e5`, and `2.5E-3`, round directly to the target precision, with ties to even. Digits are required on both sides of a decimal point and after an exponent's optional sign. Integer literals use `fromInteger :: Int -> a`. For floating-point constants outside the signed 64-bit integer range, use a decimal point or exponent.
- Floating-point arithmetic preserves signed zero and supports subnormals, infinities, and NaN. With a NaN operand, `/=` is true and `==` and all four ordering comparisons are false. Numeric literal patterns match using `==`.
- `floatToDouble` and `doubleToFloat` convert between precisions. `truncateFloat` and `truncateDouble` round toward zero to produce an `Int` and trap for non-finite or out-of-range values.
- `readFloat` and `readDouble` read whitespace-delimited values from standard input. `printFloat` and `printDouble` write round-trippable decimal text followed by a newline. `showFloat` and `showDouble` return a `Str` and require an active region. [Complete example](../tests/ok/float.hs)

### Algebraic Data Types & Recursive Boxing

- Supports `data`, `newtype`, and `type` synonyms with parametric polymorphism.
- Boxedness is computed automatically via strongly connected components (SCCs) of `data` type dependencies:
  - **Non-recursive ADTs** (e.g., `Maybe a`, `Either a b`, `Ordering`, tuples): unboxed stack/register value types (`MData`), freely constructed and returned outside regions.
  - User-defined recursive ADTs such as `StrMap`, `IntMap` and syntax trees use `MBox`. Nullary constructors share static constant cells. Constructors with fields allocate in the current region.
- Lists support `[]`, `(:)`, and `[e1, e2, ...]`. Finite ranges `[a..b]` and `[a,b..c]` use the element's `Enum` instance and work with integers and user-defined enumerations.

### List storage and append

Finite ranges, `map`, `filter` and `replicate` produce ordinary `[a]` values backed by a contiguous array in the current region. Producers can reserve a known result size. An unknown size starts at one element. Use `snoc :: [a] -> a -> [a]` to append at the end when building a list from `[]`.

```haskell
let xs = snoc (snoc [] 1) 2
    ys = snoc xs 3
    zs = snoc xs 4
-- xs == [1,2], ys == [1,2,3], zs == [1,2,4]
```

When a sequential append fills capacity, it allocates a block twice as large, copies the live values and appends the new element. A size overflow or insufficient region capacity prints `region capacity exceeded` and exits with status 1. Old blocks are reclaimed at region exit. `x : xs` shares its tail in O(1). Array-backed `tail` and `reverse` return views, and `foldl` visits elements in logical order.

### Functions, Higher-Order Functions & Closure Elimination

- Top-level functions support multiple equations, guards (`| cond = rhs`), `where` clauses, fixity declarations (`infix`/`infixl`/`infixr`), and SCC-based Hindley-Milner top-level type inference (top-level signatures may be omitted and are automatically generalized).
- Supports statically specialized higher-order functions, capturing local lambdas (`\x -> ...`), and local recursive functions (`let`/`where`).
- All closures are eliminated at compile time by `Spec`: captured variables become ordinary parameters with zero heap closures. Ordinary calls and recursion are supported without forcing full inlining; self-tail-recursive functions with scalar parameters lower to MIR loops (`SLoop`/`SContinue`).
- Supports expression/pattern type annotations `(e :: T)`, operator sections `(1 +)`, `(+ 1)`, `do` notation, `if/then/else`, `case ... of`, as-patterns `xs@(y:ys)`, and numeric literal patterns.

### Single-parameter type classes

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

This program prints `42`. Starting from `main`, the compiler specializes `twice` for `Maybe Int` and `score` for both `Maybe Int` and `Int`. Repeated calls share generated functions. Instance selection takes place at compile time and the program calls the selected methods directly.

- A class parameter ranges over first-order types. Methods can have defaults and their result type can select the instance. Superclasses, multiple constraints such as `(Score a, Score b) => ...`, and inferred top-level constraints are supported.
- Instance heads must be fully applied types such as `Int`, `[a]` or `Maybe a`. Each constraint in an instance context applies to a variable in its head. A type synonym shares the instances of its expanded type.
- The compiler type-checks all implementations and emits LLVM definitions only for reachable methods. An empty import such as `import M ()` brings the module's instances into the program.
- A call with no matching instance produces `no instance for`. If two instance heads for the same class can match the same type, the compiler reports `overlapping instances for`. [Missing instance example](../tests/err/class.hs) · [Overlapping instances example](../tests/err/class_overlap.hs)

### Deriving instances

```haskell
data Color = Red | Green | Blue deriving (Eq, Ord, Show, Enum, Bounded)
data Tree a = Leaf a | Branch (Tree a) (Tree a) deriving (Eq, Show)
newtype Age = Age Int deriving Show

main = withRegion 4096 $ do
  putStrLn (show [Green..maxBound])          -- [Green,Blue]
  putStrLn (show (Leaf (Age 7)))            -- Leaf (Age 7)
  putStrLn (show (Leaf Red == Leaf Blue))   -- False
```

A type needs at least one constructor for stock deriving. Write `deriving Eq` for a single class or put several classes in parentheses. Class names may be module-qualified. The empty clause `deriving ()` requests zero instances.

| Class | Stock behavior |
|---|---|
| `Eq` | Compare constructors, then fields from left to right, stopping at the first difference. |
| `Ord` | Order constructors by declaration order. Within a constructor, compare fields lexicographically with `compare`. The type needs an `Eq` instance. |
| `Show` | `show` returns a `Str` containing the constructor name. Nested applications and negative numeric fields receive parentheses where needed. String concatenation requires an active region. |
| `Enum` | All constructors must be nullary. `fromEnum` numbers them from zero and `toEnum` traps on an out-of-range index. The instance also provides `succ`, `pred`, and finite ranges. |
| `Bounded` | Use the first and last constructors of an enumeration. For a single constructor with fields, build each bound using the corresponding bound of each field. |

The compiler infers the context from field instances and superclasses. The example needs only `Eq a` for `Eq (Tree a)`. Phantom parameters can stay unconstrained, and mutually recursive types can derive instances together. Missing field instances and overlaps with handwritten instances are reported at the declaration. Only reachable methods generate specialized code. [Complete example](../tests/ok/deriving.hs)

A `newtype` with a nonempty deriving clause has its own type and instances and uses its field's representation at runtime. In the example, `show (Age 7)` yields `Age 7`. A `newtype` with an omitted or empty deriving clause retains the existing behavior of sharing instances with its representation. Other classes can be implemented with a handwritten `instance`.

### Explicit Regions (`withRegion`) & Mutable Cells (`Ref a`)

- `withRegion :: Int -> IO a -> IO a` carves a LIFO region of the requested byte capacity from the fixed-capacity pool and reclaims it in O(1) on exit (up to 256 nested regions; exceeding capacity triggers deterministic trap `region capacity exceeded`).
- Static escape enforcement:
  - Every region allocation (boxed constructors, `strAppend`/`showInt`/`readFile`/`newRef`, etc.) must occur inside an active region;
  - `withRegion` can return **region-free** values including `Int`, `Float`, `Double`, `Bool`, `()`, and unboxed ADTs containing only region-free fields.
  - Local variables defined inside a region go out of scope upon exiting the region.
- `Ref a`: region-allocated mutable reference (`newRef` / `readRef` / `writeRef`); element type `a` must be region-free (enforced by static rule R10), preventing dangling pointers.

### Modules & `FastPrelude`

- Every module implicitly imports `FastPrelude` unless it declares `import qualified Prelude()`.
- There is no standard Haskell `Prelude`; any other `import Prelude` is a compile error.

## 2. Explicitly Rejected Features & Error Messages

The following features are rejected during lexing, parsing, desugaring, specialization, or MIR checking (at both `-O0` and `-O2`):

| Unsupported Feature | Error Message (substring) | Test |
|---|---|---|
| Record syntax (`data P = P { x :: Int }`, construction/update/pattern) | `record syntax is not supported` | `tests/err/record.hs` |
| List comprehensions (`[x | x <- xs]`) | `list comprehensions are not supported` | `tests/err/list_comprehension.hs` |
| Infinite list ranges (`[1..]`, `[1,2..]`) | `infinite list ranges are not supported` | Parser |
| Deriving `Enum` for constructors with fields | `deriving Enum requires constructors with no fields` | `tests/err/derive_enum.hs` |
| `foreign` / `default` declarations | `foreign declarations are not supported` / `default declarations are not supported` | Parser |
| Lazy patterns (`~p`) / string literal patterns | `irrefutable patterns (~) are not supported` / `string literal patterns are not supported` | Parser |
| Top-level pattern bindings / polymorphic locals | `top-level pattern bindings are not supported` / `type inference failed (polymorphic local bindings are not supported; move them to top level)` | `tests/core/type_err.hs` |
| Recursive non-function local bindings | `recursive value bindings are not supported` | Desugar |
| Function values escaping into ADTs or tuples | `escapes into data` | `tests/err/escape_data.hs`, `escape_tuple.hs` |
| Unbounded recursive closure/type growth | `unbounded specialization` | `tests/err/escape_grow.hs` |
| Allocation outside any region | `allocation outside of any region` | `tests/err/alloc_outside.hs` |
| Region-backed values escaping `withRegion` | `escapes region` | `tests/err/region_escape.hs` |
| Storing region-backed values inside `Ref` | `Ref contents must be region-free` | `tests/err/ref_boxed.hs` |
| Function stack frame exceeding `--max-frame` | `exceeds the stack frame limit` | `tests/err/frame.hs` |
| Importing standard `Prelude` | `FastHs has no standard Prelude; use FastPrelude` | Loader |

## 3. `FastPrelude` API Summary

`lib/FastPrelude.hs` provides the GC-free standard library. The API tests include [prelude_api.hs](../tests/ok/prelude_api.hs) and [float.hs](../tests/ok/float.hs).

- **Arithmetic, bitwise & comparisons**: `+`, `-`, `*`, `/`, `quot`, `rem`, `negate`, `abs`, `min`, `max`, `==`, `/=`, `<`, `<=`, `>`, `>=`, `andI`, `orI`, `xorI`, `shlI`, `shrI`
- **Booleans & combinators**: `&&`, `||`, `not`, `otherwise`, `id`, `const`, `.`, `flip`, `$`, `fst`, `snd`, `Maybe`, `Either`, `Ordering`
- **Characters & strings**: `ord`, `chr`, `isDigit`, `isUpper`, `isLower`, `isAlpha`, `isAlphaNum`, `isSpace`, `strLen`, `strAt`, `strSlice`, `strEq`, `strCmp`, `strAppend`, `showInt`, `strFromChars`, `strToChars`, `strConcat`, `strNull`
- **Tail-recursive list library**: `snoc`, `reverse`, `map`, `filter`, `foldl`, `foldr`, `length`, `++`, `concat`, `concatMap`, `zip`, `zipWith`, `unzip`, `null`, `head`, `tail`, `last`, `init`, `take`, `drop`, `splitAt`, `span`, `takeWhile`, `dropWhile`, `replicate`, `sum`, `and`, `or`, `any`, `all`, `elemBy`, `lookupBy`, `enumFromTo`, `enumFromThenTo`
- **I/O, files, processes & regions**: `>>=`, `>>`, `return`, `mapM_`, `forM_`, `when`, `unless`, `printInt`, `readInt`, `putInt`, `putStr`, `putStrLn`, `ePutStr`, `ePutStrLn`, `putChar`, `openOut`, `hPutStr`, `hPutStrLn`, `hPutInt`, `hClose`, `fileExists`, `readFile`, `getArgs`, `getEnv`, `system`, `exitWith`, `panic`, `withRegion`, `newRef`, `readRef`, `writeRef`

`system [program, arg1, ...]` runs an executable directly and returns its exit code. Each `Str` is one argument, including empty strings and arguments containing spaces, quotes or backslashes. On Windows the runtime converts UTF-8 paths, arguments and environment variables at the UTF-16 OS boundary. File contents and line endings are read and written as bytes.
