#!/usr/bin/env python3
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dart_mutants as dm


class DartMutantsUnitTest(unittest.TestCase):
    def test_parse_unified_diff_lines_extracts_added_lines(self) -> None:
        diff = "\n".join(
            [
                "diff --git a/flutter_client/lib/web_api.dart b/flutter_client/lib/web_api.dart",
                "--- a/flutter_client/lib/web_api.dart",
                "+++ b/flutter_client/lib/web_api.dart",
                "@@ -10,3 +10,4 @@",
                " context line",
                "-old line",
                "+new line 11",
                "+new line 12",
                " tail line",
            ]
        )
        parsed = dm.parse_unified_diff_lines(diff)
        self.assertEqual(parsed, {"flutter_client/lib/web_api.dart": {11, 12}})

    def test_generate_mutants_skips_strings_comments_and_imports(self) -> None:
        src = "\n".join(
            [
                "import 'package:flutter/material.dart';",
                "// a == b && c != d",
                "const msg = 'a == b && return true;';",
                "bool check(int a, int b) {",
                "  if (a == b && a >= 1) {",
                "    return true;",
                "  }",
                "  return false;",
                "}",
            ]
        )
        mutants = dm.generate_mutants_for_source("flutter_client/lib/sample.dart", src)
        descs = [(m.line_no, m.description) for m in mutants]
        self.assertEqual(
            descs,
            [
                (5, "replace == with !="),
                (5, "replace && with ||"),
                (5, "replace >= with >"),
                (6, "replace return true with return false"),
                (8, "replace return false with return true"),
            ],
        )

    def test_apply_mutant_replaces_only_target_line(self) -> None:
        src = "bool ok(int x) {\n  if (x == 1) {\n    return true;\n  }\n  return false;\n}\n"
        mutants = dm.generate_mutants_for_source("flutter_client/lib/sample.dart", src)
        target = next(m for m in mutants if m.line_no == 2 and "==" in m.description)
        mutated = dm.apply_mutant_text(src, target)
        self.assertIn("if (x != 1) {", mutated)
        self.assertIn("return true;", mutated)


if __name__ == "__main__":
    unittest.main()
