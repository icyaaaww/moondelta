#!/usr/bin/env python3
"""Independent, deliberately naive full-recomputation oracle for MoonDelta v0.2.0."""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any


class InputError(ValueError):
    """The input is outside the supported MoonDelta v0.2.0 contract."""


def _object_no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise InputError(f"duplicate JSON object key: {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise InputError(f"invalid JSON constant: {value}")


def _object(value: Any, where: str, keys: set[str]) -> dict[str, Any]:
    if not isinstance(value, dict) or value.keys() != keys:
        raise InputError(f"{where} must be an object with keys {sorted(keys)!r}")
    return value


def _atom(value: Any, where: str) -> tuple[str, ...]:
    if not isinstance(value, list) or not value:
        raise InputError(f"{where} must be a non-empty array")
    if any(not isinstance(part, str) for part in value):
        raise InputError(f"{where} must contain only strings")
    if not value[0]:
        raise InputError(f"{where} predicate name must be non-empty")
    return tuple(value)


def _is_variable(term: str) -> bool:
    return term.startswith("$")


def _parse(document: Any) -> tuple[list[tuple[tuple[str, ...], tuple[tuple[str, ...], ...]]], set[tuple[str, ...]], list[tuple[str, list[tuple[str, ...]], list[tuple[str, ...]]]], dict[str, int]]:
    root = _object(document, "input", {"version", "rules", "facts", "updates"})
    if type(root["version"]) is not int or root["version"] != 1:
        raise InputError("version must be integer 1")
    if not isinstance(root["rules"], list):
        raise InputError("rules must be an array")
    if not isinstance(root["facts"], list):
        raise InputError("facts must be an array")
    if not isinstance(root["updates"], list):
        raise InputError("updates must be an array")

    arities: dict[str, int] = {}

    def register(atom: tuple[str, ...], where: str) -> None:
        predicate = atom[0]
        arity = len(atom) - 1
        prior = arities.setdefault(predicate, arity)
        if prior != arity:
            raise InputError(f"arity mismatch for {predicate!r} at {where}: expected {prior}, got {arity}")

    rules: list[tuple[tuple[str, ...], tuple[tuple[str, ...], ...]]] = []
    for i, raw_rule in enumerate(root["rules"]):
        rule = _object(raw_rule, f"rules[{i}]", {"head", "body"})
        head = _atom(rule["head"], f"rules[{i}].head")
        if not isinstance(rule["body"], list):
            raise InputError(f"rules[{i}].body must be an array")
        body = tuple(_atom(atom, f"rules[{i}].body[{j}]") for j, atom in enumerate(rule["body"]))
        register(head, f"rules[{i}].head")
        for j, atom in enumerate(body):
            register(atom, f"rules[{i}].body[{j}]")
        bound = {term for atom in body for term in atom[1:] if _is_variable(term)}
        unsafe = {term for term in head[1:] if _is_variable(term)} - bound
        if unsafe:
            raise InputError(f"rules[{i}] has unbound head variable(s): {sorted(unsafe)!r}")
        rules.append((head, body))

    facts: set[tuple[str, ...]] = set()
    for i, raw_fact in enumerate(root["facts"]):
        fact = _atom(raw_fact, f"facts[{i}]")
        if any(_is_variable(term) for term in fact[1:]):
            raise InputError(f"facts[{i}] must be ground")
        register(fact, f"facts[{i}]")
        if fact in facts:
            raise InputError(f"duplicate initial fact at facts[{i}]: {list(fact)!r}")
        facts.add(fact)

    updates: list[tuple[str, list[tuple[str, ...]], list[tuple[str, ...]]]] = []
    for i, raw_update in enumerate(root["updates"]):
        update = _object(raw_update, f"updates[{i}]", {"label", "add", "remove"})
        label = update["label"]
        if not isinstance(label, str):
            raise InputError(f"updates[{i}].label must be a string")
        parsed_ops: list[list[tuple[str, ...]]] = []
        for field in ("add", "remove"):
            raw_ops = update[field]
            if not isinstance(raw_ops, list):
                raise InputError(f"updates[{i}].{field} must be an array")
            ops = [_atom(atom, f"updates[{i}].{field}[{j}]") for j, atom in enumerate(raw_ops)]
            seen: set[tuple[str, ...]] = set()
            for j, atom in enumerate(ops):
                if any(_is_variable(term) for term in atom[1:]):
                    raise InputError(f"updates[{i}].{field}[{j}] must be ground")
                register(atom, f"updates[{i}].{field}[{j}]")
                if atom in seen:
                    raise InputError(f"duplicate {field} operation at updates[{i}].{field}[{j}]")
                seen.add(atom)
            parsed_ops.append(ops)
        adds, removes = parsed_ops
        if set(adds) & set(removes):
            raise InputError(f"updates[{i}] both adds and removes the same fact")
        updates.append((label, adds, removes))

    return rules, facts, updates, arities


def _derive(rules: list[tuple[tuple[str, ...], tuple[tuple[str, ...], ...]]], base: set[tuple[str, ...]], arities: dict[str, int]) -> dict[str, set[tuple[str, ...]]]:
    """Rebuild the least fixed point from EDB; intentionally not incremental."""
    relations: dict[str, set[tuple[str, ...]]] = {name: set() for name in arities}
    for fact in base:
        relations[fact[0]].add(fact[1:])

    while True:
        additions: set[tuple[str, ...]] = set()
        for head, body in rules:
            bindings: list[dict[str, str]] = [{}]
            for atom in body:
                rows = relations[atom[0]]
                next_bindings: list[dict[str, str]] = []
                for binding in bindings:
                    for row in rows:
                        matched = binding.copy()
                        for term, value in zip(atom[1:], row):
                            if _is_variable(term):
                                previous = matched.get(term)
                                if previous is not None and previous != value:
                                    break
                                matched[term] = value
                            elif term != value:
                                break
                        else:
                            next_bindings.append(matched)
                bindings = next_bindings
                if not bindings:
                    break
            for binding in bindings:
                tuple_args = tuple(binding[term] if _is_variable(term) else term for term in head[1:])
                row = (head[0], *tuple_args)
                if tuple_args not in relations[head[0]]:
                    additions.add(row)
        if not additions:
            return relations
        for predicate, *args in additions:
            relations[predicate].add(tuple(args))


def _snapshot(relations: dict[str, set[tuple[str, ...]]]) -> dict[str, list[list[str]]]:
    return {predicate: [list(row) for row in sorted(rows)] for predicate, rows in sorted(relations.items())}


def evaluate(document: Any) -> dict[str, Any]:
    rules, facts, updates, arities = _parse(document)
    steps: list[dict[str, Any]] = [{"label": "initial", "relations": _snapshot(_derive(rules, facts, arities))}]
    for index, (label, adds, removes) in enumerate(updates):
        # Validate the whole event before changing base state (batch atomicity).
        for fact in adds:
            if fact in facts:
                raise InputError(f"updates[{index}] adds existing EDB fact {list(fact)!r}")
        for fact in removes:
            if fact not in facts:
                raise InputError(f"updates[{index}] removes missing EDB fact {list(fact)!r}")
        facts.difference_update(removes)
        facts.update(adds)
        steps.append({"label": label, "relations": _snapshot(_derive(rules, facts, arities))})
    return {"version": 1, "steps": steps, "final": steps[-1]["relations"]}


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1:
        print(f"usage: {Path(sys.argv[0]).name} INPUT.json", file=sys.stderr)
        return 2
    try:
        document = json.loads(Path(args[0]).read_text(encoding="utf-8"), object_pairs_hook=_object_no_duplicates, parse_constant=_reject_constant)
        result = evaluate(document)
    except (OSError, UnicodeError, json.JSONDecodeError, InputError) as exc:
        print(f"oracle: {exc}", file=sys.stderr)
        return 2
    json.dump(result, sys.stdout, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
