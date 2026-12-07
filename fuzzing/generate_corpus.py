#!/usr/bin/env python3
"""Materialize a representative initial corpus from Milestone 3 cases."""

from __future__ import annotations

import argparse
import importlib.util
from pathlib import Path
import sys


SELECTED_CASES = {
    "minimal_elf64",
    "complete_tables",
    "program_table_ends_at_eof",
    "extended_numbering",
    "nobits_outside_file",
    "header_63_bytes",
    "plain_text",
    "elf32",
    "big_endian",
    "maximum_program_offset",
    "segment_bytes_out_of_range",
    "name_table_wrong_type",
    "unterminated_section_name",
    "section_count_multiplication_overflow",
}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()

    project_dir = Path(__file__).resolve().parent.parent
    m3_driver = project_dir / "dynamic_analysis" / "tests" / "run_test_cases.py"
    spec = importlib.util.spec_from_file_location("m3_dynamic_cases", m3_driver)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"unable to load M3 test definitions from {m3_driver}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)

    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    generated: set[str] = set()
    for case in module.make_cases():
        if case.name not in SELECTED_CASES:
            continue
        (output_dir / f"{case.name}.seed").write_bytes(case.data)
        generated.add(case.name)

    missing = SELECTED_CASES - generated
    if missing:
        raise RuntimeError(f"M3 cases not found: {', '.join(sorted(missing))}")
    print(f"Generated {len(generated)} corpus seeds in {output_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
