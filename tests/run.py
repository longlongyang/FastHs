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
          not re.search(rb"fast_rt_(f32_|f64_|decimal_bits)", linked))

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


def ffi_test(tmp):
    c_src = tmp / "ffi_helper.c"
    c_src.write_text(
        "#include <stdint.h>\n"
        "#include <errno.h>\n"
        "int32_t c_counter = 100;\n"
        "int32_t c_finalizer_sum = 0;\n"
        "int32_t c_add(int32_t a, int32_t b) { return a + b; }\n"
        "double c_fma(double a, double b, double c) { return a * b + c; }\n"
        "int32_t c_sum_arr(const int32_t *p, int32_t n) {\n"
        "  int32_t s = 0; for (int32_t i = 0; i < n; i++) s += p[i]; return s;\n"
        "}\n"
        "void c_finalizer(void *p) { c_finalizer_sum += *(int32_t *)p; }\n"
        "typedef int32_t (*cb_t)(int32_t);\n"
        "extern int32_t hs_triple(int32_t x);\n"
        "int32_t c_call_hs_triple(int32_t x) { return hs_triple(x) + 5; }\n"
        "int32_t c_apply_cb(cb_t f, int32_t x) { return f(x) + 1; }\n"
        "cb_t c_get_cb(void) { return (cb_t)&c_call_hs_triple; }\n"
        "int32_t c_fail_enoent(void) { errno = ENOENT; return -1; }\n",
        encoding="utf-8",
    )
    hs_src = tmp / "FfiMain.hs"
    hs_src.write_text(
        "module Main where\n"
        "import Prelude\n"
        "import Foreign\n"
        "import Foreign.C\n"
        "import System.IO.Error\n"
        'foreign import ccall "c_add" cAdd :: CInt -> CInt -> CInt\n'
        'foreign import ccall "c_fma" cFma :: CDouble -> CDouble -> CDouble -> CDouble\n'
        'foreign import ccall "c_sum_arr" cSumArr :: Ptr CInt -> CInt -> IO CInt\n'
        'foreign import ccall "&c_counter" pCounter :: Ptr CInt\n'
        'foreign import ccall "&c_finalizer_sum" pFinSum :: Ptr CInt\n'
        'foreign import ccall "&c_finalizer" pFinalizer :: FinalizerPtr CInt\n'
        'foreign import ccall "c_call_hs_triple" cCallHs :: CInt -> IO CInt\n'
        'foreign import ccall "c_apply_cb" cApplyCb :: FunPtr (CInt -> CInt) -> CInt -> IO CInt\n'
        'foreign import ccall "c_get_cb" cGetCb :: IO (FunPtr (CInt -> IO CInt))\n'
        'foreign import ccall "dynamic" mkDyn :: FunPtr (CInt -> IO CInt) -> CInt -> IO CInt\n'
        'foreign import ccall "c_fail_enoent" cFailEnoent :: IO CInt\n'
        "hsTriple :: CInt -> CInt\n"
        "hsTriple x = x * 3\n"
        'foreign export ccall "hs_triple" hsTriple :: CInt -> CInt\n'
        'foreign import ccall "&hs_triple" pHsTriple :: FunPtr (CInt -> CInt)\n'
        "main :: IO ()\n"
        "main = withRegion 8388608 $ do\n"
        "  print (cAdd 19 23, cFma 2.5 4.0 1.25)\n"
        "  v0 <- peek pCounter\n"
        "  poke pCounter (v0 + 7)\n"
        "  v1 <- peek pCounter\n"
        "  s <- withArray ([10, 20, 30, 40] :: [CInt]) (\\p -> cSumArr p 4)\n"
        "  r1 <- cCallHs 10\n"
        "  r2 <- cApplyCb pHsTriple 10\n"
        "  fp <- cGetCb\n"
        "  r3 <- mkDyn fp 7\n"
        "  pBox <- new (55 :: CInt)\n"
        "  fptr <- newForeignPtr pFinalizer pBox\n"
        "  finalizeForeignPtr fptr\n"
        "  fs <- peek pFinSum\n"
        "  resetErrno\n"
        '  er <- tryIOError (throwErrnoIfMinus1 "c_fail_enoent" cFailEnoent)\n'
        "  let dne = case er of { Left e -> isDoesNotExistError e; Right _ -> False }\n"
        "  print (v0, v1, s, r1, r2, r3, fs, dne)\n",
        encoding="utf-8",
    )
    expected = b"(42,11.25)\n(100,107,100,35,31,26,55,True)\n"
    for opt in ("O0", "O2"):
        exe = tmp / f"ffi_test_{opt}{EXT}"
        try:
            checked([FHS, "-" + opt, hs_src, c_src, "-o", exe], cwd=tmp)
            proc = run([exe], cwd=tmp)
            check(f"FFI C interop (-{opt})", proc.returncode == 0 and proc.stdout == expected,
                  f"exit {proc.returncode}, stdout {proc.stdout!r}, stderr {proc.stderr!r}")
        except (OSError, RuntimeError) as e:
            check(f"FFI C interop (-{opt})", False, e)


