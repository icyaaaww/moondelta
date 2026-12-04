#!/usr/bin/env python3
"""Compare MoonDelta's CLI snapshots with the independent full-recompute oracle."""

from __future__ import annotations

import argparse
import copy
import json
import subprocess
import sys
from pathlib import Path
from typing import Any

from oracle import InputError, _object_no_duplicates, _reject_constant, evaluate


ROOT = Path(__file__).resolve().parents[1]


def _first_difference(actual: Any, expected: Any, path: str = "$out") -> str | None:
    if isinstance(expected, dict):
        if not isinstance(actual, dict):
            return f"{path}: expected object, got {type(actual).__name__}"
        actual_keys, expected_keys = set(actual), set(expected)
        if actual_keys != expected_keys:
            missing, extra = sorted(expected_keys - actual_keys), sorted(actual_keys - expected_keys)
            return f"{path}: missing keys {missing!r}, extra keys {extra!r}"
        for key in sorted(expected):
            difference = _first_difference(actual[key], expected[key], f"{path}.{key}")
            if difference:
                return difference
        return None
    if isinstance(expected, list):
        if not isinstance(actual, list):
            return f"{path}: expected array, got {type(actual).__name__}"
        if len(actual) != len(expected):
            return f"{path}: expected {len(expected)} items, got {len(actual)}"
        for index, (actual_item, expected_item) in enumerate(zip(actual, expected)):
            difference = _first_difference(actual_item, expected_item, f"{path}[{index}]")
            if difference:
                return difference
        return None
    if type(actual) is not type(expected):
        return f"{path}: expected {type(expected).__name__}, got {type(actual).__name__}"
    if actual != expected:
        return f"{path}: expected {expected!r}, got {actual!r}"
    return None


def _self_test(expected: dict[str, Any]) -> None:
    if _first_difference(copy.deepcopy(expected), expected) is not None:
        raise AssertionError("comparator rejected an identical result")
    if _first_difference([], expected) is None:
        raise AssertionError("comparator failed to detect a malformed outer shape")

    missing = copy.deepcopy(expected)
    found = False
    for step in missing["steps"]:
        for predicate, rows in step["relations"].items():
            if rows:
                rows.pop(0)
                found = True
                break
        if found:
            break
    if not found or _first_difference(missing, expected) is None:
        raise AssertionError("comparator failed to detect an omitted relation row")

    extra = copy.deepcopy(expected)
    found = False
    for step in extra["steps"]:
        for predicate, rows in step["relations"].items():
            if rows and rows[0]:
                arity = len(rows[0])
                sentinel = "__moon_delta_verifier_corruption__"
                candidate = [sentinel] * arity
                while candidate in rows:
                    sentinel += "x"
                    candidate = [sentinel] * arity
                rows.append(candidate)
                rows.sort()
                found = True
                break
        if found:
            break
    if not found or _first_difference(extra, expected) is None:
        raise AssertionError("comparator failed to detect an extra relation row")




def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", help="optional input JSON path (relative paths use the subproject root; default checks bundled traces)")
    parser.add_argument("--moon", default="moon", help="Moon tool executable")
    parser.add_argument("--target", help="optional Moon target, for example wasm-gc; omit for the compatible default")
    return parser.parse_args()


def main() -> int:
    args = _parse_args()
    input_paths = (
        [ROOT / "examples/diamond.json", ROOT / "examples/release-regressions.json"]
        if args.input is None
        else [Path(args.input)]
    )
    passed: list[str] = []
    for input_path in input_paths:
        if not input_path.is_absolute():
            input_path = ROOT / input_path
        try:
            document = json.loads(input_path.read_text(encoding="utf-8"), object_pairs_hook=_object_no_duplicates, parse_constant=_reject_constant)
            expected = evaluate(document)
            _self_test(expected)
        except (OSError, UnicodeError, json.JSONDecodeError, InputError, AssertionError) as exc:
            print(f"verify: cannot prepare expected result for {input_path}: {exc}", file=sys.stderr)
            return 2

        command = [args.moon, "run"]
        if args.target:
            command += ["--target", args.target]
        command += ["cmd/moondelta", "--", str(input_path)]
        try:
            completed = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, check=False)
        except OSError as exc:
            print(f"verify: could not launch {' '.join(command)!r}: {exc}", file=sys.stderr)
            return 2
        if completed.returncode != 0:
            print(f"verify: CLI exited with status {completed.returncode}: {' '.join(command)}", file=sys.stderr)
            if completed.stderr:
                print(completed.stderr, file=sys.stderr, end="" if completed.stderr.endswith("\n") else "\n")
            return 1
        try:
            actual = json.loads(completed.stdout, object_pairs_hook=_object_no_duplicates, parse_constant=_reject_constant)
        except (json.JSONDecodeError, InputError) as exc:
            print(f"verify: CLI stdout for {input_path} is not exactly one valid JSON document: {exc}", file=sys.stderr)
            if completed.stderr:
                print(completed.stderr, file=sys.stderr, end="" if completed.stderr.endswith("\n") else "\n")
            return 1

        difference = _first_difference(actual, expected)
        if difference:
            print(f"verify: output mismatch for {input_path}: {difference}", file=sys.stderr)
            return 1
        passed.append(str(input_path.relative_to(ROOT)) if input_path.is_relative_to(ROOT) else str(input_path))

    print(f"PASS: {', '.join(passed)} match the independent oracle; omission, extra-row, and malformed-shape comparator self-tests passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
