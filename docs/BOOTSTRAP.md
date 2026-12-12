**English** | [简体中文](BOOTSTRAP.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Self-Hosting & Bootstrap Guide

## 1. Bootstrap Architecture & Seed

FastHs is **fully self-hosted**. The repository includes a deterministic LLVM IR seed at `bootstrap/fhs.ll.gz` (2.13 MiB / 2,229,832 bytes after compressing the stage2 fixpoint with `gzip -9 -n`). All four native targets use the same seed.

Three-stage bootstrap pipeline:

```mermaid
flowchart LR
    Seed["bootstrap/fhs.ll.gz + rt/fastrt.c"] -->|"clang -O1"| Fhs0["bin/fhs0 (stage1 seed)"]
    Fhs0 -->|"compile src/Main.hs"| Fhs["bin/fhs + bin/fhs.ll (stage2)"]
    Fhs -->|"compile src/Main.hs -S"| Fhs3["build/fhs-stage3.ll (stage3)"]
    Fhs -.->|"cmp byte-identical"| Fhs3
    Seed -.->|"cmp matches seed"| Fhs
```

## 2. Build and verify

On Linux and macOS, `make` builds the compiler and `make bootstrap-check test` verifies the fixpoint and runs the tests. On Windows x64, run the following command in PowerShell. Omit `-Check -Test` to build the compiler alone.

```powershell
.\bootstrap\build.ps1 -Check -Test
```

Every host compiles `src/Main.hs` from the checkout using the same relative paths and writes the LLVM IR in binary mode. On Windows, `bootstrap\build.ps1` automatically discovers LLVM `clang.exe`, Visual Studio (including Insiders / Build Tools), and the Windows SDK, and precompiles `rt/fastrt.o` and `rt/parallel.o` with zero MSYS2 required; `fhs` also auto-discovers `lib/` and `rt/` from its executable directory. [Platform prerequisites](../README.md#quick-start)

## 3. Verified fixpoint

Linux x86-64, Windows x64, macOS arm64 and macOS x86-64 compare the decompressed seed, `bin/fhs.ll` and `build/fhs-stage3.ll` byte for byte. Each file is 18,693,182 bytes and has SHA-256

```text
49d09617e643e8113ee6c75205d763055ca24ea2b1088d49f5e570b3c25a74fd
```

## 4. Updating the Seed (`update-seed`)

After modifying `src/` or `lib/FastPrelude.hs`:

```sh
make clean
make                   # build new bin/fhs using the previous seed bin/fhs0
make update-seed       # verify stage2/stage3 fixpoint and regenerate bootstrap/fhs.ll.gz
make clean && make && make bootstrap-check && make test
```

> Note: If a source change alters codegen so that `bin/fhs.ll` (produced by the old seed) differs from `build/fhs-stage3.ll` (produced by the new `bin/fhs`), run one extra stage (`bin/fhs` -> `bin/fhs2` -> `fhs3.ll`), verify `cmp` reaches fixpoint, compress `fhs2.ll` into `bootstrap/fhs.ll.gz`, and verify with `make clean && make && make bootstrap-check`.

## 5. History & Note on Frontend Replacement

- **Bootstrapping `deriving`** used the preceding seed and its matching `FastPrelude` to build a compiler that recognized the new syntax. That compiler then loaded the new Prelude and recompiled itself to the verified fixpoint. The current seed reads the library's deriving clauses directly.
- **Stage0 prototype (tag `stage0-microhs`)**: FastHs's first working prototype (stage0) reused MicroHs's parser and typechecker and wired them into the FastHs `Core -> Spec -> Mir -> MirCheck -> LLVM` backend. That snapshot is preserved in Git history under tag `stage0-microhs`.
- **Frontend replacement for self-hosting**: Removing MicroHs and achieving full self-hosting necessarily replaced MicroHs's parser and typechecker frontend with FastHs's own frontend (`Lexer`, `Layout`, `Parser`, `Loader`, `Rename`, `Desugar`, `Types`, `Infer`) written directly in the FastHs dialect, while preserving dialect v0.2 semantics, type inference, ADTs, pattern matching, polymorphism, and static higher-order specialization.
