# MoonDelta 0.2.0 (pre-1.0)

MoonDelta is an in-memory MoonBit library for maintaining the consequences of finite, positive Datalog rules as input facts change. The CLI reads one JSON trace and prints a full relation snapshot after initialization and each update. It is not a persistent database or a formally verified implementation.

We chose 0.2.0 because the public API may still change incompatibly. A 1.0 release would signal a compatibility commitment we are not making yet.

## Run the diamond

From this module directory, with `moon` on `PATH`:

```sh
moon version --all
moon check --target wasm-gc
moon build --target wasm-gc
moon test --target wasm-gc
moon run cmd/moondelta -- examples/diamond.json
python tools/verify.py
```

The development toolchain is `moon 0.1.20261016` (`1af328f`), `moonc v0.10.16+b1a0e846e`, with the Wasm-GC target. `moon.mod` declares `moonbitlang/x@0.5.5` for file access and process exit in the CLI; the engine uses MoonBit core alone. First use needs a populated MoonBit package cache or registry access. Python is only needed for the independent oracle, not for the CLI. The example's first deletion removes one path to `d`; another path still supports it. The next deletion cuts off the final entry into the `d`/`e` cycle. Structural reachability *within* the cycle remains; liveness from the external seed does not.

## Install and use

Add the library to a consumer module:

```sh
moon add icyaaaww/moondelta@0.2.0
```

Import it in the consumer package's `moon.pkg`:

```moonbit
import {
  "icyaaaww/moondelta" @moondelta,
}
```

The [library example](#library) shows constructing a rule, updating a database, and taking a snapshot. The bundled CLI is provided as a checkout example; this release does not promise a separately installed CLI binary.

## JSON contract

```json
{"version":1,"rules":[{"head":["reach","$x","$y"],"body":[["edge","$x","$y"]]}],"facts":[["edge","a","b"]],"updates":[{"label":"remove","add":[],"remove":[["edge","a","b"]]}]}
```

The result for that trace is:

```json
{"version":1,"steps":[{"label":"initial","relations":{"edge":[["a","b"]],"reach":[["a","b"]]}},{"label":"remove","relations":{"edge":[],"reach":[]}}],"final":{"edge":[],"reach":[]}}
```

- Atoms are nonempty arrays of strings: a nonempty predicate name followed by zero or more arguments. Each predicate has one arity across the whole trace. In rule arguments any string starting with `$` denotes a variable; everything else is a constant. Facts must be ground. Repeated variables constrain equality. Every head variable must occur in the body. An empty body is allowed for a ground head.
- `facts` are explicit input (EDB), distinct from the derived closure. An update checks both operation lists against the **old EDB**. Removing a missing or merely derived fact, adding an existing input, duplicate initial facts, repeated operations, and cross-list overlap are errors. An existing derived-only fact can gain explicit support. The typed update API leaves the database unchanged when a batch is invalid.
- All fields shown are required. Unknown fields, duplicate object keys, wrong JSON types, inconsistent arities, and unsafe rules are rejected. Update labels are strings and need not be unique. Invalid CLI inputs produce a diagnostic and nonzero exit, not a partial trace.
- All predicates declared anywhere in the input appear in every snapshot, even those first used in later updates. Empty relations are `[]`; a true zero-arity relation is `[[]]`. Rows are unique, sorted lexicographically by Unicode scalar value, as are predicate keys. There is no negation, arithmetic, aggregation, function construction, or rule mutation.

## Library

Import `"icyaaaww/moondelta"` in `moon.pkg`. The public types `Atom`, `Rule`, and `Fact` use read-only arrays. `Database::new` validates rules and materializes their least closure. `update` accepts one atomic batch; `snapshot` returns a new JSON value independent of later mutations. `run_json` is the all-in-one trace entry point.

```moonbit
fn example() -> Json raise {
  let r : @moondelta.Rule = {
    head: { predicate: "seen", terms: ["$x"] },
    body: [{ predicate: "item", terms: ["$x"] }],
  }
  let db = @moondelta.Database::new([r], [])
  db.update(add=[{ predicate: "item", values: ["a"] }], remove=[])
  db.snapshot()
}
```

## Maintenance algorithm and limits

Relations are hash sets of immutable tuples, partitioned by predicate. On insertion, a frontier contains only newly true tuples. Each tuple drives the rule positions indexed for its predicate. The other body atoms join against the current closure. New heads are deduplicated and become the next frontier until no new tuple appears. Ground empty-body rules seed the initial frontier.

Deletion uses delete/rederive (DRed). With all batch removals first withdrawn from the EDB, propagate potential losses against the **old** closure. A still-explicit tuple is a support boundary. Remove the entire candidate set from the closure, then test only candidate heads for a surviving rule witness, with the head's variables already bound to that candidate. Reinsert these witnessed seeds and propagate a frontier restricted to the candidate set. Thus alternate paths can restore a tuple, but a cycle cannot serve as its own starting witness. Finally process any additions against the restored closure. Updates do not rematerialize all rules from the EDB.

This implementation targets inspection and small, finite inputs. Joins scan the matching predicate relation; there are no per-column indexes, join optimizer, persistence, transaction isolation between threads, or resource quotas. Recursive closure and candidate sets can approach the entire database. Wide joins can enumerate many witnesses, deeply nested rule bodies use the call stack, and emitting all snapshots costs memory proportional to their combined size. No performance or adoption claims are made. The independent recomputation harness checks finite examples, not a formal proof; see [acceptance](docs/ACCEPTANCE.md).

The [CI workflow](.github/workflows/ci.yml) runs when this module is the repository root in the standalone `icyaaaww/moondelta` repository. GitHub does not discover this workflow while `moondelta/` is nested inside the parent `dsh-soul` repository; in that layout, run the commands above manually.

## License

MIT. The full notice is in [LICENSE](LICENSE). The MoonBit toolchain and its dependencies retain their own licenses.
