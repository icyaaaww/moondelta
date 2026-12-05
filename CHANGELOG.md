# Changelog

## 0.3.0 — indexed joins, query API, randomized differential tests

- **Performance:** every closure relation now maintains a per-column hash index (value → rows), kept in sync on insertion and DRed removal. Joins look up constants and bound variables in these indexes, expand the body atom with the fewest candidates first (greedy, binding-aware order), and fail immediately when any remaining atom has no candidates. On the bundled transitive-closure benchmark (`tools/bench.py`) the median CLI wall time drops from 2.56 s to 0.30 s (120 nodes) and from 34.9 s to 1.28 s (250 nodes); see docs/ACCEPTANCE.md for the environment.
- **Library API:** add `Database::query(pattern)` (index-backed pattern lookup with constants, variables and repeated variables; sorted unique rows; raises `InputError` on unknown predicate or arity mismatch), `Database::contains`, `Database::is_input` and `Database::predicates`. Existing functions and the JSON trace format are unchanged.
- **Testing:** add a randomized differential test to `moon test`: 300 seeded random programs (recursion, constants, repeated variables, zero-ary predicates, EDB/IDB overlap), each with 8 random add/remove batches, compared after every step with an independent naive evaluator; `query` is cross-checked against `snapshot`. Add query API unit tests.
- **Tooling:** add `tools/bench.py`, a deterministic workload generator and timer that follows the benchmark protocol (release build, compilation excluded, warm-up, median/p95, input SHA-256).
- Still pre-1.0: no API compatibility promise before 1.0.

## 0.2.0 — bounded pre-1.0 release

- Document the supported positive, finite, in-memory Datalog scope, API status, package installation, and CLI example without implying persistence, formal verification, or performance guarantees.
- Add a recursive update trace that the release verifier checks against the independent full-recomputation oracle, covering deletion of every external cycle entry, same-batch replacement insertion, re-derivation, and seed transfer/removal.
- Keep the public API and maintenance semantics unchanged; this is a pre-1.0 version and does not promise API compatibility before 1.0.
