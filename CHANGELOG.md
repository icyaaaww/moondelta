# Changelog

## 0.2.0 — bounded pre-1.0 release

- Document the supported positive, finite, in-memory Datalog scope, API status, package installation, and CLI example without implying persistence, formal verification, or performance guarantees.
- Add a recursive update trace that the release verifier checks against the independent full-recomputation oracle, covering deletion of every external cycle entry, same-batch replacement insertion, re-derivation, and seed transfer/removal.
- Keep the public API and maintenance semantics unchanged; this is a pre-1.0 version and does not promise API compatibility before 1.0.
