#!/usr/bin/env python3
"""Differential, type and parser verification. Exit 2 means incomplete evidence."""
import argparse
from collections import Counter
from dataclasses import asdict, replace
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from generate import negative, program, smaller, Source, syntax
from model import Action, Expr, interpret, Observation, Program
from render import ghc_compat, render

ROOT = Path(__file__).resolve().parents[2]
EXE = ".exe" if os.name == "nt" else ""
GENERATORS = {"valid": program, "negative": negative, "parser": syntax}
OK = "Dynamically tested"
BAD_PHI = """define i32 @bad(i1 %c) {
entry:
  br i1 %c, label %a, label %join
a:
  br label %join
join:
  %x = phi i32 [0, %entry]
  ret i32 %x
}
"""


class Failure(Exception):
    def __init__(self, kind, stage, detail):
        self.kind, self.stage, self.detail = kind, stage, detail
        super().__init__(f"{stage}: {kind}: {detail}")

    @property
    def signature(self):
        return self.kind, self.stage


def observe(cmd, cwd, data, timeout, stage):
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        with subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=out, stderr=err,
                              start_new_session=os.name != "nt",
                              env=dict(os.environ, FASTHS_DIR=str(ROOT))) as proc:
            try:
                proc.communicate(data.encode(), timeout=timeout)
            except subprocess.TimeoutExpired:
                if os.name != "nt":
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                else:
                    proc.kill()
                proc.wait()
                raise Failure("hangs", stage, f"timeout after {timeout} seconds")

        def read(stream):
            if stream.tell() > 2**20:
                raise Failure("output_limit", stage, "over 1 MiB of output")
            stream.seek(0)
            return stream.read().decode("utf-8", errors="replace").replace("\r\n", "\n")

        result = Observation(proc.returncode, read(out), read(err))
        if result.code < 0 or result.code >= 0x80000000:
            raise Failure("crashes", stage, asdict(result))
        return result


def source(case):
    return render(case) if isinstance(case, Program) else case.text


def actions(value):
    if isinstance(value, tuple):
        for x in value:
            yield from actions(x)
    elif isinstance(value, Action):
        yield "io." + value.op
        yield from actions(value.args)
    elif isinstance(value, Expr):
        for x in value.walk():
            yield x.ty + "." + x.op


def check_frontend(kind, case, result):
    if case.diagnostic:
        if result.code == 0:
            raise Failure("invalid_accepted", kind, case.diagnostic)
        if result.code != 1 or case.diagnostic not in result.stderr:
            raise Failure("wrong_diagnostic", kind, asdict(result))
    else:
        count = 2 if case.family in ("record-ok", "class-ok") else 1
        if (result.code or result.stderr or
                not result.stdout.startswith(f"module Main (0 imports, {count} decls)\n")
                or not result.stdout.endswith("  eqn f x = ...\n")):
            raise Failure("parser_mismatch", kind, asdict(result))


def compare(expected, actual, stage):
    if actual != expected:
        raise Failure("mismatches", stage, {"expected": asdict(expected), "observed": asdict(actual)})


def shared_observations(obs):
    """Exclude precisely the four incompatible nonfinite Rational conversions.

    GHC and FastHs use different representations for infinity, NaN and negative
    zero as Rational. All 36 FastHs outputs still have their own golden check.
    """
    lines = obs.stdout.splitlines(keepends=True)
    if len(lines) != 36:
        raise Failure("mismatches", "upstream-length", asdict(obs))
    return replace(obs, stdout="".join(lines[:27] + lines[31:]))


def reductions(case):
    if isinstance(case, Program):
        yield from smaller(case)
    else:
        # Keep syntax and negative type contexts intact while shrinking literals.
        for match in re.finditer(r"(?<![\w.])-?[1-9][0-9]*\b", case.text):
            yield replace(case, text=case.text[:match.start()] + "0" + case.text[match.end():])


def minimize(case, signature, check, attempts=40):
    """Bounded greedy reduction. Only retain a replay of the same failure stage."""
    while attempts > 0:
        for trial in reductions(case):
            attempts -= 1
            try:
                check(trial)
            except Failure as error:
                if error.signature == signature:
                    case = trial
                    break
            if not attempts:
                return case
        else:
            break
    return case


