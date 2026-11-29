**English** | [简体中文](BOOTSTRAP.zh-CN.md)

> **Note:** The Chinese version is authoritative; if the versions differ, the Chinese version prevails.

# FastHs Self-Hosting & Bootstrap Guide

## 1. Bootstrap Architecture & Seed

FastHs is **fully self-hosted**. The repository includes a deterministic LLVM IR seed at `bootstrap/fhs.ll.gz` (1.32 MiB after compressing the stage2 fixpoint with `gzip -9 -n`). Building from the seed requires `clang`, `gzip`, and `make`.

Three-stage bootstrap pipeline:

```mermaid
flowchart LR
    Seed["bootstrap/fhs.ll.gz + rt/fastrt.c"] -->|"clang -O1"| Fhs0["bin/fhs0 (stage1 seed)"]
    Fhs0 -->|"compile src/Main.hs"| Fhs["bin/fhs + bin/fhs.ll (stage2)"]
    Fhs -->|"compile src/Main.hs -S"| Fhs3["build/fhs-stage3.ll (stage3)"]
    Fhs -.->|"cmp byte-identical"| Fhs3
    Seed -.->|"cmp matches seed"| Fhs
```

## 2. Build & Verification Commands

```sh
# 1. Build bin/fhs0 from the seed, then self-compile bin/fhs
make

# 2. Fixpoint check: recompile src/Main.hs with bin/fhs and byte-compare stage2, stage3, and seed
make bootstrap-check

# 3. Run the full test suite using the self-hosted bin/fhs
make test

# 4. Run benchmarks (compares FastHs vs C -O2 when MicroHs is absent)
make bench

# 5. Clean build artifacts
make clean
```

> **Stack depth note**: Because join-point fall-through calls (`$fail`) for multi-row nested pattern matches are normal calls rather than loops, running the compiler with `ulimit -s unlimited` is recommended (`Makefile` sets this automatically).

## 3. Verified Fixpoint Evidence

The seed and both self-hosted stages were verified on Linux x86-64 (Intel Core i7-9750H, clang 18.1.3).

- Stage2 emitted `10.55 MiB` of stage3 LLVM IR in `1.45 s` (`0.78 s` user, `0.64 s` sys) with a peak RSS of `1,278,352 KiB`.
- Compiling and linking the stage2 `bin/fhs` took `15.06 s` and produced an `920 KiB` native executable.
- **Byte-for-byte comparison**: both `cmp bin/fhs.ll build/fhs-stage3.ll` and `gzip -dc bootstrap/fhs.ll.gz | cmp - bin/fhs.ll` exit 0.
- **Fixpoint SHA-256**:

```text
6c16eab886ed3728c3c253711122e9fe4c002976b7073284525cbcf0f71998a4  bin/fhs.ll
6c16eab886ed3728c3c253711122e9fe4c002976b7073284525cbcf0f71998a4  build/fhs-stage3.ll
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
