# FastHs Stage0 (Historical Bootstrap Compiler)

This directory archives the historical **stage0** FastHs compiler built on top of [MicroHs](https://github.com/augustss/MicroHs) (reusing MicroHs's parser and typechecker while compiling through FastHs's own Core, Spec, MIR, MirCheck, and LLVM backend).

It builds inside a MicroHs checkout by overlaying these files and running:

```sh
make bin/mhs && make -f Makefile.fasths bin/fhs
make -f Makefile.fasths fasttest
```

Once the self-hosted compiler (stage1) reaches its bootstrap fixpoint, `stage0/` is archived in git history under tag `stage0-microhs` and removed from the active tree.
