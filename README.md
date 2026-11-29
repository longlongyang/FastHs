**English** | [简体中文](README.zh-CN.md)

> **Note**: This documentation is available in English and Chinese. **The Chinese version is authoritative; if the versions differ, the Chinese version prevails.**

# FastHs

**FastHs** is a native compiler for a **strict, no-general-heap-allocation (no `malloc`, no tracing GC)** Haskell dialect. It compiles source code through a typed MIR with static safety verification into LLVM IR and links against a minimal zero-allocation C runtime.

## Key Features

- **Strict Evaluation (Call-by-Value)**: Arguments, `let`/`where` bindings, and `case` scrutinees are evaluated strictly; `&&`/`||` short-circuit when applied directly to two syntactic arguments.
- **Compile-Time Closure Elimination & Monomorphization**: Captured variables of local lambdas and statically specializable higher-order functions are flattened into ordinary parameters with no heap closures; illegal escapes (closures stored in data, unbounded specialization) are rejected at compile time.
- **Explicit Storage & Stack Safety Verification (MIR + MirCheck)**: Structured MIR carries explicit types and storage classes (`reg`/`slot`/`param_val`/`param_ref`), and static verification (types, read-only parameters, definite initialization, control-flow completeness, aggregate non-aliasing, stack frame capacity limits, and non-escaping references) is enforced at both `-O0` and `-O2`.
- **Zero General Heap Allocation & No Tracing GC**: Generated executables and their runtime do not call `malloc`/`free`/`mmap` or use any tracing garbage collector.

## Compilation Pipeline

```mermaid
flowchart LR
    Src["FastHs Source (.hs)"] --> Frontend["Parse & Type Check"]
    Frontend --> Core["Core + Monomorphization + Closure Elimination"]
    Core --> MIR["MIR + Scalar Tail-Recursion Loop Lowering"]
    MIR --> Check["MirCheck Static Safety Verifier"]
    Check --> LLVM["LLVM 18 IR (.ll)"]
    LLVM --> Native["clang + Zero-Alloc Runtime -> Native Binary"]
```

## Current Status

- **Stage0 (MicroHs-bootstrapped)**: End-to-end compilation and 29 automated tests passing (archived in `stage0/` and git tag `stage0-microhs`).
- **Stage1 (Self-hosting in progress)**: Extending the dialect to v0.2 (explicit region-backed recursive data, strings, lists, file/process I/O) and implementing the self-hosted compiler to remove the dependency on MicroHs.

## Benchmark Summary (Stage0)

Environment: Intel Core i7-9750H, Clang 18.1.3, minimum wall time and maximum RSS across 3 runs. See [Benchmarks](docs/BENCHMARKS.md) for details.

| Benchmark | Input | FastHs -O2 (ms / RSS) | MicroHs (ms / RSS) | C clang -O2 (ms / RSS) | Speedup vs MicroHs |
|---|---:|---:|---:|---:|---:|
| `fib` (naive recursion) | `32` | 9.50 ms / 1252 KB | 1222.00 ms / 789560 KB | 9.96 ms / 1700 KB | **128.6x** |
| `loop` (scalar tail-rec sum) | `5000000` | 8.05 ms / 1252 KB | 2649.63 ms / 789620 KB | 8.38 ms / 1700 KB | **329.1x** |
| `adt` (Collatz + ADT + generic HOF) | `50000` | 18.79 ms / 1252 KB | 1794.17 ms / 789508 KB | 7.41 ms / 1700 KB | **95.5x** |

## Quick Start (Stage0)

The stage0 snapshot is preserved in `stage0/`. Inside a MicroHs checkout with `stage0/` overlaid:

```sh
make bin/mhs && make -f Makefile.fasths bin/fhs
FASTHS_DIR=$PWD bin/fhs -O2 fasttests/ok/lambda.hs -o /tmp/lam && echo 5 | /tmp/lam
make -f Makefile.fasths fasttest
```

## Documentation

- [Benchmarks (English)](docs/BENCHMARKS.md) | [性能基准（中文）](docs/BENCHMARKS.zh-CN.md)

## License

Licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE).
