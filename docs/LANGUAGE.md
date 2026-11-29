**English** | [简体中文](LANGUAGE.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Language Reference (Dialect v0.2)

FastHs is a **strict (call-by-value), no-general-heap-allocation, no-tracing-GC** Haskell-style functional language. Any feature that violates static no-allocation or region-safety invariants is explicitly rejected at compile time—never silently falling back to heap allocation or GC.

## 1. Supported Features

### Primitive Types & Literals

- `Int`: 64-bit signed two's-complement integer; decimal and `0x...` hex literals. `quot`/`rem` trap deterministically on division by zero or `INT64_MIN `quot` (-1)`.
- `Bool`: `False`, `True`; `&&` and `||` short-circuit.
- `Char`: type synonym `type Char = Int`; character literals (`'a'`, `'\n'`, `'\\'`, `'\x41'`, etc.) map directly to integer codes in the lexer.
- `Str`: immutable bounds-checked byte slice `{ ptr, i64 }`; string literals live in read-only static storage.
- Unit & tuples: `()` and arbitrary-arity tuples `(a, b, ...)` (unboxed stack/register value types).

### Algebraic Data Types & Recursive Boxing

- Supports `data`, `newtype`, and `type` synonyms with parametric polymorphism.
- Boxedness is computed automatically via strongly connected components (SCCs) of `data` type dependencies:
  - **Non-recursive ADTs** (e.g., `Maybe a`, `Either a b`, `Ordering`, tuples): unboxed stack/register value types (`MData`), freely constructed and returned outside regions.
  - **Recursive / mutually recursive ADTs** (e.g., `[a]`, `StrMap v`, `IntMap v`, ASTs): automatically marked boxed (`MBox`). Nullary constructors (e.g., `[]`) use static constant cells (`RConstCell`) usable outside regions; non-nullary constructors bump-allocate (`RAlloc`) in the active region.
- List syntax: `[]`, `(:)`, `[e1, e2, ...]`, finite ranges `[a..b]` and `[a,b..c]`.

### Functions, Higher-Order Functions & Closure Elimination

- Top-level functions support multiple equations, guards (`| cond = rhs`), `where` clauses, fixity declarations (`infix`/`infixl`/`infixr`), and SCC-based Hindley-Milner top-level type inference (top-level signatures may be omitted and are automatically generalized).
- Supports statically specialized higher-order functions, capturing local lambdas (`\x -> ...`), and local recursive functions (`let`/`where`).
- All closures are eliminated at compile time by `Spec`: captured variables become ordinary parameters with zero heap closures. Ordinary calls and recursion are supported without forcing full inlining; self-tail-recursive functions with scalar parameters lower to MIR loops (`SLoop`/`SContinue`).
- Supports expression/pattern type annotations `(e :: T)`, operator sections `(1 +)`, `(+ 1)`, `do` notation, `if/then/else`, `case ... of`, as-patterns `xs@(y:ys)`, and integer literal patterns.

### Explicit Regions (`withRegion`) & Mutable Cells (`Ref a`)

- `withRegion :: Int -> IO a -> IO a` carves a LIFO region of the requested byte capacity from the static `.bss` pool and reclaims it in O(1) on exit (up to 256 nested regions; exceeding capacity triggers deterministic trap `region capacity exceeded`).
- Static escape enforcement:
  - Every region allocation (boxed constructors, `strAppend`/`showInt`/`readFile`/`newRef`, etc.) must occur inside an active region;
  - The return type of `withRegion` must be **region-free** (`Int`, `Bool`, `()`, or unboxed ADTs containing only region-free fields)—`Str`, boxed ADTs, and `Ref` cannot escape a region;
  - Local variables defined inside a region go out of scope upon exiting the region.
- `Ref a`: region-allocated mutable reference (`newRef` / `readRef` / `writeRef`); element type `a` must be region-free (enforced by static rule R10), preventing dangling pointers.

### Modules & `FastPrelude`

- Every module implicitly imports `FastPrelude` unless it declares `import qualified Prelude()`.
- There is no standard Haskell `Prelude`; any other `import Prelude` is a compile error.

## 2. Explicitly Rejected Features & Error Messages

The following features are rejected during lexing, parsing, desugaring, specialization, or MIR checking (at both `-O0` and `-O2`):

| Unsupported Feature | Error Message (substring) | Test |
|---|---|---|
| Type classes (`class`/`instance`/`=>`) | `type classes are not supported` | `tests/err/class.hs` |
| Record syntax (`data P = P { x :: Int }`, construction/update/pattern) | `record syntax is not supported` | `tests/err/record.hs` |
| Floating-point literals (`3.14`, `1e5`) | `floating-point literals are not supported` | `tests/err/float.hs` |
| List comprehensions (`[x | x <- xs]`) | `list comprehensions are not supported` | `tests/err/list_comprehension.hs` |
| Infinite list ranges (`[1..]`, `[1,2..]`) | `infinite list ranges are not supported` | Parser |
| Non-empty `deriving` | `deriving is not supported` | Parser |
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

`lib/FastPrelude.hs` provides the GC-free standard library (fully exercised by `tests/ok/prelude_api.hs`):

- **Arithmetic, bitwise & comparisons**: `+`, `-`, `*`, `quot`, `rem`, `negate`, `abs`, `min`, `max`, `==`, `/=`, `<`, `<=`, `>`, `>=`, `andI`, `orI`, `xorI`, `shlI`, `shrI`
- **Booleans & combinators**: `&&`, `||`, `not`, `otherwise`, `id`, `const`, `.`, `flip`, `$`, `fst`, `snd`, `Maybe`, `Either`, `Ordering`
- **Characters & strings**: `ord`, `chr`, `isDigit`, `isUpper`, `isLower`, `isAlpha`, `isAlphaNum`, `isSpace`, `strLen`, `strAt`, `strSlice`, `strEq`, `strCmp`, `strAppend`, `showInt`, `strFromChars`, `strToChars`, `strConcat`, `strNull`
- **Tail-recursive list library**: `reverse`, `map`, `filter`, `foldl`, `foldr`, `length`, `++`, `concat`, `concatMap`, `zip`, `zipWith`, `unzip`, `null`, `head`, `tail`, `last`, `init`, `take`, `drop`, `splitAt`, `span`, `takeWhile`, `dropWhile`, `replicate`, `sum`, `and`, `or`, `any`, `all`, `elemBy`, `lookupBy`, `enumFromTo`, `enumFromThenTo`
- **I/O, files, processes & regions**: `>>=`, `>>`, `return`, `mapM_`, `forM_`, `when`, `unless`, `printInt`, `readInt`, `putInt`, `putStr`, `putStrLn`, `ePutStr`, `ePutStrLn`, `putChar`, `openOut`, `hPutStr`, `hPutStrLn`, `hPutInt`, `hClose`, `fileExists`, `readFile`, `getArgs`, `getEnv`, `system`, `exitWith`, `panic`, `withRegion`, `newRef`, `readRef`, `writeRef`
