**English** | [简体中文](README.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs

**FastHs** is a **strict, no-general-heap-allocation (no-`malloc`), no-tracing-GC** Haskell dialect and its **fully self-hosted** native compiler. It compiles source code through a typed, storage-annotated intermediate representation (MIR) to LLVM IR and links native executables with `clang`.

FastHs supports type inference, algebraic data types (ADTs), pattern matching, polymorphism, statically specialized higher-order functions, and capturing local lambdas. All closures are eliminated at compile time, all dynamic objects live in explicit LIFO regions (`withRegion`), and full static safety verification (MirCheck R1–R10) runs unconditionally even at `-O0`.

Use `class` and `instance` for single- and multi-parameter type classes, functional dependencies (`| a -> b`), type equalities (`a ~ b`), higher-kinded type classes (`Semigroup`, `Monoid`, `Functor`, `Applicative`, `Alternative`, `Monad`, `MonadFail`, `MonadPlus`, `Foldable`, `Traversable` with generic `do` notation), flexible contexts/instances, Rank-2 CPS `newtype`s, built-in CPP (`-D`), and kind checking. FastHs compiles unmodified upstream Hackage packages including `dlist-1.0`, `filepath-1.4.2.2`, `transformers-0.6.1.1`, and `parsec-3.1.18.0`. [Type classes & HKT](docs/LANGUAGE.md#type-classes-higher-kinded-types--monads)

`data` and `newtype` can derive structural instances with `deriving (Eq, Ord, Show, Read, Enum, Bounded)`. All `newtype` declarations are uniformly nominal with zero runtime representation overhead. [Deriving instances](docs/LANGUAGE.md#deriving-instances)

`Float` and `Double` support IEEE 754 single and double precision with `Num`, `Real`, `Fractional`, `RealFrac`, and pure IEEE-754 `Floating` (zero `libm` dependency). Beyond the full 31/31 Haskell 2010 standard library, `lib/` ships **batteries-included built-in libraries** (113 modules total, zero `malloc`, zero GC, auto-completed in `fhsi`):

- **Containers & Monad Transformers**: `Data.Map`, `Data.Set`, `Data.IntMap`, `Data.Sequence`, `Data.DList`, `System.FilePath`, `Control.Monad.Trans.{Class,Reader,State,Writer,Except,Maybe}`
- **Parsing & Text**: `Text.Parsec` (zero-allocation Rank-2 CPS), `Text.Regex`, `Data.CSV`
- **JSON & Encoding**: `Data.Aeson` / `Data.JSON` (RFC 8259 + `ToJSON`/`FromJSON`), `Data.Base64`, `Data.Hex`
- **Cryptography (NIST/RFC vector verified)**: `Crypto.Hash.{SHA256,SHA512,MD5}`, `Crypto.MAC.HMAC`, `Crypto.KDF.PBKDF2`, `Crypto.Cipher.{AES,ChaCha20}` (incl. ChaCha20-Poly1305 AEAD), `Crypto.Random`
- **Networking & Utilities**: `Network.URI`, `Network.Socket` (native TCP), `Network.HTTP` (HTTP/1.1 client & server), `System.Time`, `System.Console.GetOpt`. [Floating point and numeric hierarchy](docs/LANGUAGE.md#floating-point-and-numeric-inference)

## Quick Start

| Host | Build tools |
|---|---|
| Linux x86-64 | Clang 18+, GNU Make, gzip |
| macOS on Apple Silicon or Intel | Xcode Command Line Tools (`xcode-select --install`), Make, gzip |
| Windows x64 | LLVM `clang.exe` targeting `x86_64-pc-windows-msvc`, Visual Studio C++ Build Tools and the Windows SDK |

The test suite and benchmark runner use Python 3.9+. Run these commands from the checkout.

**Linux and macOS**

```sh
git clone https://github.com/longlong921/FastHs.git
cd FastHs
make bootstrap-check test
```

**Windows PowerShell**

```powershell
git clone https://github.com/longlong921/FastHs.git
cd FastHs
.\bootstrap\build.ps1 -Check -Test
```

Building alone takes `make` or `.\bootstrap\build.ps1`. Set `CLANG` to the compiler executable path if it is outside `PATH`.

### Hello World Example

Create `hello.hs`:

```haskell
module Hello where

fib :: Int -> Int
fib 0 = 0
fib 1 = 1
fib n = fib (n - 1) + fib (n - 2)

main :: IO ()
main = withRegion (1024 * 1024) $ do
  putStrLn (strAppend "fib 20 = " (showInt (fib 20)))
```

Compile and run:

```sh
FASTHS_DIR=$PWD bin/fhs -O2 hello.hs -o hello
./hello
```

Windows PowerShell

```powershell
$env:FASTHS_DIR = $PWD.Path
.\bin\fhs.exe -O2 hello.hs -o hello
.\hello.exe
```

### Interactive Shell (`fhsi`)

`make` also builds the self-hosted GHCi-style interactive shell `bin/fhsi`, supporting expression & `IO` evaluation with `it` binding, lexical `let` shadowing, multi-line `:{ ... :}`, `data`/`class`/`instance`/`import`, `:load`/`:reload`, `:type`, `:kind`, `:info`, `:browse`, `:set`, and one-shot `-e`:

```sh
./bin/fhsi
# fhsi> 1 + 2
# 3
# fhsi> :t map
# map :: (a -> b) -> [a] -> [b]
# fhsi> :k Monad
# Monad :: (* -> *) -> Constraint
# fhsi> :load bench/fasths/fib.hs
# fhsi[Fib]> fib 20
# 6765

./bin/fhsi -e "sum [1..100 :: Int]"
```

### Built-in Code Formatter (`fhsfmt`)

`make` also builds the self-hosted native code formatter `bin/fhsfmt` (like `cargo fmt`), preserving all comments, pragmas, CPP directives, and Haskell layout semantics with one-command project formatting, CI checks (`--check`), diffs (`--diff`), stdin piping (`-`), and `.fhsfmtignore`:

```sh
./bin/fhsfmt              # Recursively format all .hs files in the project (or `make fmt`)
./bin/fhsfmt --check      # CI check mode; exits non-zero if any file differs (`make fmt-check`)
./bin/fhsfmt --diff src/  # Preview line diffs without writing files
./bin/fhsfmt - < Foo.hs   # Format from stdin to stdout (editor integration)
```

### Language Server (`fhsls` — VS Code & Serena)

`make` also builds the self-hosted native LSP 3.17 language server `bin/fhsls` (powered by built-in `Data.Aeson` and `Fmt.Format`, sub-second workspace indexing, per-request LIFO regions for flat memory), designed for both **VS Code code navigation** and **Serena LLM symbol indexing/search**:

- **Capabilities**: hierarchical `documentSymbol` (full declaration body ranges), cross-workspace `workspace/symbol`, `definition` (local `where`, imports, qualified `M.foo`, and built-in `lib/` stdlib), scope-aware cross-file `references`, Markdown `hover`, `completion`, `formatting`, workspace `rename`, and live diagnostics.
- **VS Code Extension**: see [editors/vscode/README.md](editors/vscode/README.md).
- **Serena Integration**: see [editors/serena/README.md](editors/serena/README.md) and [editors/serena/fasths_language_server.py](editors/serena/fasths_language_server.py).

## Documentation Index

| Document | English (Default) | 简体中文 (Authoritative) |
|---|---|---|
| Project Overview | [README.md](README.md) | [README.zh-CN.md](README.zh-CN.md) |
| Language Reference (Dialect v0.2) | [docs/LANGUAGE.md](docs/LANGUAGE.md) | [docs/LANGUAGE.zh-CN.md](docs/LANGUAGE.zh-CN.md) |
| Compiler & Runtime Design | [docs/DESIGN.md](docs/DESIGN.md) | [docs/DESIGN.zh-CN.md](docs/DESIGN.zh-CN.md) |
| Self-Hosting & Bootstrap Fixpoint | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) |
| Benchmarks | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) |

## Measured performance

The November 29, 2026 run used `6ee7ac5` on Linux x86-64 (WSL2, Core i7-9750H). These are whole-process times for the heavy workloads, fastest of three runs, all at `-O2`.

| Benchmark | Input | FastHs (ms) | GHC (ms) | C (ms) | GHC / FastHs |
|---|---:|---:|---:|---:|---:|
| fib | 38 | 109.24 | 278.90 | 120.09 | 2.55x |
| loop | 100000000 | 106.99 | 701.09 | 108.94 | 6.55x |
| adt | 500000 | 198.96 | 240.04 | 55.31 | 1.21x |
| lists | 100000 | 30.97 | 60.86 | 36.36 | 1.97x |

In a separate comparison of the same 100,000-element, 40-round list program, median time fell from 102.45 ms to 33.63 ms (3.05× faster over nine interleaved runs). Peak RSS fell from 11,880 to 3,816 KiB. Finite ranges, `map` and `filter` build contiguous arrays, and `reverse` returns a view over an array. [Individual measurements and native platform results](docs/BENCHMARKS.md) · [List storage and append](docs/LANGUAGE.md#list-storage-and-append)

## Status & No-Allocation Guarantee

- FastHs **compiles all its own modules** (`src/Main.hs` and `src/Fhs/*.hs`). Stage2 and stage3 emit byte-identical LLVM IR. The stage0 snapshot is preserved under Git tag `stage0-microhs`.
- FastHs allocates dynamic objects from a fixed-capacity region pool. The suite audits external symbols on ELF, Mach-O and PE and checks that integer programs omit floating-point runtime functions. [Runtime design](docs/DESIGN.md)
- The **test suite** (`make test`) covers MirCheck, execution at `-O0` and `-O2`, compile-time diagnostics, runtime traps, no-allocation symbol checks, and the method definitions present in emitted LLVM IR.

## Known Limitations

- Infinite list ranges and `foreign`/`default` declarations are explicitly rejected at compile time (matching strict, finite-region semantics); `~p` patterns are accepted as strict patterns for upstream library compatibility.
- Local `let`/`where` bindings are monomorphic (polymorphic helpers must be lifted to top level); recursive local bindings must be functions.
- Pass `-Wall` to enable compile-time pattern exhaustiveness and redundancy warnings.
- Fall-through calls from deeply nested pattern matches consume native stack. The Linux build and tests raise the stack limit. macOS and Windows executables reserve a 256 MiB main-thread stack.

## License & Acknowledgments

Licensed under Apache-2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). The initial stage0 prototype of FastHs was built atop [augustss/MicroHs](https://github.com/augustss/MicroHs).
