"""Run the same compiler, runtime and code generation checks on every host."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("FASTHS_DIR", TESTS.parent)).resolve()
WIN = os.name == "nt"
MAC = sys.platform == "darwin"
EXT = ".exe" if WIN else ""
FHS = Path(os.environ.get("FHS", ROOT / "bin" / ("fhs" + EXT))).resolve()
RT = Path(os.environ.get("RT_C", ROOT / "rt/fastrt.c")).resolve()
CLANG = os.environ.get("CLANG", "clang")
ENV = dict(os.environ, FASTHS_DIR=str(ROOT), FASTHS_TEST_ENV="hello_env")
ENV.pop("FASTHS_TEST_UNSET_999", None)
passed = failed = 0


def check(label, condition, detail=""):
    global passed, failed
    if condition:
        passed += 1
        print("PASS", label)
    else:
        failed += 1
        print("FAIL", label, detail, sep="\n  ")


def run(cmd, *, env=ENV, cwd=TESTS, data=b""):
    return subprocess.run(cmd, cwd=cwd, env=env, input=data, capture_output=True)


def checked(cmd, **kwargs):
    proc = run(cmd, **kwargs)
    if proc.returncode:
        raise RuntimeError(f"{cmd[0]} exited {proc.returncode}\n{(proc.stderr + proc.stdout).decode(errors='replace')}")
    return proc.stdout


def ir_checks(base, ir):
    if base == "class":
        count = len(re.findall(r"^define .*@fh[0-9]+_ClassSupport_API_score_inst_Int\(", ir, re.M))
        check("class specialization shares reachable methods", count == 1 and
              not re.search(r"unusedMethod|score_inst_Str|unused (default|Int) method", ir))
    if base == "deriving":
        count = len(re.findall(r"^define .*@fh[0-9]+_FastPrelude____inst__DerivingSupport_Models_Tree_a_\(", ir, re.M))
        check("derived specialization and erased newtypes", count == 1 and
              not re.search(r"Dormant|HiddenConstructor|show(Prec)?_inst_Deriving_Singleton", ir) and
              re.search(r"^define internal i64 @fh[0-9]+_FastPrelude_maxBound_inst_DerivingSupport_Models_Age\(\)", ir, re.M))
    if base == "float":
        check("native float operations and compile-time literals",
              all(op in ir for op in ("fdiv float ", "fadd double ", "fcmp une double ")) and
              not re.search(r"call .*@fast_rt_(f(32|64)_parse|decimal_bits)\(", ir))


def program(src, opt, tmp):
    base = src.stem
    prefix = tmp / f"{src.parent.name}_{base}_{opt}"
    exe = Path(str(prefix) + EXT)
    label = f"{src.relative_to(TESTS)} (-{opt})"
    env = ENV.copy()
    if WIN and base == "lambda" and opt == "O2":
        env["_LINK_"] = env.get("_LINK_", "") + f' "/MAP:{tmp / "lambda.map"}"'
    checked([FHS, "-" + opt, src.relative_to(TESTS), "-o", exe if opt == "O2" else prefix], env=env)
    ir = prefix.with_suffix(".ll").read_text(encoding="utf-8")
    bad = [s for s in ir.splitlines() if s.startswith("declare ") and not re.search(r"@(fast_rt_|llvm\.)", s)]
    if bad:
        check(label + " declarations", False, bad)
        return
    if opt == "O0":
        ir_checks(base, ir)
    args = src.with_suffix(".args")
    stdin = src.with_suffix(".in")
    proc = run([exe] + (args.read_text().split() if args.exists() else []),
               data=stdin.read_bytes() if stdin.exists() else b"")
    if src.parent.name == "rt":
        expected = src.with_suffix(".err").read_bytes().strip()
        check(label, proc.returncode == 1 and expected in proc.stderr,
              f"exit {proc.returncode}, expected {expected!r}, stderr {proc.stderr!r}")
    else:
        expected = src.with_suffix(".out").read_bytes()
        check(label, proc.returncode == 0 and proc.stdout == expected,
              f"exit {proc.returncode}, expected {expected!r}, stdout {proc.stdout!r}, stderr {proc.stderr!r}")


def symbol_tool(name):
    # Official Windows LLVM installs its inspection tools alongside clang.
    cc = Path(shutil.which(CLANG) or CLANG).resolve()
    sibling = cc.with_name(name + EXT)
    return str(sibling) if sibling.is_file() else name


def audit(tmp):
    exe = tmp / ("ok_lambda_O2" + EXT)
    nm = symbol_tool("llvm-nm" if WIN else "nm")
    if WIN:
        imports = checked([symbol_tool("llvm-readobj"), "--coff-imports", exe]).decode()
        symbols = re.findall(r"^\s*Symbol: (\S+)", imports, re.M)
        linked = (tmp / "lambda.map").read_bytes()
    else:
        flags = ["-u"] if MAC else ["-D", "--undefined-only"]
        symbols = [s.split()[-1] for s in checked([nm, *flags, exe]).decode().splitlines() if s.strip()]
        if MAC:
            symbols = [s[1:] if s.startswith("_") else s for s in symbols]
        linked = checked([nm, exe])
    alloc = re.compile(r"^(malloc|calloc|realloc|free|mmap|sbrk|brk|memalign|posix_memalign|aligned_alloc|valloc)(@|$)|^_Zn")
    bad = [s for s in symbols if alloc.search(s)]
    check("allocator imports in lambda executable", symbols and not bad, bad)
    check("integer-only executable omits float runtime",
          not re.search(rb"fast_rt_(f32_|f64_|decimal_bits)", linked) and
          b"invalid floating-point input" not in exe.read_bytes())

    obj = tmp / "fastrt.o"
    flags = ["-fms-runtime-lib=dll"] if WIN else []
    checked([CLANG, "-O2", "-fno-stack-protector", "-fno-builtin", *flags, "-c", RT, "-o", obj])
    imports = {s.split()[-1] for s in checked([nm, "-u", obj]).decode().splitlines() if s.strip()}
    if WIN:
        imports = {s.removeprefix("__imp_") for s in imports}
        allowed = """fast_main _fltused _errno _exit _read _write _wsopen_s _close _lseeki64 _setmode
                     MultiByteToWideChar WideCharToMultiByte CompareStringOrdinal VirtualAlloc
                     CreateProcessW CloseHandle WaitForSingleObject GetExitCodeProcess"""
    else:
        if MAC:
            imports = {s[1:] if s.startswith("_") else s for s in imports}
        allowed = "fast_main write read open close lseek _exit fork execve waitpid"
        allowed += " __error _NSGetEnviron" if MAC else " __errno_location environ"
    check("runtime object imports", imports and not imports.difference(allowed.split()),
          sorted(imports.difference(allowed.split())))


def suite(tmp):
    ENV["TMPDIR"] = str(tmp)
    child = tmp / ("process child" + EXT)
    ENV["FASTHS_TEST_CHILD"] = str(child)
    checked([FHS, "process_child.hs", "-o", child])
    msg = checked([FHS, "--selftest-mircheck"])
    check("MirCheck self-test", b"mircheck selftest: 7/7 rejected as expected" in msg, msg)
    for group in ("ok", "rt"):
        for src in sorted((TESTS / group).glob("*.hs")):
            for opt in ("O0", "O2"):
                try:
                    program(src, opt, tmp)
                except (OSError, RuntimeError) as e:
                    check(f"{src.name} (-{opt})", False, e)
    for src in sorted((TESTS / "err").glob("*.hs")):
        first = src.read_text(encoding="utf-8").splitlines()[0]
        flags = first[len("-- FLAGS:"):].split() if first.startswith("-- FLAGS:") else []
        proc = run([FHS, *flags, src.relative_to(TESTS), "-o", tmp / "err"])
        expected = src.with_suffix(".err").read_bytes().strip()
        check(str(src.relative_to(TESTS)), proc.returncode != 0 and expected in proc.stderr,
              f"exit {proc.returncode}, expected {expected!r}, stderr {proc.stderr!r}")
    # A sibling import through an absolute, native source path; omit -o.
    source = tmp / "main test.hs"
    source.write_text("module Main where\nimport Helper\nmain = printInt answer\n", encoding="utf-8")
    (tmp / "Helper.hs").write_text("module Helper where\nanswer = 42\n", encoding="utf-8")
    checked([FHS, source], cwd=tmp)
    binary = tmp / ("a.exe" if WIN else "a.out")
    check("default output and sibling import in a Unicode path", checked([binary]) == b"42\n")
    audit(tmp)


if __name__ == "__main__":
    if sys.stdout.encoding and hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="backslashreplace")
    with tempfile.TemporaryDirectory(prefix="FastHs tests ") as directory:
        tmp = Path(directory) / "路径"
        tmp.mkdir()
        suite(tmp)
    print(f"\nSummary: {passed} passed, {failed} failed")
    sys.exit(bool(failed))
