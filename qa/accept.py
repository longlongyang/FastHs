#!/usr/bin/env python3
"""Reconcile fresh immutable job artifacts. Exit 2 if any required part is absent."""
import argparse
from collections import Counter
from pathlib import Path
import sys

import evidence as e
import gate


def require_steps(report, names):
    e.require(set(report["properties"]) >= set(names), "missing required step")


def check_stream(directory, report, seconds):
    require_steps(report, ["replay", *e.ENTRIES])
    replay = e.read(directory / "replay.json")
    compiler = report["artifact_sha256"]
    e.replay(replay, compiler, e.EVENTS, seconds)
    images = set()
    for entry in e.ENTRIES:
        app = e.read(directory / (entry + ".json"))
        e.application(app, entry, compiler, directory / entry)
        e.require(app["llvm_ir_sha256"] == replay["llvm_ir_sha256"]
                  and all(app[k] == report[k] for k in ("target", "llvm_version", "compiler_version", "source_commit")) and app["source_dirty"] is False,
                  "different stream or revision")
        images.add(app["artifact_sha256"])
    e.require(len(images) == 1, "inconsistent native image")
    return images.pop(), replay["llvm_ir_sha256"]


def check_release(directory, report):
    require_steps(report, ["llvm", "parallel", "address", "memory", "series", "mutation", "benchmark",
                           "kuda-cpu", *("unit-" + name for name in gate.CONTROL_SUITES)])
    for sanitizer in ("address", "memory"):
        runtime = e.read(directory / (sanitizer + ".json"))
        e.runtime(runtime, sanitizer, e.EVENTS)
        e.require(runtime["artifacts_sha256"]["fhs"] == report["artifact_sha256"], "runtime compiler mismatch")
    e.mutation(e.read(directory / "mutation.json"), report["artifact_sha256"], True)
    return check_stream(directory, report, 0)


def collect(parts, commit):
    jobs = {}
    native = set()
    shards, digests, tools = set(), set(), set()
    images = set()
    totals, coverage = Counter(), Counter()
    evidence = {}
    problems = []
    for path in sorted(parts.rglob("compiler-validation.json")):
        directory = path.parent
        try:
            report = e.verify_folder(directory, commit)
            level, host = report["level"], report["host"]
            key = level
            if level in ("native", "release"):
                e.native_checks(directory, report)
                actual = gate.result_counts((directory / "regression.log").read_text(errors="replace"))
                e.require(actual["passed"] == report["properties"]["regression"]["passed"], "wrong test count")
                e.require(host in e.TARGETS and host not in native, "duplicate or unsupported native host")
                native.add(host)
            if level != "native":
                e.require(host == "Linux-x86_64", "invalid validation host")
            if level == "native":
                key += "-" + host
            elif level == "release":
                images.add(check_release(directory, report))
            elif level == "soak":
                images.add(check_stream(directory, report, e.SOAK))
            elif level == "shard":
                require_steps(report, ["semantics"])
                data = e.read(directory / "semantics.json")
                i = data["shard_index"]
                e.require(type(i) is int and 0 <= i < e.SHARDS and i not in shards, "duplicate or invalid shard")
                e.semantics(data, report["artifact_sha256"], e.COUNTS, e.SHARDS, i, e.SEED)
                key += "-" + str(i)
                e.require(data["digest"] not in digests, "duplicate input corpus")
                digests.add(data["digest"])
                tools.add((data["ghc"]["version"], data["llvm"]))
                shards.add(i)
                totals.update({k: data[k] for k in e.COUNTS})
                coverage.update(data["coverage"])
            else:
                raise ValueError("a partial local gate cannot count toward release")
            e.require(key not in jobs, "duplicate evidence " + key)
            jobs[key] = report
            evidence[key] = e.sha(directory / "manifest.json")
        except (OSError, ValueError, KeyError, TypeError, AttributeError, IndexError) as exc:
            problems.append(f"{directory}: {exc}")

    expected = ({"release", "soak"} | {"shard-" + str(i) for i in range(e.SHARDS)}
                | {"native-" + h for h in e.TARGETS - {"Linux-x86_64"}})
    missing = sorted(expected - set(jobs))
    if len(tools) > 1:
        problems.append("inconsistent GHC or LLVM versions")
    if len(images) > 1:
        problems.append("different application images or LLVM across soak and release")
    if len({r["seed_ir_sha256"] for r in jobs.values()}) > 1:
        problems.append("non-identical bootstrap IR")
    if len({(r["artifact_sha256"], r["llvm_version"], r["target"])
            for r in jobs.values() if r["host"] == "Linux-x86_64"}) > 1:
        problems.append("inconsistent validation toolchain")
    if not missing and (totals != e.COUNTS or native != e.TARGETS or len(images) != 1
                        or len(shards) != e.SHARDS or set(jobs) != expected):
        problems.append("incomplete coverage")
    status = "failed" if problems else "pending" if missing else e.DYNAMIC
    return {"kind": "release-acceptance", "source_commit": commit, "status": status, "errors": problems,
            "missing": missing, "manifest_sha256": evidence, "totals": dict(totals),
            "hosts": sorted(native), "coverage": dict(coverage), "release_certified": status == e.DYNAMIC,
            "scope": "engineering acceptance only, Linux x86-64 resource profile, synthetic event workload",
            "execution_time": "unknown"}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--parts", required=True, type=Path)
    p.add_argument("--out", type=Path, required=True)
    args = p.parse_args()
    args.out.parent.mkdir(parents=True, exist_ok=True)
    e.write(args.out, {"status": "pending", "release_certified": False})
    e.require(not gate.dirty(), "acceptance requires a clean checkout")
    result = collect(args.parts, gate.revision())
    e.write(args.out, result)
    print(result["status"], len(result["missing"]), "missing job artifacts", result["errors"])
    return {e.DYNAMIC: 0, "failed": 1, "pending": 2}[result["status"]]


if __name__ == "__main__":
    sys.exit(main())
