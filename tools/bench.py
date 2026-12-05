#!/usr/bin/env python3
"""Generate a deterministic MoonDelta workload and time the built CLI.

Follows the benchmark protocol in docs/ACCEPTANCE.md: correctness is checked
separately (tools/verify.py); this script only measures wall time of repeated
CLI invocations on a fixed, reproducible input. Compilation is excluded: the
CLI is built once with `moon build --release` and the resulting Wasm module is
run directly with `moonrun`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import platform
import random
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def generate(nodes: int, extra: int, updates: int, seed: int) -> dict:
    rng = random.Random(seed)
    names = [f"n{i:04d}" for i in range(nodes)]
    edges = {(names[i], names[i + 1]) for i in range(nodes - 1)}
    while len(edges) < nodes - 1 + extra:
        a, b = sorted(rng.sample(range(nodes), 2))
        edges.add((names[a], names[b]))
    ordered = sorted(edges)
    rules = [
        {"head": ["reach", "$x", "$y"], "body": [["edge", "$x", "$y"]]},
        {"head": ["reach", "$x", "$z"], "body": [["edge", "$x", "$y"], ["reach", "$y", "$z"]]},
        {"head": ["root_reach", "$y"], "body": [["root", "$x"], ["reach", "$x", "$y"]]},
    ]
    facts = [["edge", a, b] for a, b in ordered] + [["root", names[0]]]
    steps = []
    present = set(ordered)
    for k in range(updates):
        victim = rng.choice(sorted(present))
        present.discard(victim)
        steps.append({"label": f"cut-{k}", "add": [], "remove": [["edge", *victim]]})
        present.add(victim)
        steps.append({"label": f"restore-{k}", "add": [["edge", *victim]], "remove": []})
    return {"version": 1, "rules": rules, "facts": facts, "updates": steps}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--nodes", type=int, default=120)
    parser.add_argument("--extra", type=int, default=60, help="extra forward edges beyond the chain")
    parser.add_argument("--updates", type=int, default=4, help="cut/restore pairs")
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--runs", type=int, default=30)
    parser.add_argument("--warmup", type=int, default=5)
    parser.add_argument("--moon", default="moon")
    parser.add_argument("--moonrun", default="moonrun")
    parser.add_argument("--out", default=str(ROOT / "_build" / "bench-workload.json"))
    args = parser.parse_args()

    workload = generate(args.nodes, args.extra, args.updates, args.seed)
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(workload, separators=(",", ":"))
    out.write_text(text, encoding="utf-8")
    digest = hashlib.sha256(text.encode("utf-8")).hexdigest()

    subprocess.run([args.moon, "build", "--release", "--target", "wasm-gc"], cwd=ROOT, check=True, capture_output=True)
    wasm = ROOT / "_build" / "wasm-gc" / "release" / "build" / "cmd" / "moondelta" / "moondelta.wasm"
    command = [args.moonrun, str(wasm), str(out)]

    def once() -> float:
        start = time.perf_counter()
        done = subprocess.run(command, capture_output=True, check=False)
        elapsed = time.perf_counter() - start
        if done.returncode != 0:
            sys.stderr.write(done.stderr.decode("utf-8", "replace"))
            raise SystemExit(f"bench: CLI failed with status {done.returncode}")
        return elapsed

    for _ in range(args.warmup):
        once()
    samples = sorted(once() for _ in range(args.runs))
    p95 = samples[min(len(samples) - 1, round(0.95 * (len(samples) - 1)))]
    print(json.dumps({
        "workload": {"sha256": digest, "rules": len(workload["rules"]), "facts": len(workload["facts"]),
                     "updates": len(workload["updates"]), "nodes": args.nodes, "extra": args.extra, "seed": args.seed},
        "target": "wasm-gc (release, compilation excluded)",
        "python": platform.python_version(), "os": platform.platform(), "cpu": platform.processor(),
        "runs": args.runs, "median_s": round(statistics.median(samples), 4), "p95_s": round(p95, 4),
    }, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
