"""Compare FastHs kernels with independent scalar math and numerical derivatives."""
import ast
import math
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
MODE = sys.argv[1]


def invoke(name, *args, mode=MODE, hidden=False, error=None):
    env = dict(os.environ, FASTHS_KUDA=mode)
    if hidden:
        env["CUDA_VISIBLE_DEVICES"] = "-1"
    proc = subprocess.run([ROOT / "build" / name, *args], cwd=ROOT, env=env,
                          text=True, capture_output=True, timeout=120)
    if error:
        if not proc.returncode or error not in proc.stderr:
            raise AssertionError((args, proc.returncode, proc.stdout, proc.stderr))
    elif proc.returncode:
        raise RuntimeError(proc.stderr + proc.stdout)
    return proc.stdout


def close(name, expected):
    actual = results[name]
    if len(actual) != len(expected) or any(
            not math.isclose(a, b, rel_tol=2e-5, abs_tol=2e-5) for a, b in zip(actual, expected)):
        raise AssertionError((name, actual, expected))


def finite_difference(fn, values):
    delta = 1e-5
    grad = []
    for i, x in enumerate(values):
        values[i] = x + delta
        above = fn()
        values[i] = x - delta
        below = fn()
        values[i] = x
        grad.append((above - below) / (2 * delta))
    return grad


def rms():
    return [a * [1.1, 0.7][i % 2] / math.sqrt(
        sum(b*b for b in x[i//2*2:i//2*2+2]) / 2 + 1e-6) for i, a in enumerate(x)]


def silu():
    return [g * b / (1 + math.exp(-g)) for g, b in zip(x, u)]


def attention():
    out = []
    for i in range(2):
        weights = [math.exp(sum(x[2*i+h] * u[2*j+h] for h in range(2)) / math.sqrt(2))
                   for j in range(i+1)]
        out.extend(sum(w * v[2*j+h] for j, w in enumerate(weights)) / sum(weights)
                   for h in range(2))
    return out


def loss():
    return sum(math.log(math.exp(x[i]) + math.exp(x[i+1])) - x[target]
               for i, target in [(0, 1), (2, 2)]) / 2


def objective(fn):
    return sum(a * b for a, b in zip(fn(), dy))


print(invoke("kuda-driver").strip())
device, *lines = invoke("kuda-test").splitlines()
if device != MODE:
    raise AssertionError(device)
results = {name: ast.literal_eval(value) for name, value in (line.split(" ", 1) for line in lines)}
x, u, v = [0.7, -1.2, 0.5, 0.9], [1.3, -0.4, -0.1, 0.3], [-0.8, 0.5, 0.7, 1.1]
dy = [1.1, 0.4, -0.5, 0.3]
close("ab", [28, 34, 64, 79])
close("aat", [14, 32, 32, 77])
close("ata", [17, 22, 27, 22, 29, 36, 27, 36, 45])
close("restore", list(range(1, 7)))
close("square", [i*i for i in range(1, 7)])
close("double", [i*2 for i in range(1, 7)])
close("sigmoid", [i / (1 + math.exp(-i)) for i in range(1, 7)])
close("rms", rms())
close("silu", silu())
close("attention", attention())
for key, op, param in [("drms", rms, x), ("dg", silu, x), ("du", silu, u),
                       ("dq", attention, x), ("dk", attention, u), ("dv", attention, v)]:
    close(key, finite_difference(lambda: objective(op), param))
close("grad", finite_difference(loss, x))
if not math.isclose(results["loss"], loss(), rel_tol=1e-5):
    raise AssertionError(results["loss"])
close("adam", [0.69, -1.19, 0.51, 0.89])
close("extreme", [2000, 0, math.log(2), 0])
for arg, message in [("shape", "inner dimension"), ("expired", "expired tensor"),
                     ("labels", "invalid target"), ("alias", "matmul output"),
                     ("upload", "upload length"), ("checkpoint", "checkpoint header"),
                     ("overflow", "matrix dimensions")]:
    invoke("kuda-test", arg, error=message)
if MODE == "cpu":
    if not invoke("kuda-test", mode="auto", hidden=True).startswith("cpu\n"):
        raise AssertionError("no-device fallback failed")
    invoke("kuda-test", mode="cuda", hidden=True, error="CUDA requested")
    invoke("kuda-test", mode="invalid", error="FASTHS_KUDA must be")
elif not invoke("kuda-test", mode="auto").startswith("cuda\n"):
    raise AssertionError("GPU detection failed")
print(f"{MODE} tensor, gradient, lifetime, error and device checks OK")