def fhsi_test(tmp):
    fhsi = Path(os.environ.get("FHSI", FHS.with_name("fhsi" + EXT))).resolve()
    if not fhsi.is_file():
        check("fhsi interactive REPL", False, f"missing executable: {fhsi}")
        return
    env = dict(ENV, FHS=str(FHS), TMPDIR=str(tmp), TEMP=str(tmp))
    demo = tmp / "ReplDemo.hs"
    demo.write_text(
        "module ReplDemo where\n"
        "square :: Int -> Int\n"
        "square n = n * n\n",
        encoding="utf-8",
    )
    script = (
        "1 + 2\n"
        "it * 10\n"
        "let x = 10\n"
        "let f y = y + x\n"
        "let x = x + 5\n"
        "(f 1, x)\n"
        "let z = 6 in z * 7\n"
        "double n = n * 2\n"
        "double 21\n"
        ":{\n"
        "fact :: Integer -> Integer\n"
        "fact 0 = 1\n"
        "fact n = n * fact (n - 1)\n"
        ":}\n"
        "fact 10\n"
        "data Box = Box Int deriving (Show, Eq)\n"
        "Box 7 == Box 7\n"
        "putStrLn \"repl_io_ok\"\n"
        "return 99\n"
        "1 + True\n"
        "let bad = 1 + \"nope\"\n"
        "(+ 1)\n"
        "(f 1, x)\n"
        ":t map\n"
        ":t (>>=)\n"
        ":t fmap\n"
        ":t foldr\n"
        ":k Either Int\n"
        ":k Monad\n"
        ":i (+)\n"
        ":i Maybe\n"
        "import Data.List\n"
        "sort [3, 1, 4, 1, 5]\n"
        f":load {demo}\n"
        "square 9\n"
        ":t square\n"
        ":b\n"
        ":q\n"
    ).encode("utf-8")
    proc = run([fhsi, "-q"], env=env, cwd=tmp, data=script)
    out = proc.stdout.decode(errors="replace")
    err = proc.stderr.decode(errors="replace")
    needed = [
        "3",
        "30",
        "(11,15)",
        "42",
        "3628800",
        "True",
        "repl_io_ok",
        "99",
        "map :: (a -> b) -> [a] -> [b]",
        "(>>=) :: Monad m => m a -> (a -> m b) -> m b",
        "fmap :: Functor f => (a -> b) -> f a -> f b",
        "foldr :: Foldable t => (a -> b -> b) -> b -> t a -> b",
        "Either Int :: * -> *",
        "Monad :: (* -> *) -> Constraint",
        "infixl 6 +",
        "data Maybe a = Nothing | Just a",
        "[1,1,3,4,5]",
        "Loaded: ReplDemo",
        "81",
        "square :: Int -> Int",
    ]
    missing = [s for s in needed if s not in out]
    check("fhsi interactive REPL session",
          proc.returncode == 0 and not missing and "No instance for (Show" in err,
          f"rc={proc.returncode}, missing={missing}, err={err[:200]!r}")
    oneshot = run([fhsi, "-e", "sum [1..100 :: Int]", "-e", ":t Just"], env=env, cwd=tmp)
    os_out = oneshot.stdout.decode(errors="replace")
    check("fhsi -e one-shot evaluation",
          oneshot.returncode == 0 and "5050" in os_out and "Just :: a -> Maybe a" in os_out,
          f"rc={oneshot.returncode}, out={os_out!r}, err={oneshot.stderr.decode(errors='replace')!r}")
    if not WIN:
        import pty, select, time
        hist = tmp / "fhsi_pty_history"
        penv = dict(env, FHSI_HISTFILE=str(hist))

        def read_until(fd, needle, timeout=8.0):
            buf = b""
            end = time.time() + timeout
            while time.time() < end:
                r, _, _ = select.select([fd], [], [], 0.1)
                if r:
                    try:
                        chunk = os.read(fd, 4096)
                        if not chunk:
                            break
                        buf += chunk
                        if needle in buf:
                            return buf
                    except OSError:
                        break
            return buf

        m, s = pty.openpty()
        p = subprocess.Popen([str(fhsi), "-q"], stdin=s, stdout=s, stderr=s, env=penv, cwd=tmp, close_fds=True)
        os.close(s)
        try:
            read_until(m, b"fhsi> ")
            os.write(m, b"10 + 5\r")
            o1 = read_until(m, b"15\r\n\rfhsi> ")
            os.write(m, b"\x1b[A\x7f7\r")
            o2 = read_until(m, b"17\r\n\rfhsi> ")
            os.write(m, b"\x1b[A\x1b[A\x1b[H100 + \r")
            o3 = read_until(m, b"115\r\n\rfhsi> ")
            os.write(m, b"99\x1b[A\x1b[B + 1\r")
            o4 = read_until(m, b"100\r\n\rfhsi> ")
            os.write(m, b":ty\tmap\r")
            o5 = read_until(m, b"map :: (a -> b) -> [a] -> [b]\r\n\rfhsi> ")
            os.write(m, b"import Con\t")
            o5m = read_until(m, b"\r\n\rfhsi> import Control.")
            os.write(m, b"Ap\t\r")
            o5m2 = read_until(m, b"\r\n\rfhsi> ")
            os.write(m, b"let myReplFn x = x + 1\r")
            read_until(m, b"\r\n\rfhsi> ")
            os.write(m, b"myRe\t 41\r")
            o5s = read_until(m, b"42\r\n\rfhsi> ")
            os.write(m, b"\x1b[A\x03")
            o6 = read_until(m, b"^C\r\n\rfhsi> ")
            os.write(m, b"\x04")
            p.wait(timeout=5)
        finally:
            os.close(m)
        ok1 = (
            p.returncode == 0
            and b"15\r\n\rfhsi> " in o1
            and b"17\r\n\rfhsi> " in o2
            and b"115\r\n\rfhsi> " in o3
            and b"100\r\n\rfhsi> " in o4
            and b"map :: (a -> b) -> [a] -> [b]" in o5
            and b"Control.Monad" in o5m
            and b"Control.Applicative" in o5m
            and b"import Control.Applicative" in o5m2
            and b"42\r\n\rfhsi> " in o5s
            and b"^C\r\n\rfhsi> " in o6
        )
        m2, s2 = pty.openpty()
        p2 = subprocess.Popen([str(fhsi), "-q"], stdin=s2, stdout=s2, stderr=s2, env=penv, cwd=tmp, close_fds=True)
        os.close(s2)
        try:
            read_until(m2, b"fhsi> ")
            os.write(m2, b"\x1b[A\x1b[A\x1b[A\x1b[A\x1b[A\r")
            o7 = read_until(m2, b"100\r\n\rfhsi> ")
            os.write(m2, b"\x04")
            p2.wait(timeout=5)
        finally:
            os.close(m2)
        ok2 = p2.returncode == 0 and b"100\r\n\rfhsi> " in o7
        check("fhsi PTY arrow-key editing, tab completion & persistent history",
              ok1 and ok2, f"ok1={ok1} rc1={p.returncode} ok2={ok2} rc2={p2.returncode}")


