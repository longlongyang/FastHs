# Native C ABI and marshaling checks

From the repository root, build FastHs and run
`python3 qa/abi/check.py --report build/qa/abi.json`. Set `FHS` and `CLANG`
to select a compiler and native toolchain. Missing tools, unsupported hosts,
compiler diagnostics, unexpected exits, and incomplete coverage fail the gate.

The probe compares the declarations and definitions emitted by FastHs with
Clang's independent C lowering on the same host. It then runs linked native
calls at all three optimization levels. Coverage includes signed and unsigned
narrow values, nested newtypes and aliases, recursive type rejection,
dynamic calls, floats, doubles, integer register spills, a
borrowed two-element array and callbacks into FastHs. The contract in
`probes.json` describes these test fixtures only. No production foreign
function is approved by this suite. Host-dependent C aliases such as
`CLong` and `CWchar` are outside the fixed-width probe.

`Marshal.hs` runs with a private runtime copy. The adapter checks every
armed copy against the expected source and length before delegating to the
real helper. A control deliberately expects 7 bytes for a valid 8-byte copy.
The gate requires the exact diagnostic and exit status 1. The other cases
cover growth, shrinkage, null/empty buffers, alignment, overflow and region
capacity boundaries.

A marshaled allocation stores its original logical size immediately before
the payload. It reserves an additional 8 bytes by default, or one alignment
unit for over-aligned data, before final region rounding. Alignment must be
a positive power of two. Resizing requires null or a live unmodified
allocation base from this allocator. Callers remain responsible for valid
`Storable` definitions, pointer provenance, readable and writable extents,
and region lifetime. Raw or interior pointers cannot be validated from the
size word. These low-level APIs remain outside the safe compiler profile.
