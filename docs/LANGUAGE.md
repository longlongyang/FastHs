**English** | [简体中文](LANGUAGE.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Language Reference (Dialect v0.2)

FastHs is a **strict (call-by-value), no-general-heap-allocation, no-tracing-GC** Haskell-style functional language. Any feature that violates static no-allocation or region-safety invariants is explicitly rejected at compile time—never silently falling back to heap allocation or GC.

## 1. Supported Features

### Primitive Types & Literals

- `Int`: 64-bit signed two's-complement integer; decimal, `0b...` binary, `0o...` octal, and `0x...` hex literals (including arbitrary-precision integer literals for `Integer` and compile-time scalar folding for fixed-width/floating types), with optional `_` numeric underscores (`1_000_000`, `0b1010_0101`). `quot`/`rem` trap deterministically on division by zero or `INT64_MIN `quot` (-1)`. Fixed-width signed (`Int8`..`Int64`) and unsigned (`Word`, `Word8`..`Word64`) types live in `Data.Int` and `Data.Word`; region-allocated arbitrary-precision `Integer` and `Ratio`/`Rational` live in `FastPrelude`, `Data.Integer`, and `Data.Ratio`.
- `Float` and `Double` use IEEE 754 binary32 and binary64 respectively and accept decimal fractions, underscores, and scientific notation.
- `Bool`: `False`, `True`; `&&` and `||` short-circuit.
- `Char`: distinct built-in Unicode scalar character type (represented unboxed as a 64-bit scalar at runtime, with `Eq`, `Ord`, `Enum`, `Bounded`, `Show`, `Read`, `ord`, and `chr`); supports full UTF-8 source files, Unicode identifiers and operators (`α`, `⊕`), Literate Haskell `.lhs` files (both Bird-track `>` and LaTeX `\begin{code}`/`\end{code}` blocks), and full Haskell 2010 escapes (`'a'`, `'\n'`, `'\\'`, `'\x41'`, `'\o101'`, `'\^A'`, `'\NUL'`..`'\DEL'`, decimal escapes).
- `Str`: immutable bounds-checked UTF-8 byte slice `{ ptr, i64 }`; string literals live in read-only static storage.
- Unit & tuples: `()` and arbitrary-arity tuples `(a, b, ...)` (unboxed stack/register value types), with tuple sections `(1,)`, `(,2)`, `(1,,3)`.

### Floating point and numeric inference

```haskell
half :: Fractional a => a -> a
half x = x / 2

main = do
  printFloat  (half 1.25e2)                 -- 62.5
  printDouble ((16777216.0 + 1) - 16777216.0) -- 1.0
  printFloat  ((16777216.0 + 1) - 16777216.0) -- 0.0
```

- Complete Haskell 2010 numeric hierarchy: `Num` (`+`, `-`, `*`, `negate`, `abs`, `signum`, `fromInteger :: Integer -> a`), `Real` (`toRational`), `Integral` (`quot`, `rem`, `div`, `mod`, `quotRem`, `divMod`, `toInteger`, `toInt`, plus `fromIntegral`, `even`, `odd`, `gcd`, `lcm`, `^`, `^^`), `Fractional` (`/`, `recip`, `fromRational`, `fromDecimal`), `RealFrac` (`properFraction`, `truncate`, `floor`, `ceiling`, `round` with ties-to-even, `realToFrac`), `Floating` (`pi`, hardware `@llvm.sqrt`, plus pure IEEE-754 `exp`, `log`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `sinh`, `cosh`, `tanh`, `asinh`, `acosh`, `atanh`, `**`, `logBase` with zero `libm` dependency), and `RealFloat` (`floatRadix`, `floatDigits`, `floatRange`, `decodeFloat`, `encodeFloat`, `exponent`, `significand`, `scaleFloat`, `isNaN`, `isInfinite`, `isDenormalized`, `isNegativeZero`, `isIEEE`, `atan2`).
- Supports Haskell 2010 `default (T1, ...)` and `default ()` declarations per module (defaulting to `(Int, Double)` when omitted). Top-level functions can retain numeric constraints; scalar integer literals and `fromIntegral`/`realToFrac` on fixed-width/floating/C scalar types fold at compile time with zero allocation.
- Literals with a decimal point or exponent, such as `3.14`, `-0.0`, `1e5`, and `2.5E-3`, round directly to the target precision, with ties to even. Digits are required on both sides of a decimal point and after an exponent's optional sign. Arbitrary-precision integer literals work directly for `Integer` and fold to wrapped/rounded constants for fixed-width and floating types.
- Floating-point arithmetic preserves signed zero and supports subnormals, infinities, and NaN. With a NaN operand, `/=` is true and `==` and all four ordering comparisons are false. Numeric literal patterns match using `==`.
- `floatToDouble` and `doubleToFloat` convert between precisions. `truncateFloat` and `truncateDouble` round toward zero to produce an `Int` and trap for non-finite or out-of-range values.
- `readFloat` and `readDouble` read whitespace-delimited values from standard input. `printFloat` and `printDouble` write round-trippable decimal text followed by a newline. `showFloat` and `showDouble` return a `Str` and require an active region. [Complete example](../tests/ok/float.hs)

### Algebraic Data Types, Records & Recursive Boxing

- Supports `data` (including empty data declarations `data Void`, empty `case x of {}`, and Haskell 2010 datatype contexts `data Eq a => EqBox a = EqBox a`), `newtype` (including datatype contexts), and `type` synonyms with parametric and higher-kinded polymorphism (`data Compose f g a = Compose (f (g a))`), **Haskell 2010 record syntax** (`data P = P { px, py :: Int }`, field selectors, construction, polymorphic/type-changing record updates, record patterns, `NamedFieldPuns`, `RecordWildCards` `..`, `newtype` records, and `deriving (Show, Read)` record formatting/parsing) and **infix data constructors** (`Expr :+: Expr`, ``a `Con` b``). Omitted fields in record construction are rejected at compile time (matching strict evaluation).
- Boxedness is computed automatically via strongly connected components (SCCs) of `data` type dependencies:
  - **Non-recursive ADTs** (e.g., `Maybe a`, `Either a b`, `Ordering`, tuples): unboxed stack/register value types (`MData`), freely constructed and returned outside regions.
  - User-defined recursive ADTs such as `StrMap`, `IntMap` and syntax trees use `MBox`. Nullary constructors share static constant cells. Constructors with fields allocate in the current region.
- Lists support `[]`, `(:)`, `[e1, e2, ...]`, finite ranges `[a..b]` and `[a,b..c]` (using `Enum`), and **list comprehensions** `[e | p <- xs, let y = ..., cond]` (multi-generator, refutable pattern filtering, built into persistent region arrays via `foldl`/`snoc`).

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

- Top-level declarations support multiple equations, **top-level pattern bindings** (`(a, b) = (1, 2)`), **pattern guards** (`| p <- e, let d, cond = rhs` in both equations and `case` alternatives), `where` clauses, top-level and local fixity declarations (`infix`/`infixl`/`infixr`), **polymorphic and constrained local `let`/`where` bindings** (both inferred with H2010 Monomorphism Restriction and explicitly signed with rigid type-variable checking), pattern variable linearity checking, and SCC-based Hindley-Milner top-level type inference (top-level signatures may be omitted and are automatically generalized).
- Supports statically specialized higher-order functions, capturing local lambdas (`\x -> ...`), and local recursive functions (`let`/`where`).
- All closures are eliminated at compile time by `Spec`: captured variables become ordinary parameters with zero heap closures. Ordinary calls and recursion are supported without forcing full inlining; self-tail-recursive functions with scalar parameters lower to MIR loops (`SLoop`/`SContinue`).
- Supports expression/pattern type annotations `(e :: T)`, visible type applications (`read @Int`, `Left @_ @Int`), operator sections `(1 +)`, `(+ 1)`, tuple sections `(1,)`, `(,2)`, `LambdaCase` (`\case`), `MultiWayIf` (`if | ... -> ...`), generic `do` notation over any `Monad` (including refutable-pattern `fail`), `if/then/else`, `case ... of`, as-patterns `xs@(y:ys)`, and numeric, character, and string literal patterns. Pass `-Wall` for compile-time pattern exhaustiveness and redundancy warnings.

### Type classes, higher-kinded types & Monads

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

- Supports **single- and multi-parameter type classes**, **functional dependencies (`| a -> b`)**, **type equality constraints (`a ~ b`)**, **higher-kinded type variables and constructors** with full compile-time kind inference and checking (`kind mismatch` diagnostics), **flexible contexts and flexible instances** (with depth-bounded context reduction), default methods, return-type dispatch, superclasses, and inferred top-level constraints.
- Supports **Rank-2 CPS function-wrapping `newtype`s** (`newtype ParsecT s u m a = ParsecT { unParser :: forall b . ... -> m b }`), built-in **CPP preprocessing** (`#if`/`#ifdef`/`#ifndef`/`#elif`/`#else`/`#endif`/`#define`/`#undef`/`#include`/`MIN_VERSION_base`, automatic host OS macros `mingw32_HOST_OS`/`_WIN32`, `darwin_HOST_OS`/`__APPLE__`, `linux_HOST_OS`/`__linux__`, plus `-DNAME[=VAL]`), **overloaded string literals** (`IsString` defaulting to zero-allocation `Str` or `[Char]` as required), and `deriving (Typeable, Data)` marker instances.
- `FastPrelude` and standard `Prelude` provide the modern `base-4.13` hierarchy: `Semigroup` -> `Monoid`, `Functor` -> `Applicative` -> `Alternative`/`Monad`/`MonadFail`/`MonadPlus`, `Foldable`, `Traversable`, standard `Show` (`ShowS`/`showsPrec`/`showList`), and `Read` (`ReadS`/`readsPrec`/`ReadPrec`/`lexP`). Generic `do` notation works on any `Monad` (including nominal function-wrapping newtypes such as `StateT`, `ReaderT`, and `ParsecT` with zero heap closures), and refutable `<-` bindings desugar through `MonadFail.fail`.
- The compiler type-checks all implementations and emits LLVM definitions only for reachable methods. An empty import such as `import M ()` brings the module's instances into the program.
- A call with no matching instance produces `no instance for`. If two instance heads for the same class can match the same type, the compiler reports `overlapping instances for`. [HKT & Monad example](../tests/ok/hkt_monad.hs) · [Missing instance example](../tests/err/class.hs) · [Overlapping instances example](../tests/err/class_overlap.hs)

### Deriving instances

```haskell
data Color = Red | Green | Blue deriving (Eq, Ord, Show, Read, Enum, Bounded)
data Tree a = Leaf a | Branch (Tree a) (Tree a) deriving (Eq, Show, Read)
newtype Age = Age Int deriving (Eq, Show, Read)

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
| `Show` | `show` / `showPrec` / `showsPrec` format constructors, records, infix constructors, and tuples with parenthesization as needed. String concatenation requires an active region. |
| `Read` | `readsPrec` / `read` / `readMaybe` parse constructors, records, infix constructors, tuples, and arbitrarily nested parentheses with zero closures stored in data. |
| `Enum` | All constructors must be nullary. `fromEnum` numbers them from zero and `toEnum` traps on an out-of-range index. The instance also provides `succ`, `pred`, and finite ranges. |
| `Bounded` | Use the first and last constructors of an enumeration. For a single constructor with fields, build each bound using the corresponding bound of each field. |
| `Ix` | Supported for enumerations and single-constructor product types (`range`, `index`, `inRange`, `rangeSize` per H2010 Ch. 11 & 19.2). |

The compiler infers the context from field instances and superclasses. The example needs only `Eq a` for `Eq (Tree a)`. Phantom parameters can stay unconstrained, and mutually recursive types can derive instances together. Missing field instances and overlaps with handwritten instances are reported at the declaration. Only reachable methods generate specialized code. [Complete example](../tests/ok/deriving.hs) · [Read & numeric example](../tests/ok/numeric_read.hs)

All `newtype` declarations are **uniformly nominal** during typechecking and instance selection (including function-wrapping newtypes such as `IO`, `State`, and `Reader`), while erasing to their underlying field representation at zero runtime cost during specialization.

### Explicit Regions (`withRegion`) & Mutable Cells (`Ref a`)

- `withRegion :: Int -> IO a -> IO a` carves a LIFO region of the requested byte capacity from the fixed-capacity pool and reclaims it in O(1) on exit (up to 256 nested regions; exceeding capacity triggers deterministic trap `region capacity exceeded`).
- Static escape enforcement:
  - Every region allocation (boxed constructors, `strAppend`/`showInt`/`readFile`/`newRef`, etc.) must occur inside an active region;
  - `withRegion` can return **region-free** values including `Int`, `Float`, `Double`, `Bool`, `()`, and unboxed ADTs containing only region-free fields.
  - Local variables defined inside a region go out of scope upon exiting the region.
- `Ref a` is a mutable cell in a region. Rule R10 requires its element type to be region-free for `newRef`, `readRef` and `writeRef`.
- `Ptr`, `FunPtr`, `IntPtr`, `WordPtr` and `StablePtr` are conservatively excluded from both `withRegion` results and `Ref` contents. This restriction follows newtype wrappers and the fields of unboxed ADTs.

In ordinary mode, converting a pointer to an `Int` erases its provenance. A saved number cannot extend an allocation's lifetime. The caller must keep addresses from `Foreign.Marshal.Alloc` within the owning region and ensure that any foreign code respects each buffer's bounds, alignment and lifetime.

The [production profile](../qa/README.md) uses `--safe` to exclude raw pointer modules, user-defined primitives and foreign imports. Only exports whose C arguments and return value lower to `i64` and whose result is outside `IO` are eligible. The compiler also checks reachable effects. Explicit resource budgets require separate entry-point analysis.

### Modules, Foreign Function Interface (FFI), & Standard Library (31/31 Haskell 2010 Modules)

- Supports Haskell 2010 module export lists (`module M (x, T, T(..), T(C, f), module N) where`), **mutually recursive (cyclic) module imports**, explicit import lists (`import M (...)`), `hiding` lists (`import M hiding (...)`), `qualified` imports, `as` aliases, and Literate Haskell (`.lhs`) modules.
- Every module implicitly imports `FastPrelude` unless it declares `import qualified Prelude()`, explicitly imports `Prelude`, or explicitly imports `FastPrelude`.
- Supports **Haskell 2010 FFI (Ch. 8)**: `foreign import ccall` (static C functions, `&symbol` global/function addresses, and `"dynamic"` `FunPtr` calls), `foreign export ccall` (C-callable Haskell exports), CLI linking of `.c`/`.o`/`.a`/`.so`/`.dylib` files and `-l`/`-L`/`-Wl,` flags, and all 14 `Foreign.*` modules backed by FastHs regions with zero `malloc` and zero GC.
- `lib/Prelude.hs` and `lib/` provide **all 31/31 Haskell 2010 Standard Library modules** (`Control.Monad`, `Data.Array`, `Data.Bits`, `Data.Char`, `Data.Complex`, `Data.Int`, `Data.Ix`, `Data.List`, `Data.Maybe`, `Data.Ratio`, `Data.Word`, `Foreign`, `Foreign.C`, `Foreign.C.{Error,String,Types}`, `Foreign.ForeignPtr`, `Foreign.Marshal`, `Foreign.Marshal.{Alloc,Array,Error,Utils}`, `Foreign.Ptr`, `Foreign.StablePtr`, `Foreign.Storable`, `Numeric`, `Prelude`, `System.Environment`, `System.Exit`, `System.IO`, `System.IO.Error`) plus modern `base-4.13`/`mtl` compatibility modules, enabling direct compilation of real Hackage libraries (`dlist`, `filepath`, `transformers`, `parsec`).

## 2. Explicitly Rejected Features & Strict / No-GC Boundary

These diagnostics apply at every optimization level. A `~pat` pattern is accepted for source compatibility and matched strictly.

| Unsupported Feature | Error Message (substring) | Test |
|---|---|---|
| Infinite list ranges (`[1..]`, `[1,2..]`) | `infinite list ranges are not supported` | Parser |
| Deriving `Enum` for constructors with fields | `deriving Enum requires constructors with no fields` | `tests/err/derive_enum.hs` |
| Deriving `Ix` for multi-constructor types with fields | `deriving Ix requires an enumeration or a single constructor` | `tests/err/derive_ix.hs` |
| Ambiguous `Num` under `default ()` | `ambiguous class constraint: FastPrelude.Num` | `tests/err/default_ambiguous.hs` |
| Missing constraint in polymorphic local signature | `missing constraint` | `tests/err/local_sig_constraint.hs` |
| Kind mismatch (e.g. `instance Functor Int`) | `kind mismatch` | `tests/err/kind_mismatch.hs` |
| Excess explicit type applications (`id @Int @Bool`) | `too many type applications` | `tests/err/type_app_too_many.hs` |
| Duplicate pattern variables (`f x x = ...`) | `conflicting definitions for pattern variable` | `tests/err/pat_dup_var.hs` |
| Missing/unknown/duplicate fields in record syntax | `missing field` / `has no field` / `duplicate field` | `tests/err/record_*.hs` |
| Recursive non-function local value bindings | `recursive value bindings are not supported` | Spec |
| Function values escaping into ADTs or tuples | `escapes into data` | `tests/err/escape_data.hs`, `escape_tuple.hs` |
| Unbounded recursive closure/type growth | `unbounded specialization` | `tests/err/escape_grow.hs` |
| Allocation outside any region | `allocation outside of any region` | `tests/err/alloc_outside.hs`, `list_comp_region.hs` |
| Region-backed values escaping `withRegion` | `escapes region` | `tests/err/region_escape.hs`, `tests/err/region_ptr.hs` |
| Storing region-backed values inside `Ref` | `Ref contents must be region-free` | `tests/err/ref_boxed.hs`, `tests/err/ref_ptr.hs` |
| Inconsistent foreign declarations | `conflicting foreign signatures` | `tests/err/ffi_conflicting_import.hs` |
| Export signature differs from definition | `foreign export type mismatch` | `tests/err/ffi_export_mismatch.hs` |
| MIR frame estimate exceeding `--max-frame` | `exceeds the stack frame limit` | `tests/err/frame.hs` |

## 3. `FastPrelude` & Standard Library Modules

`lib/FastPrelude.hs` provides the GC-free core prelude, alongside **123 built-in modules** under `lib/` covering **all 31/31 Haskell 2010 standard library modules**, `base`/`mtl` compatibility modules, and batteries-included utilities (all zero-`malloc`, zero-GC, native across Linux, macOS, and Windows): core/standard modules include `Data.Array`, `Data.Ix`, `Data.Complex`, `Numeric`, `Data.Maybe`, `Data.Either`, `Data.List`, `Data.List.NonEmpty`, `Data.Char`, `Data.String`, `Data.Bits`, `Data.Int`, `Data.Word`, `Data.Integer`, `Data.Ratio`, `Data.Void`, `Data.Function`, `Data.Ord`, `Data.Tuple`, `Data.Proxy`, `Data.Semigroup`, `Data.Monoid`, `Data.Foldable`, `Data.Traversable`, `Data.Functor`, `Data.Functor.{Identity,Const,Compose,Product,Sum,Classes,Contravariant}`, `Data.Bifunctor`, `Data.Bifoldable`, `Data.Bitraversable`, `Data.Typeable`, `Data.Data`, `Data.ByteString.Char8`, `Data.ByteString.Lazy.Char8`, `Data.Text`, `Data.Text.Lazy`, `Control.Applicative`, `Control.Monad`, `Control.Monad.{Fail,Fix,Zip,Trans,Identity}`, `Control.Monad.IO.Class`, `Control.Monad.{Reader,State,Cont,Error}.Class`, [`Control.Concurrent`](CONCURRENCY.md), `Control.Exception`, `Control.DeepSeq`, `Foreign`, `Foreign.{Ptr,ForeignPtr,StablePtr,Storable,Marshal,C}`, `Foreign.Marshal.{Alloc,Array,Error,Utils}`, `Foreign.C.{Types,String,Error}`, `Text.Show`, `Text.Read`, `Debug.Trace`, `System.Environment`, `System.Exit`, `System.IO`, and `System.IO.Error`; batteries-included modules include `Data.Map`, `Data.Set`, `Data.IntMap`, `Data.Sequence`, `Data.DList`, `Data.Heap`, `Data.Graph`, `Data.Trie`, `Data.Aeson`, `Data.JSON`, `Data.CSV`, `Data.TOML`, `Data.Base64`, `Data.Hex`, `Data.Digest.CRC32`, `Data.UUID`, `Data.Time.Calendar`, `Codec.Compression.Zlib`, `Text.Parsec`, `Text.Regex`, `Text.Pretty`, `Crypto.Hash.{SHA256,SHA512,MD5}`, `Crypto.MAC.HMAC`, `Crypto.KDF.PBKDF2`, `Crypto.Cipher.{AES,ChaCha20}`, `Crypto.Random`, `Network.{URI,Socket,HTTP}`, `System.Time`, `System.FilePath`, and `System.Console.GetOpt`. Tests include [strict_h2010.hs](../tests/ok/strict_h2010.hs), [new_libs.hs](../tests/ok/new_libs.hs), [opt_equiv.hs](../tests/ok/opt_equiv.hs), [props_verify.hs](../tests/ok/props_verify.hs), [prelude_api.hs](../tests/ok/prelude_api.hs), [hkt_monad.hs](../tests/ok/hkt_monad.hs), [stdlib_modules.hs](../tests/ok/stdlib_modules.hs), and [hackage_compat.hs](../tests/ok/hackage_compat.hs).

- **Numeric, bitwise & comparisons**: `Num`, `Real`, `Integral` (`quot`, `rem`, `div`, `mod`, `quotRem`, `divMod`, `fromIntegral`, `even`, `odd`, `gcd`, `lcm`, `^`, `^^`), `Fractional` (`/`, `recip`), `RealFrac` (`properFraction`, `truncate`, `floor`, `ceiling`, `round`), `Floating` (`pi`, `sqrt`, `exp`, `log`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `sinh`, `cosh`, `tanh`, `asinh`, `acosh`, `atanh`, `**`, `logBase`), `min`, `max`, `==`, `/=`, `<`, `<=`, `>`, `>=`, `andI`, `orI`, `xorI`, `shlI`, `shrI`, `ashrI`
- **Booleans, functions, Functor/Applicative/Monad**: `&&`, `||`, `not`, `otherwise`, `id`, `const`, `.`, `flip`, `$`, `fst`, `snd`, `curry`, `uncurry`, `maybe`, `either`, `until`, `error`, `undefined`, `Maybe`, `Either`, `Ordering`, `fmap`, `<$>`, `<$`, `pure`, `liftA2`, `<*>`, `*>`, `<*`, `>>=`, `>>`, `return`, `fail`, `=<<`, `mapM`, `mapM_`, `forM`, `forM_`, `sequence`, `sequence_`, `when`, `unless`, `void`
- **Characters, strings, Show & Read**: `Char`, `ord`, `chr`, `isDigit`, `isUpper`, `isLower`, `isAlpha`, `isAlphaNum`, `isSpace`, `strLen`, `strAt`, `strSlice`, `strEq`, `strCmp`, `strAppend`, `showInt`, `strFromChars`, `strToChars`, `strConcat`, `strNull`, `lines`, `unlines`, `words`, `unwords`, `ShowS`, `show`, `showPrec`, `showsPrec`, `shows`, `showString`, `showChar`, `showParen`, `readsPrec`, `read`, `readMaybe`, `readParen`
- **Tail-recursive list library**: `snoc`, `reverse`, `map`, `filter`, `foldl`, `foldl1`, `foldr`, `foldr1`, `scanl`, `scanr`, `length`, `++`, `concat`, `concatMap`, `zip`, `zip3`, `zipWith`, `zipWith3`, `unzip`, `unzip3`, `null`, `head`, `tail`, `last`, `init`, `!!`, `take`, `drop`, `splitAt`, `span`, `break`, `takeWhile`, `dropWhile`, `replicate`, `sum`, `product`, `maximum`, `minimum`, `and`, `or`, `any`, `all`, `elem`, `notElem`, `elemBy`, `lookup`, `lookupBy`, `enumFromTo`, `enumFromThenTo`
- **I/O, files, processes & regions**: `print`, `printInt`, `readInt`, `printFloat`, `printDouble`, `readFloat`, `readDouble`, `putInt`, `putStr`, `putStrLn`, `ePutStr`, `ePutStrLn`, `putChar`, `openOut`, `hPutStr`, `hPutStrLn`, `hPutInt`, `hClose`, `fileExists`, `readFile`, `writeFile`, `getArgs`, `getEnv`, `system`, `exitWith`, `panic`, `withRegion`, `newRef`, `readRef`, `writeRef`

`system [program, arg1, ...]` runs an executable directly and returns its exit code. Each `Str` is one argument, including empty strings and arguments containing spaces, quotes or backslashes. On Windows the runtime converts UTF-8 paths, arguments and environment variables at the UTF-16 OS boundary. File contents and line endings are read and written as bytes.

### Byte scans and scoped file access

[`Data.ByteScan`](../lib/Data/ByteScan.hs) exposes `mask32 s i value mask`. Bit `k` of its result is set when byte `i + k` and `value` agree on the bits selected by `mask`, for `0 <= k < 32`. Both parameters use their low byte. The load permits unaligned slices and traps if any of those 32 bytes is outside the slice. Use a scalar tail for shorter inputs. `leadingZeros` and `trailingZeros` return 64 for zero. `population` and `Data.Bits.popCount` on `Int` count the set bits of a 64-bit word. These operations can run in scoped workers and under `--safe`. [Example](../tests/ok/bytescan.hs)

[`System.FileView.readFileView`](../lib/System/FileView.hs) takes a regular file path and returns `IO (Maybe Str)` in the current region. Open, size, mapping or read failures return `Nothing`. POSIX files of at least 512 KiB use a private, read-only mapping that is released on region exit. Smaller files and Windows files are read into the region. The input must remain unchanged while borrowed. Concurrent truncation can cause a bus error. Use `readFile` for a private copy. Open views on the owner thread outside `--safe`. Scoped workers can read a view until they join. The driver links file mapping support only when used. If linking `-S` output manually, compile `rt/fastrt.c` with `-DFAST_FILE_VIEWS` for such a program. [Example](../tests/ok/file_view.hs)

A mapped view keeps its file descriptor until region exit. For sequential access, pass a bounded slice to `readWindow :: Str -> IO Str` in a fresh inner region and finish consuming it there. For parallel reductions, `parWindowSum workers f slices` calls `f slice index` at each zero-based list position and sums its `Int` results. Each worker reuses a 60 KiB stack buffer for positioned reads from file mappings. The compiler checks the buffer against `--max-frame` and applies the usual read-only worker restrictions. A nonmapped string, an oversized parallel slice or a failed positioned read uses the original view. [File search example](../bench/fasths/grep.hs)
