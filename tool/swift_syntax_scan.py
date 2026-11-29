#!/usr/bin/env python3
"""Lists syntax errors in Swift files, for machines without a Swift compiler.

Development tool only. The iOS implementation was written on Windows, where
nothing can compile it. This script parses the sources with the tree-sitter
Swift grammar, which catches unbalanced braces and malformed statements.

It is not a compiler and not Apple's parser:

  * it finds no type errors, no misspelt API names, no missing imports;
  * it reports the valid idiom `.success(())` as "missing !" (the grammar does
    not know an empty tuple as an argument);
  * a clean result therefore means "no syntax error this grammar can see".

Usage:

    pip install tree-sitter tree-sitter-swift
    python tool/swift_syntax_scan.py packages/video_normalizer_ios packages/video_normalizer/example/ios/RunnerTests

Exits 1 when a problem other than the known false alarm is found.
"""

from __future__ import annotations

import sys
from pathlib import Path

try:
    import tree_sitter
    import tree_sitter_swift
except ImportError:
    sys.stderr.write("Install the parser first: pip install tree-sitter tree-sitter-swift\n")
    sys.exit(2)

KNOWN_FALSE_ALARM = ".success(())"


def collect(node, lines: list[str], found: list[tuple[int, int, str, str]]) -> None:
    if node.type == "ERROR" or node.is_missing:
        row, column = node.start_point
        text = lines[row].strip() if row < len(lines) else ""
        kind = f"missing {node.type}" if node.is_missing else "syntax error"
        found.append((row + 1, column + 1, kind, text[:110]))
        return
    for child in node.children:
        collect(child, lines, found)


def main(arguments: list[str]) -> int:
    if not arguments:
        sys.stderr.write(__doc__ or "")
        return 2
    parser = tree_sitter.Parser(tree_sitter.Language(tree_sitter_swift.language()))
    files: list[Path] = []
    for argument in arguments:
        path = Path(argument)
        files += sorted(path.rglob("*.swift")) if path.is_dir() else [path]
    # Generated code is the generator's business.
    files = [f for f in files if not f.name.endswith(".g.swift") and "ephemeral" not in f.parts]

    real = 0
    total_lines = 0
    for file in files:
        text = file.read_text(encoding="utf-8")
        lines = text.splitlines()
        total_lines += len(lines)
        found: list[tuple[int, int, str, str]] = []
        collect(parser.parse(text.encode("utf-8")).root_node, lines, found)
        problems = [f for f in found if KNOWN_FALSE_ALARM not in f[3]]
        alarms = len(found) - len(problems)
        note = f", {alarms} known false alarm(s)" if alarms else ""
        print(f"{file.name}: {len(lines)} lines, {len(problems)} problem(s){note}")
        for row, column, kind, line in problems:
            print(f"    {row}:{column} {kind}: {line}")
        real += len(problems)
    print(f"\n{len(files)} files, {total_lines} lines, {real} problem(s).")
    return 1 if real else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
