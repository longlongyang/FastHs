**English** | [简体中文](README.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs

**FastHs** is a **strict, no-general-heap-allocation (no-`malloc`), no-tracing-GC** Haskell dialect and its **fully self-hosted** native compiler. It compiles source code through a typed, storage-annotated intermediate representation (MIR) to LLVM IR and links native executables with `clang`.

FastHs supports type inference, algebraic data types (ADTs), pattern matching, polymorphism, statically specialized higher-order functions, and capturing local lambdas. All closures are eliminated at compile time, all dynamic objects live in explicit LIFO static-pool regions (`withRegion`), and full static safety verification (MirCheck R1–R10) runs unconditionally even at `-O0`.

Use `class` to declare a single-parameter type class and `instance` to implement its methods for a type. The compiler specializes only the methods reachable from `main`. [Type class example](docs/LANGUAGE.md#single-parameter-type-classes)

`data` and `newtype` can derive structural comparisons and display with `deriving (Eq, Ord, Show)`. Enumerations can also derive `Enum` and `Bounded` for ranges such as `[Red..Blue]`. [Deriving instances](docs/LANGUAGE.md#deriving-instances)

`Float` and `Double` support IEEE 754 single and double precision. Expressions such as `printFloat (1.25e-2 * 2)` compile to native floating-point instructions at the selected precision. [Floating point and numeric inference](docs/LANGUAGE.md#floating-point-and-numeric-inference)

## Quick Start

Only `clang` (18+), `gzip`, and POSIX `make` are required (**no GHC and no MicroHs required**):

```sh
git clone https://github.com/longlong921/FastHs.git
cd FastHs
make                  # builds bin/fhs0 from bootstrap/fhs.ll.gz, then self-compiles bin/fhs
make bootstrap-check  # verifies byte-identical fixpoint between stage2, stage3, and seed
make test             # runs the full test suite
```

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

## Documentation Index

| Document | English (Default) | 简体中文 (Authoritative) |
|---|---|---|
| Project Overview | [README.md](README.md) | [README.zh-CN.md](README.zh-CN.md) |
| Language Reference (Dialect v0.2) | [docs/LANGUAGE.md](docs/LANGUAGE.md) | [docs/LANGUAGE.zh-CN.md](docs/LANGUAGE.zh-CN.md) |
| Compiler & Runtime Design | [docs/DESIGN.md](docs/DESIGN.md) | [docs/DESIGN.zh-CN.md](docs/DESIGN.zh-CN.md) |
| Self-Hosting & Bootstrap Fixpoint | [docs/BOOTSTRAP.md](docs/BOOTSTRAP.md) | [docs/BOOTSTRAP.zh-CN.md](docs/BOOTSTRAP.zh-CN.md) |
| Benchmarks | [docs/BENCHMARKS.md](docs/BENCHMARKS.md) | [docs/BENCHMARKS.zh-CN.md](docs/BENCHMARKS.zh-CN.md) |

## Benchmark Summary

Environment: Intel Core i7-9750H @ 2.60GHz, Ubuntu clang 18.1.3, GHC 9.12.4 (via Nix), Linux x86-64 (see [docs/BENCHMARKS.md](docs/BENCHMARKS.md)).

### Runtime Performance (Standard Workloads)

| Benchmark | Input | FastHs `-O2` (ms / RSS) | GHC 9.12 `-O2` (ms / RSS) | MicroHs (ms / RSS) | C `clang -O2` (ms / RSS) | vs. GHC `-O2` | vs. MicroHs | vs. C `-O2` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `fib` | `32` | **9.48 ms** / 1388 KB | 21.13 ms / 5584 KB | 1204.30 ms / 789624 KB | 9.23 ms / 1700 KB | **2.23x** | **127.0x** | 1.03x |
| `loop` | `5000000` | **8.72 ms** / 1388 KB | 40.74 ms / 5696 KB | 2618.77 ms / 789544 KB | 8.70 ms / 1700 KB | **4.67x** | **300.3x** | 1.00x |
| `adt` | `50000` | **19.92 ms** / 1388 KB | 26.91 ms / 9724 KB | 1777.11 ms / 789620 KB | 7.97 ms / 1700 KB | **1.35x** | **89.2x** | 2.50x |
| `lists` | `50000` | 35.60 ms / **6580 KB** | **26.66 ms** / 11420 KB | 1072.20 ms / 789576 KB | 17.69 ms / 5284 KB | **0.75x** | **30.1x** | 2.01x |

> Heavy steady-state workloads (excluding startup overhead): `fib 38` **2.23x**, `loop 100000000` **5.98x**, `adt 500000` **1.20x**, `lists 100000` **0.69x** vs. GHC 9.12 `-O2`; binary size **27–31 KB** vs. GHC **1.3 MB**.

### Compile Speed

| Target | Compiler | Compile Time |
|---|---|---:|
| `bench/fasths/adt.hs` | FastHs self-hosted (`bin/fhs -O2`) | **383.8 ms** |
| `bench/haskell/adt.hs` | GHC 9.12.4 (`ghc -O2`) | 640.7 ms |
| `bench/fasths/adt.hs` | FastHs stage0 (MicroHs-hosted, `-O2`) | 1134.1 ms |
| `bench/haskell/adt.hs` | MicroHs (`mhs` + `cc -O3`) | 28467.1 ms |
| `src/Main.hs` (17 modules, `-S`) | FastHs self-hosted (`bin/fhs -O1 -S`) | **1060.3 ms** |
| `src/Main.hs` (17 modules, `-S`) | FastHs stage0 (MicroHs-hosted, `-O1 -S`) | 47889.9 ms |

## Status & No-Allocation Guarantee

- FastHs **compiles all its own modules** (`src/Main.hs` and `src/Fhs/*.hs`). Stage2 and stage3 emit byte-identical LLVM IR. The stage0 snapshot is preserved under Git tag `stage0-microhs`.
- **No general heap allocation / no tracing GC**: `tests/run.sh` verifies via `nm` that neither generated binaries nor `rt/fastrt.c` reference `malloc`/`calloc`/`realloc`/`free`/`mmap`/`sbrk`/stdio/GC symbols; the self-hosted `bin/fhs` binary itself only links raw POSIX syscalls.
- The **test suite** (`make test`) covers MirCheck, execution at `-O0` and `-O2`, compile-time diagnostics, runtime traps, no-allocation symbol checks, and the method definitions present in emitted LLVM IR.

## Known Limitations

- Record syntax, list comprehensions, and infinite list ranges are explicitly rejected at compile time.
- Local `let`/`where` bindings are monomorphic (polymorphic helpers must be lifted to top level); recursive local bindings must be functions.
- Join-point fall-through calls (`$fail`) generated for multi-row nested pattern matches are normal calls rather than loops; setting `ulimit -s unlimited` is recommended for deep recursion (handled automatically by `Makefile`).
- The self-hosted compiler defaults to a demand-paged 4 GiB virtual `.bss` pool. Peak RSS during self-compilation was about 1.22 GiB. For pools ≥ 2 GiB the compiler automatically passes `-mcmodel=medium -no-pie`.
- Currently targets Linux x86-64 with `clang`.

## License & Acknowledgments

Licensed under Apache-2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE). The initial stage0 prototype of FastHs was built atop [augustss/MicroHs](https://github.com/augustss/MicroHs).
