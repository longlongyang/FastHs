**English** | [简体中文](README.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs

[Website in Chinese](https://typed.cn/fasths/) · [Transformer tutorial](https://typed.cn/fasths/llm.html) · [Qwen fine-tuning](https://typed.cn/fasths/qwen.html)

**FastHs** is a **strict, no-general-heap-allocation (no-`malloc`), no-tracing-GC** Haskell dialect and its **fully self-hosted** native compiler. It compiles source code through a typed, storage-annotated intermediate representation (MIR) to LLVM IR and links native executables with `clang`.

FastHs supports type inference, algebraic data types (ADTs), pattern matching, polymorphism, statically specialized higher-order functions, and capturing local lambdas. Closures are eliminated at compile time and dynamic objects live in explicit LIFO regions (`withRegion`). MirCheck R1–R11 runs even at `-O0`. The [production profile](qa/README.md) adds `--safe` restrictions and separate checks for resource bounds.

Use `class` and `instance` for single- and multi-parameter type classes, functional dependencies (`| a -> b`), type equalities (`a ~ b`), higher-kinded type classes (`Semigroup`, `Monoid`, `Functor`, `Applicative`, `Alternative`, `Monad`, `MonadFail`, `MonadPlus`, `Foldable`, `Traversable` with generic `do` notation), flexible contexts/instances, Rank-2 CPS `newtype`s, built-in CPP (`-D`), and kind checking. FastHs compiles unmodified upstream Hackage packages including `dlist-1.0`, `filepath-1.4.2.2`, `transformers-0.6.1.1`, and `parsec-3.1.18.0`. [Type classes & HKT](docs/LANGUAGE.md#type-classes-higher-kinded-types--monads)

`data` and `newtype` can derive structural instances with `deriving (Eq, Ord, Show, Read, Enum, Bounded)`. All `newtype` declarations are uniformly nominal with zero runtime representation overhead. [Deriving instances](docs/LANGUAGE.md#deriving-instances)

`Float` and `Double` support IEEE 754 single and double precision with `Num`, `Real`, `Fractional`, `RealFrac`, and pure IEEE-754 `Floating` (zero `libm` dependency). Beyond the full 31/31 Haskell 2010 standard library, `lib/` ships **batteries-included built-in libraries** (**123 core modules**, zero `malloc`, zero GC, native across Linux, macOS, and Windows, auto-completed in `fhsi`):

- **Containers, Algorithms & Monad Transformers**: `Data.Map`, `Data.Set`, `Data.IntMap`, `Data.Sequence`, `Data.DList`, `Data.Heap` (leftist Min/Max priority queues & `heapSort`), `Data.Graph` (BFS/DFS/topSort/Kosaraju SCC/Dijkstra), `Data.Trie` (prefix tree & longest-prefix match), `System.FilePath`, `Control.Monad.Trans.{Class,Reader,State,Writer,Except,Maybe}`
- **Parsing, Text & Pretty-Printing**: `Text.Parsec` (zero-allocation Rank-2 CPS), `Text.Regex`, `Text.Pretty` (Wadler-Leijen combinators), `Data.CSV`, `Data.TOML` (TOML v1.0 parser & serializer)
- **JSON, Compression & Encoding**: `Data.Aeson` / `Data.JSON` (RFC 8259 + `ToJSON`/`FromJSON`), `Codec.Compression.Zlib` (pure FastHs RFC 1951 Deflate/Inflate incl. dynamic Huffman, RFC 1950 Zlib & RFC 1952 Gzip), `Data.Digest.CRC32` (CRC-32 IEEE / CRC-32C / Adler-32), `Data.UUID` (RFC 9562 v4/v5/v7), `Data.Base64`, `Data.Hex`
- **Cryptography (NIST/RFC vector verified)**: `Crypto.Hash.{SHA256,SHA512,MD5}`, `Crypto.MAC.HMAC`, `Crypto.KDF.PBKDF2`, `Crypto.Cipher.{AES,ChaCha20}` (incl. ChaCha20-Poly1305 AEAD), `Crypto.Random` (POSIX `/dev/urandom` & Windows CNG `BCryptGenRandom`)
- **Networking, Calendar & Utilities**: `Network.URI`, `Network.Socket` (native POSIX & WinSock2 TCP), `Network.HTTP` (HTTP/1.1 client & server), `System.Time` (POSIX `clock_gettime` & Win32 QPC), `Data.Time.Calendar` (O(1) civil calendar & ISO-8601/RFC 3339), `System.Console.GetOpt`. [Floating point and numeric hierarchy](docs/LANGUAGE.md#floating-point-and-numeric-inference)

## Scoped concurrency

[`Control.Concurrent`](docs/CONCURRENCY.md) offers `parGenerate`, `parMap`, `parPair`, `parFoldMap` and a bounded `withChannel` on a reusable native thread pool. Tasks can borrow read-only inputs and finish before the call returns. The compiler checks the worker call graph for mutation, `Ref` captures, region allocation and FFI. Run `python3 bench/parallel.py` to measure scaling and channel throughput.

On x86-64, the default `-O2` build selects parallel kernels at runtime. Use `-march=native` or an explicit x86-64 target for a fixed deployment. An `Int` sum over `parMap` can reduce directly without allocating the mapped list.

The runtime automatically spreads helper threads across allowed CPUs, waits with UMWAIT and tries TSX RTM for work stealing where supported. Run `FASTHS_HW=off ./app` to use OS scheduling, software waits, CAS and baseline SIMD. Set `FASTHS_AFFINITY=off`, `FASTHS_WAIT=off` or `FASTHS_STEAL=off` to disable just one of the three new defaults. See [runtime options](docs/CONCURRENCY.md) for platform limits.

## GPU parallelism and native language models

On Linux and WSL2, run `make kuda-examples` to build the optional [KUDA library](rt/kuda/README.md) and two native examples. Programs using `withKUDA` link it automatically. The default selects CUDA on the first visible NVIDIA GPU with compute capability 7.0 or higher, with CPU fallback when the driver or a compatible device is absent. Existing `Control.Concurrent` operations stay on the CPU.

| Module | Guide in Chinese |
|---|---|
| `Control.KUDA` | [Tensors, device selection and measurements](docs/KUDA.zh-CN.md) |
| `AI.LLM` | [Train a character Transformer from scratch](docs/LLM_FROM_SCRATCH.zh-CN.md) |
| `AI.Qwen` | [Post-train Qwen3.5-2B with LoRA on a 6 GB GPU](docs/QWEN_LORA.zh-CN.md) |

```sh
make kuda-examples
build/tiny
make test-kuda
# With a compatible GPU
make test-kuda-gpu
python3 bench/kuda.py
```

These three additional modules use the external KUDA driver layer, which manages native handles, CPU simulation buffers and device memory and uses the C allocator and libm. The core allocation guarantee applies to FastHs-managed objects. The Qwen example requires a separate weight download and CUDA.

## Quick Start

| Host | Build tools |
|---|---|
| Linux x86-64 | Clang 18+, GNU Make, gzip |
| macOS on Apple Silicon or Intel | Xcode Command Line Tools (`xcode-select --install`), Make, gzip |
| Windows x64 | LLVM `clang.exe` targeting `x86_64-pc-windows-msvc`, Visual Studio C++ Build Tools and the Windows SDK |

The test suite and benchmark runner use Python 3.9+. Run these commands from the checkout.

**Linux and macOS**

```sh
git clone https://github.com/longlongyang/FastHs.git
cd FastHs
make bootstrap-check test
```

**Windows PowerShell (Native, Zero MSYS2, Zero-Config Toolchain Discovery)**

```powershell
git clone https://github.com/longlongyang/FastHs.git
cd FastHs
.\bootstrap\build.ps1 -Check -Test
```

`bootstrap\build.ps1` automatically discovers LLVM `clang.exe` and Visual Studio / Windows SDK (no Developer Command Prompt or MSYS2 required) and precompiles `rt/fastrt.o` for ~4x faster subsequent builds. `bin/fhs.exe` and `bin/fhsi.exe` also auto-locate `lib/`/`rt/` from their executable directory and auto-link `ws2_32` / `bcrypt` only when `Network.Socket` / `Crypto.Random` are used. Building alone takes `make` or `.\bootstrap\build.ps1`.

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

Windows PowerShell (no `FASTHS_DIR` needed)

```powershell
.\bin\fhs.exe -O2 hello.hs -o hello
.\hello.exe
```

### Interactive Shell (`fhsi`)

`make` / `bootstrap\build.ps1` also builds the self-hosted GHCi-style interactive shell `bin/fhsi` with **parity-or-better native terminal support across Linux, macOS, and Windows (PowerShell / Windows Terminal / cmd.exe / ConPTY — zero MSYS2)**: **Tab completion** (commands, modules, file paths, session bindings, builtins), **Up/Down persistent history** (`~/.fhsi_history` / `%USERPROFILE%\.fhsi_history`), **`Ctrl+R` incremental reverse history search**, UTF-8/CJK double-width editing, expression & `IO` evaluation with `it`, lexical `let` shadowing, multi-line `:{ ... :}`, `data`/`class`/`instance`/`import`, `:load`/`:reload`, `:type`, `:kind`, `:info`, `:browse`, `:set`, and one-shot `-e`:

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
| Scoped concurrency | [docs/CONCURRENCY.md](docs/CONCURRENCY.md) | [docs/CONCURRENCY.zh-CN.md](docs/CONCURRENCY.zh-CN.md) |
| Self-Hosting & Bootstrap Fixpoint | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) |
| Benchmarks | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) |

## Measured Performance

Measured on December 11, 2026 on Intel Core i7-13700 after adding linear `let`-bound list fusion, `reverse`/range/higher-order fusion, small value-ADT `SLoop` tail recursion, `fastcc` + small-struct register return, direct primitive class methods, and Windows `rt/fastrt.o` reuse. Heavy workloads on Linux x86-64 (WSL2 Ubuntu 24.04, clang 18.1.3, GHC 9.4.7), fastest of 5 runs / max peak RSS, all at `-O2`:

| Benchmark | Input | FastHs `-O2` (ms / KiB) | GHC `-O2` (ms / KiB) | C `-O2` (ms / KiB) | GHC / FastHs | FastHs / C |
|---|---:|---:|---:|---:|---:|---:|
| fib | 38 | **61.83** / 1,444 | 161.40 / 6,116 | 75.05 / 1,508 | **2.61x** | **0.82x** |
| loop | 100000000 | **53.72** / 1,448 | 211.33 / 6,280 | 59.56 / 1,512 | **3.93x** | **0.90x** |
| adt | 500000 | **50.12** / 1,448 | 151.50 / 10,344 | 49.90 / 1,512 | **3.02x** | **1.00x** |
| lists | 100000 | **1.43** / 1,452 | 31.53 / 15,304 | 22.81 / 8,552 | **22.10x** | **0.06x** |

- On native Windows x64 (i7-13700, LLVM clang 23.1.7 `-O2`), FastHs matches or beats C across all four core benchmarks (`fib 41` 0.95x, `loop 500M` 0.91x, `adt 500k` 1.00x, `lists 200k` **0.31x** = 3.26x faster than C), compiles single files in **201–239 ms** (~4x faster than before), emits **12.8–13.8 KB** PE binaries, and achieves **0 list allocations / 19.04x pure-compute speedup** on a 40M-element multi-stage `let` list pipeline. [Full cross-platform & historical benchmarks](docs/BENCHMARKS.md) · [List storage and append](docs/LANGUAGE.md#list-storage-and-append)

## Verification and allocation

- FastHs compiles its own modules. Run `make bootstrap-check` or `.\bootstrap\build.ps1 -Check` to compare stage 2 and stage 3 LLVM IR byte for byte against the checked-in seed. Each target platform needs its own run.
- FastHs allocates dynamic objects from a fixed-capacity region pool. The suite audits external symbols on ELF, Mach-O and PE and checks that integer programs omit floating-point runtime functions. [Runtime design](docs/DESIGN.md)
- Run `make test` or `.\bootstrap\build.ps1 -Test` for regressions. The suite requires all 20 negative MirCheck self-tests to produce their expected diagnostics and a valid export to pass. It also checks output and trap order across optimization levels, LLVM optimization guards, C and Python interop, interactive tools and binary imports.
- A region allocation still counts toward an entry's allocation budget. Use the [application verifier](qa/profile/README.md) to check a named entry for zero dynamic allocation, native stack usage and live region capacity.

## Known Limitations

- Ordinary compilation supports `foreign import ccall` and `foreign export ccall`. Explicit address conversions to `Int` erase pointer provenance. See [region and FFI restrictions](docs/LANGUAGE.md) before using raw pointers.
- Infinite list ranges are rejected. FastHs treats `~p` patterns as strict patterns.
- Local `let`/`where` bindings are monomorphic (polymorphic helpers must be lifted to top level); recursive local bindings must be functions.
- Pass `-Wall` to enable compile-time pattern exhaustiveness and redundancy warnings.
- Fall-through calls from deeply nested pattern matches consume native stack. The Linux build and tests raise the stack limit. macOS and Windows executables reserve a 256 MiB main-thread stack.

## License & Acknowledgments

Licensed under Apache-2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). The initial stage0 prototype of FastHs was built atop [augustss/MicroHs](https://github.com/augustss/MicroHs).