def dump(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(value, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def tool(name, defaults):
    override = os.environ.get(name)
    if override:
        return shutil.which(override)
    return next((shutil.which(c) for c in defaults if shutil.which(c)), None)


class Campaign:
    def __init__(self, args, work):
        self.args, self.work = args, work
        self.fhs = Path(os.environ.get("FHS", ROOT / "bin" / ("fhs" + EXE))).resolve()
        self.ghc = tool("GHC", ["ghc"])
        self.opt = tool("OPT", ["opt"] + [f"opt-{n}" for n in range(24, 17, -1)])
        self.counters, self.features = Counter(), Counter()
        self.digest = hashlib.sha256()
        self.shapes = {"valid": set(), "negative": set()}
        self.start = time.monotonic()
        self.ranges = {name: range(args.shard_index, getattr(args, name), args.shards)
                       for name in GENERATORS}
        self.report = {"status": "Pending", "seed": args.seed, "shards": args.shards,
                       "shard_index": args.shard_index,
                       "requested": {k: len(v) for k, v in self.ranges.items()},
                       "totals": {k: getattr(args, k) for k in GENERATORS},
                       "ghc": {"status": "Pending", "tested": 0, "incompatible": 0,
                               "required": args.require_ghc},
                       "failures": [], "mismatches": 0, "crashes": 0, "hangs": 0,
                       "llvm_failures": 0, "valid": 0, "negative": 0, "parser": 0}

    def save(self):
        self.report.update(coverage=dict(self.features), checks=dict(self.counters),
                           distinct_shapes={k: len(v) for k, v in self.shapes.items()},
                           digest=self.digest.hexdigest(), seconds=round(time.monotonic() - self.start, 3))
        dump(self.args.out, self.report)

    def call(self, stage, cmd, data=""):
        return observe(cmd, self.work, data, self.args.timeout, stage)

    def verify(self, path, label):
        return self.call(label, [self.opt, "-passes=verify", "-disable-output", path])

    def prepare(self):
        if not self.fhs.is_file():
            raise FileNotFoundError(f"missing FastHs compiler {self.fhs}")
        self.report["compiler_sha256"] = hashlib.sha256(self.fhs.read_bytes()).hexdigest()
        if not self.ranges["valid"]:
            return
        if self.args.require_ghc and not self.ghc:
            raise FileNotFoundError("GHC required but unavailable (set GHC)")
        if not self.opt:
            raise FileNotFoundError("missing LLVM opt (set OPT)")
        result = self.call("opt-version", [self.opt, "--version"])
        if result.code or "LLVM" not in result.stdout:
            raise Failure("tool_error", "opt-version", asdict(result))
        self.report["llvm"] = result.stdout.splitlines()[0]
        ir = self.work / "control.ll"
        ir.write_text(BAD_PHI, encoding="utf-8")
        result = self.verify(ir, "llvm-control")
        if result.code != 1 or "PHINode" not in result.stderr:
            raise Failure("tool_error", "llvm-control", asdict(result))
        self.counters["llvm_invalid_control"] += 1
        if self.ghc:
            version = self.call("ghc-version", [self.ghc, "--numeric-version"])
            if version.code or not re.fullmatch(r"\d+(\.\d+)+", version.stdout.strip()):
                raise Failure("tool_error", "ghc-version", asdict(version))
            self.report["ghc"]["version"] = version.stdout.strip()

    def check(self, kind, case):
        src = self.work / "Main.hs"
        src.write_text(source(case), encoding="utf-8")
        if kind in ("negative", "parser"):
            flag = "-S" if kind == "negative" else "--dump-ast"
            ll = self.work / "negative.ll"
            ll.unlink(missing_ok=True)
            result = self.call(kind, [self.fhs, flag, src, "-o", ll])
            check_frontend(kind, case, result)
            if ll.exists():
                raise Failure("unexpected_ir", kind, "frontend-only check emitted LLVM IR")
            return
        if kind == "upstream":
            expected = Observation(0, (ROOT / "tests/ok/ghc_compat.out").read_text(encoding="utf-8"), "")
            data = ""
        else:
            expected, data = interpret(case), case.stdin
        for opt in ("-O0", "-O1", "-O2"):
            app = self.work / ("candidate" + EXE)
            ll = self.work / "candidate.ll"
            for path in (app, ll):
                path.unlink(missing_ok=True)
            result = self.call("compiler" + opt, [self.fhs, opt, src, "-o", app])
            if ll.is_file():
                ir = self.verify(ll, "llvm" + opt)
                if ir.code:
                    raise Failure("llvm_failures", "llvm" + opt, asdict(ir))
            if result.code or not app.is_file() or not ll.is_file():
                raise Failure("compiler_rejected", "compiler" + opt, asdict(result))
            compare(expected, self.call("native" + opt, [app], data), "native" + opt)
        if kind == "upstream" and self.ghc:
            hs = self.work / "Shared.hs"
            hs.write_text(ghc_compat(case.text), encoding="utf-8")
            cmd = [self.ghc, "-ignore-dot-ghci", "-v0", "-Wno-deprecated-flags",
                   "-Wno-overlapping-patterns", hs, "-e", "main"]
            actual = self.call("ghc-upstream", cmd)
            compare(shared_observations(expected), shared_observations(actual), "ghc-upstream")
            self.counters["ghc_upstream_lines"] += len(shared_observations(actual).stdout.splitlines())
            self.report["ghc"]["excluded_upstream"] = "Lines 28–31: nonfinite and signed-zero Rational"
        if kind == "valid" and case.family != "strict-trap" and self.ghc:
            hs = self.work / "Compatible.hs"
            hs.write_text(render(case, ghc=True), encoding="utf-8")
            cmd = [self.ghc, "-ignore-dot-ghci", "-v0", hs, "-e", "main"]
            compare(expected, self.call("ghc", cmd, data), "ghc")

    def preserve(self, kind, index, case, failure):
        folder = self.args.out.parent / (self.args.out.stem + ".failures") / f"{kind}-{index}"
        folder.mkdir(parents=True, exist_ok=True)
        item = {"kind": kind, "index": index, "family": case.family,
                "reason": failure.kind, "stage": failure.stage, "detail": failure.detail,
                "artifacts": str(folder)}
        self.report["failures"].append(item)
        self.report[failure.kind] = self.report.get(failure.kind, 0) + 1
        self.report["status"] = "Failed"
        self.save()

        def store_case(name, value):
            (folder / (name + ".hs")).write_text(source(value), encoding="utf-8")
            dump(folder / (name + ".json"), asdict(value))
            if isinstance(value, Program):
                (folder / (name + ".in")).write_text(value.stdin, encoding="utf-8")
                dump(folder / (name + ".expected.json"), asdict(interpret(value)))
                if value.family != "strict-trap":
                    (folder / (name + ".ghc.hs")).write_text(render(value, ghc=True), encoding="utf-8")

        store_case("original", case)
        if kind != "upstream":
            budget = 2 if failure.kind == "hangs" else 40
            reduced = minimize(case, failure.signature, lambda x: self.check(kind, x), budget)
            store_case("reduced", reduced)

    def run_case(self, kind, index, case):
        try:
            self.check(kind, case)
        except Failure as error:
            self.preserve(kind, index, case, error)
            raise
        self.digest.update(f"{kind}/{index}/".encode())
        text = source(case)
        self.digest.update(hashlib.sha256(text.encode()).digest())
        if kind in self.shapes:
            shape = re.sub(r"(?<![\w.])-?[0-9]+\b", "N", text)
            self.shapes[kind].add(hashlib.sha256(shape.encode()).digest())
        self.features[kind + "." + case.family] += 1
        if kind in ("valid", "upstream"):
            self.counters["llvm_verified"] += 3
            for level in ("O0", "O1", "O2"):
                self.counters[level] += 1
        if kind == "valid":
            self.digest.update(case.stdin.encode())
            self.features.update(set(actions(case.body)))
            if case.number in (-(1 << 63), -1, 0, 1, (1 << 63) - 1):
                self.features["input." + str(case.number)] += 1
            if case.family == "strict-trap":
                self.report["ghc"]["incompatible"] += 1
            elif self.ghc:
                self.report["ghc"]["tested"] += 1
        if kind == "upstream":
            self.counters["upstream_derived"] += 1
        else:
            self.report[kind] += 1

    def run(self):
        self.save()
        try:
            self.prepare()
            if self.ranges["valid"] and self.args.shard_index == 0:
                compat = ROOT / "tests/ok/ghc_compat.hs"
                self.run_case("upstream", 0, Source("ghc_compat", compat.read_text(encoding="utf-8")))
            for kind, indices in self.ranges.items():
                for offset, index in enumerate(indices, 1):
                    self.run_case(kind, index, GENERATORS[kind](self.args.seed, index))
                    if offset % 256 == 0:
                        self.save()
                self.save()
            if hashlib.sha256(self.fhs.read_bytes()).hexdigest() != self.report["compiler_sha256"]:
                raise Failure("compiler_changed", "provenance", "compiler changed during verification")
            ghc = self.report["ghc"]
            if ghc["tested"]:
                ghc["status"] = OK
            if ghc["required"] and self.report["valid"]:
                if not ghc["tested"] or self.report["valid"] != ghc["tested"] + ghc["incompatible"]:
                    self.report["reason"] = "no complete compatible GHC comparison on this shard"
                    return 2
            self.report["status"] = OK
            return 0
        except Failure as failure:
            if not self.report["failures"]:
                self.report["failures"].append({"stage": failure.stage, "reason": failure.kind,
                                                "detail": failure.detail})
            self.report["status"] = "Failed"
            return 1
        except OSError as error:
            self.report["reason"] = str(error)
            return 1 if self.report["status"] == "Failed" else 2
        finally:
            self.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=419)
    parser.add_argument("--valid", type=int, default=12)
    parser.add_argument("--negative", type=int, default=10)
    parser.add_argument("--parser", type=int, default=24)
    parser.add_argument("--shards", type=int, default=1)
    parser.add_argument("--shard-index", type=int, default=0)
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--out", type=Path, default=ROOT / "build/qa/semantics.json")
    parser.add_argument("--require-ghc", action="store_true")
    args = parser.parse_args()
    totals = [getattr(args, k) for k in GENERATORS]
    if (min(totals) < 0 or args.timeout <= 0 or not 0 <= args.shard_index < args.shards
            or args.shard_index >= max(totals)):
        parser.error("expected nonnegative counts, positive timeout and a nonempty valid shard")
    with tempfile.TemporaryDirectory() as work:
        runner = Campaign(args, Path(work))
        status = runner.run()
        print(json.dumps(runner.report, sort_keys=True))
        return status


if __name__ == "__main__":
    sys.exit(main())
