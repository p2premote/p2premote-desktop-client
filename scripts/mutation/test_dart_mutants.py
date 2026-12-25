#!/usr/bin/env python3
import io
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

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

    def test_web_api_is_marked_browser_only_and_skipped_without_running_vm_tests(self) -> None:
        self.assertNotIn("flutter_client/lib/web_api.dart", dm.DEFAULT_TEST_MAP)
        self.assertNotIn("flutter_client/lib/web_api.dart", dm.CRITICAL_DART_FILES)
        self.assertIn("flutter_client/lib/web_api.dart", dm.BROWSER_ONLY_DART_FILES)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            web_api = root / "flutter_client" / "lib" / "web_api.dart"
            web_api.parent.mkdir(parents=True)
            web_api.write_text("bool ok(int x) { return x == 1; }\n", encoding="utf-8")

            stdout = io.StringIO()
            with mock.patch.object(dm, "run_flutter_tests") as mock_run, redirect_stdout(stdout):
                rc = dm.main(
                    [
                        "--repo-root",
                        str(root),
                        "--file",
                        "flutter_client/lib/web_api.dart",
                        "--allow-dirty",
                    ]
                )

            self.assertEqual(rc, 0)
            mock_run.assert_not_called()
            self.assertIn("SKIP", stdout.getvalue())
            self.assertIn("浏览器", stdout.getvalue())

    def test_shared_test_command_reuses_passed_baseline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            lib_dir = root / "flutter_client" / "lib"
            lib_dir.mkdir(parents=True)
            (lib_dir / "a.dart").write_text("bool a(int x) {\n  return x == 1;\n}\n", encoding="utf-8")
            (lib_dir / "b.dart").write_text("bool b(int y) {\n  return y == 2;\n}\n", encoding="utf-8")

            observed_states = []

            def fake_run(_flutter_cmd, _flutter_dir, test_targets, _timeout):
                # 只要任意文件被变异（包含 !=）就判定变异体被杀死；基线未变异返回 0
                a_text = (lib_dir / "a.dart").read_text(encoding="utf-8")
                b_text = (lib_dir / "b.dart").read_text(encoding="utf-8")
                is_mutated = ("!=" in a_text) or ("!=" in b_text)
                observed_states.append((tuple(test_targets), is_mutated))
                return (1 if is_mutated else 0), 0.1, ""

            stdout = io.StringIO()
            with mock.patch.object(dm, "run_flutter_tests", side_effect=fake_run), redirect_stdout(stdout):
                rc = dm.main(
                    [
                        "--repo-root",
                        str(root),
                        "--file",
                        "flutter_client/lib/a.dart",
                        "--file",
                        "flutter_client/lib/b.dart",
                        "--test",
                        "test/shared_test.dart",
                        "--allow-dirty",
                    ]
                )

            self.assertEqual(rc, 0)
            baseline_runs = [s for s in observed_states if not s[1]]
            mutant_runs = [s for s in observed_states if s[1]]
            self.assertEqual(len(baseline_runs), 1)
            self.assertEqual(len(mutant_runs), 2)
            self.assertIn("Baseline reused", stdout.getvalue())

    def test_dirty_worktree_message_recommends_git_stash(self) -> None:
        fake_proc = subprocess.CompletedProcess(
            args=["git"], returncode=0, stdout=" M flutter_client/lib/published_services.dart\n", stderr=""
        )
        with mock.patch.object(dm.subprocess, "run", return_value=fake_proc):
            with self.assertRaises(RuntimeError) as ctx:
                dm.ensure_clean_worktree(Path("."), ["flutter_client/lib/published_services.dart"])
        message = str(ctx.exception)
        self.assertIn("git stash", message)
        self.assertNotIn("暂存", message)


if __name__ == "__main__":
    unittest.main()
