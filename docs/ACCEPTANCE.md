# MoonDelta 0.2.0 pre-1.0 acceptance and independent verification

## Commands

Run from the `moondelta/` directory with Python 3.10+ and the MoonBit CLI available on `PATH`:

```sh
moon run cmd/moondelta -- examples/diamond.json
python tools/oracle.py examples/diamond.json
python tools/verify.py
```

The CLI command writes its JSON result to stdout. The oracle writes the expected JSON to stdout and recomputes the least fixed point from the current base facts at every snapshot; it does not use the production incremental maintenance algorithm. `tools/verify.py` runs the CLI, checks all steps and the final snapshot against that oracle, and self-tests its comparator with an omitted row, an extra row, and a malformed outer JSON shape. Pass `--target wasm-gc` to the verifier to request the Wasm-GC target, or run it directly with:

```sh
moon run --target wasm-gc cmd/moondelta -- examples/diamond.json
```

If Wasm-GC is unavailable in a particular MoonBit installation, use the default-target command above. A verifier failure includes the mismatching JSON path or the CLI launch/parse error.

## Fixture and expected behavior

`examples/diamond.json` has two paths from `a` to `d`, a downstream `d`/`e` cycle, and a seeded recursive relation. Its named updates remove one path while the other remains, remove the last path, restore and switch paths by insertion/deletion, remove the only seed while the cycle remains, and seed the cycle again. The output has an `initial` step plus one named step per update. Every relation map contains all declared predicates; tuple arrays are unique and lexicographically sorted. In the step after removing the only seed, relations such as `seed`, `live`, and `live_cycle` are present with empty tuple arrays. The final snapshot equals the last step.

`examples/release-regressions.json` adds differential coverage for batched deletion of every external entry to a recursive cycle, same-batch insertion of a replacement branch, re-derivation after a later insertion, and transferring/removing seed support. The default verifier runs both fixtures through the CLI and compares every snapshot with the independent full-recomputation oracle. Use `--input PATH` to check one custom trace instead.

The check is expected to pass only when the CLI produces the exact schema and contents, including rows that must disappear after deletion and rows that return after insertion. Missing/extra relation keys, missing/extra/duplicate rows, unsorted rows, wrong labels, or a wrong final snapshot fail comparison.

## Independence and limits

The Python oracle is intentionally a straightforward naïve evaluator: after each event it seeds the relations from the current EDB and iterates all rules to a least fixed point. It shares the public input/output contract and the supplied fixtures with the CLI, but not its incremental update algorithm. The default verifier checks both bundled traces (the bounded diamond/cycle case and the recursive update regression); `--input PATH` checks one selected trace. This is a useful differential check, not a formal proof. Passing the bundled traces does not prove correctness for every finite Datalog program, malformed input, scale, or runtime configuration. The oracle's performance is not representative of the MoonBit engine.

## Benchmark protocol

Keep correctness runs separate from performance measurements. First run `python tools/verify.py` and preserve its result. Benchmark a fixed, deterministic workload that is large enough to measure; record its source/generator, input SHA-256, rule/fact/update counts, target, MoonBit and Python versions, OS/CPU, and whether compilation is included. Warm the build cache with five discarded invocations, then time 30 identical CLI invocations, recording the median and p95 wall time; report process-launch/build-cache conditions alongside the numbers. Use the same workload and environment for later revisions. The tiny diamond fixture is for acceptance, not a useful throughput workload. Do not treat timings of the Python oracle as an apples-to-apples engine comparison and do not claim a speedup without measured results. No benchmark result is asserted here.
