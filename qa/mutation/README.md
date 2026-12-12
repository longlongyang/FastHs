# Compiler mutation and scalar translation checks

Build `bin/fhs` and `rt/fastrt.o`, then run from the repository root with matching LLVM tools on PATH.

```sh
python3 -m pip install z3-solver==4.13.3.0
python3 -m unittest discover -s qa/mutation
python3 qa/mutation/run.py --require-z3 --report build/qa/mutation.json
```

Add `--require-alive2` when the gate requires Alive2. Point `ALIVE_TV` at a compatible standalone `alive-tv`. Override `FHS`, `CLANG`, `OPT` or `LLVM_EXTRACT` for versioned tools. A mandatory unavailable prover returns status `pending` and exit 2. An optional missing tool has its own pending result. A counterexample on the intended transformation or a missed negative control fails the run.

Each entry in `mutants.py` changes one source site in a private copy of the compiler modules. The runner builds the selected verifier and lowering functions with the current FastHs compiler. The unmodified probe must accept a frame exactly at budget, reject invalid MIR, and execute the tail swap and recursive-list order checks correctly. A mutation counts as detected only for its exact expected diagnostic and exit status. Compile errors, stale edit sites, timeout and unexpected termination fail the gate. The denominator covers only this reviewed set of non-equivalent edits. Probe binaries are disposable and their hashes are retained.

The runner extracts two branch-free scalar kernels from verified LLVM IR. It optimizes each isolated function at O2 and verifies it again. The Z3 checks compare each version of `Arithmetic.mix` and the replay fixture `Zero.step` with `5*x + y` and `33*x + y` respectively over all pairs of 64-bit inputs, with modular arithmetic. The parser accepts only a narrow instruction subset. Alive2 checks LLVM refinement of the extracted function. Both validators must detect a one-bit output change. These results assume correct extraction, the stated wrapping semantics, the checker implementations and solvers. They do not establish correctness of other specializations, the export bridge, arbitrary LLVM, or machine code.