def sys_net_libs_test(tmp):
    if WIN:
        return
    srv_src = tmp / "HttpSrvTest.hs"
    srv_src.write_text(
        "module Main where\n"
        "import qualified Network.Socket as Sock\n"
        "import qualified Network.HTTP as HTTP\n"
        "import qualified Data.Aeson as A\n"
        "import Data.Aeson ((.=), (.:))\n"
        "import qualified Crypto.Random as Rng\n"
        "import qualified System.Time as Tm\n"
        "main :: IO ()\n"
        "main = withRegion (32 * 1024 * 1024) $ do\n"
        "  args <- getArgs\n"
        "  case args of\n"
        "    [mode, portStr] ->\n"
        "      let port = foldl (\\a c -> a * 10 + (ord c - ord '0')) 0 (strToChars portStr)\n"
        "      in if strEq mode \"server\" then do\n"
        "           eSrv <- Sock.tcpListen \"127.0.0.1\" port 8\n"
        "           case eSrv of\n"
        "             Left err -> panic (strFromChars err)\n"
        "             Right srv -> do\n"
        "               putStrLn \"READY\"\n"
        "               IO (\\w -> primHFlush 1 w)\n"
        "               _ <- HTTP.httpServeOnce srv (\\req ->\n"
        "                 case A.decodeValue (HTTP.reqBody req) of\n"
        "                   Right (A.Object o) ->\n"
        "                     case A.parseEither (\\obj -> obj .: \"name\") o :: Either String String of\n"
        "                       Right nm -> return (HTTP.jsonResponse (A.encode (A.object [\"greeting\" .= (\"hello \" ++ nm), \"path\" .= HTTP.reqPath req])))\n"
        "                       Left err -> return (HTTP.notFoundResponse err)\n"
        "                   _ -> return (HTTP.notFoundResponse \"bad json\"))\n"
        "               Sock.sockClose srv\n"
        "         else do\n"
        "           r1 <- Rng.getRandomBytes 32\n"
        "           r2 <- Rng.getRandomBytes 32\n"
        "           ep <- Tm.getEpochSeconds\n"
        "           (tOk, ms) <- Tm.timeAction (do { t0 <- Tm.getMonotonicNs; t1 <- Tm.getMonotonicNs; return (t1 >= t0) })\n"
        "           eResp <- HTTP.httpPost \"127.0.0.1\" port \"/greet\" \"application/json\" (A.encode (A.object [\"name\" .= \"FastHs\"]))\n"
        "           let httpOk = case eResp of\n"
        "                          Right resp -> HTTP.respStatus resp == 200 &&\n"
        "                                        HTTP.respBody resp == \"{\\\"greeting\\\":\\\"hello FastHs\\\",\\\"path\\\":\\\"/greet\\\"}\"\n"
        "                          Left _ -> False\n"
        "           print (length r1 == 32 && r1 /= r2, ep > 1700000000 && tOk && ms >= 0.0, httpOk)\n"
        "    _ -> panic \"usage\"\n",
        encoding="utf-8",
    )
    exe = tmp / "http_srv_test"
    try:
        checked([FHS, "-O2", srv_src, "-o", exe], cwd=tmp)
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        srv = subprocess.Popen([str(exe), "server", str(port)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=ENV, cwd=tmp)
        try:
            ready = srv.stdout.readline().decode(errors="replace").strip()
            cli = run([exe, "client", str(port)], cwd=tmp)
            srv.wait(timeout=5)
            out = cli.stdout.decode(errors="replace").strip()
            check("built-in Crypto.Random, System.Time & live TCP Network.HTTP JSON",
                  ready == "READY" and cli.returncode == 0 and srv.returncode == 0 and out == "(True,True,True)",
                  f"ready={ready!r} cli_rc={cli.returncode} srv_rc={srv.returncode} out={out!r} err={cli.stderr.decode(errors='replace')!r}")
        finally:
            if srv.poll() is None:
                srv.kill()
    except (OSError, RuntimeError) as e:
        check("built-in Crypto.Random, System.Time & live TCP Network.HTTP JSON", False, e)


def fhsfmt_test(tmp):
    fhsfmt = Path(os.environ.get("FHSFMT", FHS.with_name("fhsfmt" + EXT))).resolve()
    if not fhsfmt.is_file():
        check("fhsfmt built-in formatter", False, f"missing executable: {fhsfmt}")
        return
    # 1. Stdin formatting of messy Haskell (imports, spacing, operators, comments, CPP, data reflow)
    messy = (
        "{-# LANGUAGE CPP #-}\n"
        "module   FmtDemo(main,Tree(..),compute)where\n"
        "import   Data.List\n"
        "import qualified  Data.Map  as   M\n"
        "import   Control.Monad\n"
        "\n\n\n"
        "-- Top-level comment {- nested {- block -} -}\n"
        "data   Tree  a=Leaf !a|Branch (Tree a) (Tree a)|EmptyTreeNode deriving(Eq,Show)\n"
        "data Rec=Rec{rVal::Int,rTag::String} deriving(Eq,Show)\n"
        "compute::Int->Int->Int\n"
        "compute x y=let a=x+1\n"
        "                b=y*2-1\n"
        "            in if a>b then a+b else b-a\n"
        "helper::[Int]->Int\n"
        "helper xs@(h:_) = sum (map (+1) (filter (>0) [1..h])) + (10 `div` 2) + (-1)\n"
        "helper [] = 0\n"
        "main::IO ()\n"
        "main=withRegion (1024*1024) $ do\n"
        "    let r=Rec{rVal=0x10,rTag=\"ok\\n\"}\n"
        "        m=M.fromList [(1,compute 5 3),(2,helper [3,4])]\n"
        "    print (rVal r,M.lookup 1 m,M.lookup 2 m,id @Int 7)\n"
    ).encode("utf-8")
    p1 = run([fhsfmt, "-"], cwd=tmp, data=messy)
    out1 = p1.stdout.decode("utf-8", errors="replace")
    p2 = run([fhsfmt, "-"], cwd=tmp, data=p1.stdout)
    out2 = p2.stdout.decode("utf-8", errors="replace")
    fmt_ok = (
        p1.returncode == 0
        and p2.returncode == 0
        and out1 == out2
        and "module FmtDemo (main, Tree(..), compute) where\n\nimport Control.Monad\nimport Data.List\nimport qualified Data.Map as M\n" in out1
        and "data Tree a\n  = Leaf !a\n  | Branch (Tree a) (Tree a)\n  | EmptyTreeNode\n  deriving (Eq, Show)\n" in out1
        and "compute x y = let a = x + 1\n                  b = y * 2 - 1\n              in if a > b then a + b else b - a\n" in out1
        and "helper xs@(h : _) = sum (map (+ 1) (filter (> 0) [1..h])) + (10 `div` 2) + (-1)\n" in out1
        and "main = withRegion (1024 * 1024) $ do\n  let r = Rec { rVal = 0x10, rTag = \"ok\\n\" }\n" in out1
        and "id @Int 7" in out1
        and "\n\n\n" not in out1
    )
    check("fhsfmt stdin formatting and idempotence", fmt_ok, f"rc={p1.returncode}\n{out1}")
    # Verify formatted code compiles and produces expected runtime output
    fmt_hs = tmp / "FmtDemo.hs"
    fmt_hs.write_text(out1, encoding="utf-8")
    fmt_exe = tmp / ("fmt_demo" + EXT)
    try:
        checked([FHS, "-O2", fmt_hs, "-o", fmt_exe], cwd=tmp)
        r_demo = checked([fmt_exe], cwd=tmp).decode("utf-8", errors="replace").strip()
        check("fhsfmt output compiles and runs identically",
              r_demo == "(16,Just 11,Just 13,7)", f"got {r_demo!r}")
    except (OSError, RuntimeError) as e:
        check("fhsfmt output compiles and runs identically", False, e)

    # 2. One-command recursive project formatting, --check, --diff, .fhsfmtignore, --indent, broken-file safety
    proj = tmp / "fmt_proj"
    (proj / "src").mkdir(parents=True)
    (proj / "build").mkdir()
    (proj / "ignored_dir").mkdir()
    (proj / ".fhsfmtignore").write_text("# ignore test dir\nignored_dir\n", encoding="utf-8")
    (proj / "src" / "Util.hs").write_text("module Util where\naddOne::Int->Int\naddOne x=x+1\n", encoding="utf-8")
    (proj / "src" / "Main.hs").write_text("module Main where\nimport Util\nmain::IO ()\nmain=do\n    print (addOne 41)\n", encoding="utf-8")
    untouched = "module Ignore where\nx=1+2\n"
    (proj / "build" / "Gen.hs").write_text(untouched, encoding="utf-8")
    (proj / "ignored_dir" / "Skip.hs").write_text(untouched, encoding="utf-8")

    chk1 = run([fhsfmt, "--check"], cwd=proj)
    diff1 = run([fhsfmt, "--diff"], cwd=proj)
    fmt_all = run([fhsfmt], cwd=proj)
    chk2 = run([fhsfmt, "--check"], cwd=proj)
    proj_ok = (
        chk1.returncode == 1
        and b"Would reformat: src/Main.hs" in chk1.stdout
        and b"Would reformat: src/Util.hs" in chk1.stdout
        and b"Gen.hs" not in chk1.stdout
        and b"Skip.hs" not in chk1.stdout
        and diff1.returncode == 0
        and b"--- src/Main.hs" in diff1.stdout
        and fmt_all.returncode == 0
        and b"Formatted 2 of 2 files." in fmt_all.stdout
        and chk2.returncode == 0
        and b"All 2 files are properly formatted." in chk2.stdout
        and (proj / "build" / "Gen.hs").read_text(encoding="utf-8") == untouched
        and (proj / "ignored_dir" / "Skip.hs").read_text(encoding="utf-8") == untouched
    )
    check("fhsfmt one-command project format, --check, --diff, and .fhsfmtignore", proj_ok,
          f"chk1={chk1.returncode} fmt={fmt_all.stdout!r} chk2={chk2.returncode}")

    # Options: --indent 4, --no-sort-imports, broken-file preservation
    opt_src = "module M where\nimport Data.List\nimport Control.Monad\nf = do\n  return 1\n".encode("utf-8")
    p_opt = run([fhsfmt, "--indent", "4", "--no-sort-imports", "-"], cwd=tmp, data=opt_src)
    opt_out = p_opt.stdout.decode("utf-8", errors="replace")
    broken_file = tmp / "broken_fmt.hs"
    broken_orig = "module Bad where\ns = \"unclosed\n"
    broken_file.write_text(broken_orig, encoding="utf-8")
    p_bad = run([fhsfmt, broken_file], cwd=tmp)
    check("fhsfmt --indent, --no-sort-imports, and broken-file safety",
          p_opt.returncode == 0
          and "import Data.List\nimport Control.Monad\n" in opt_out
          and "f = do\n    return 1\n" in opt_out
          and p_bad.returncode != 0
          and broken_file.read_text(encoding="utf-8") == broken_orig,
          f"opt_rc={p_opt.returncode} opt_out={opt_out!r} bad_rc={p_bad.returncode}")

    # 3. Layout-preservation AST round-trip on tests/layout/cases.hs and lib/Data/Aeson.hs
    lay_copy = tmp / "layout_cases_copy.hs"
    shutil.copy(TESTS / "layout" / "cases.hs", lay_copy)
    aeson_copy = tmp / "AesonCopy.hs"
    shutil.copy(ROOT / "lib" / "Data" / "Aeson.hs", aeson_copy)
    r_rt1 = run([fhsfmt, lay_copy, aeson_copy], cwd=tmp)
    r_rt2 = run([fhsfmt, "--check", lay_copy, aeson_copy], cwd=tmp)
    ast_orig = checked([FHS, "--dump-ast", TESTS / "layout" / "cases.hs"], cwd=tmp)
    ast_fmt = checked([FHS, "--dump-ast", lay_copy], cwd=tmp)
    check("fhsfmt preserves layout AST and idempotence on real modules",
          r_rt1.returncode == 0 and r_rt2.returncode == 0 and ast_orig == ast_fmt,
          f"rt1={r_rt1.returncode} rt2={r_rt2.returncode} ast_eq={ast_orig == ast_fmt}")


def suite(tmp):
    ENV["TMPDIR"] = str(tmp)
    child = tmp / ("process child" + EXT)
    ENV["FASTHS_TEST_CHILD"] = str(child)
    ENV["PATH"] = str(tmp) + os.pathsep + ENV.get("PATH", "")
    checked([FHS, "process_child.hs", "-o", child])
    msg = checked([FHS, "--selftest-mircheck"])
    check("MirCheck self-test", b"mircheck selftest: 7/7 rejected as expected" in msg, msg)
    for group in ("ok", "rt"):
        srcs = sorted(list((TESTS / group).glob("*.hs")) + list((TESTS / group).glob("*.lhs")))
        for src in srcs:
            for opt in ("O0", "O2"):
                try:
                    program(src, opt, tmp)
                except (OSError, RuntimeError) as e:
                    check(f"{src.name} (-{opt})", False, e)
    ffi_test(tmp)
    fhsi_test(tmp)
    fhsfmt_test(tmp)
    sys_net_libs_test(tmp)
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
    # -Wall reports non-exhaustive and redundant pattern matches without blocking compilation.
    warn_src = tmp / "warn_pat.hs"
    warn_src.write_text(
        "module WarnPat where\n"
        "f :: Maybe Bool -> Int\n"
        "f (Just True) = 1\n"
        "f Nothing = 0\n"
        "g :: Bool -> Int\n"
        "g True = 1\n"
        "g False = 0\n"
        "g _ = 2\n"
        "main :: IO ()\n"
        "main = printInt (f Nothing + g True)\n",
        encoding="utf-8",
    )
    wproc = run([FHS, "-Wall", "-S", warn_src, "-o", tmp / "warn_pat.ll"], cwd=tmp)
    werr = wproc.stderr.decode(errors="replace")
    check("-Wall pattern exhaustiveness and redundancy warnings",
          wproc.returncode == 0
          and "non-exhaustive pattern match in function f (missing: (Just False))" in werr
          and "overlapping/redundant pattern in function g" in werr,
          f"exit {wproc.returncode}, stderr {werr!r}")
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
