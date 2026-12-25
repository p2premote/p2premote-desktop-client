#!/usr/bin/env python3
"""
Flutter/Dart 轻量级变异测试驱动器。

用于对 flutter_client/lib/ 下的核心纯逻辑代码（错误投影、信封解析、
发布服务联动计算、展示模型等）执行可控的源码变异，验证单测是否真正捕获行为退化。

退出码约定（与 cargo-mutants 一致）：
  0: 所有可编译变异体均被测试杀死（CAUGHT）或无可变异点
  2: 存在逃逸的变异体（MISSED），说明对应测试断言不足
  1: 环境/基线测试失败或参数错误
"""

from __future__ import annotations

import argparse
import dataclasses
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple


# 核心纯逻辑文件到推荐定向测试文件的映射（保证单次变异测试在秒级完成）
DEFAULT_TEST_MAP: Dict[str, List[str]] = {
    "flutter_client/lib/client_exception.dart": [
        "test/native_web_envelope_test.dart",
        "test/firewall_blocks_panel_test.dart",
    ],
    "flutter_client/lib/native_web_envelope.dart": [
        "test/native_web_envelope_test.dart",
    ],
    "flutter_client/lib/published_services.dart": [
        "test/published_services_test.dart",
    ],
    "flutter_client/lib/connection_display.dart": [
        "test/connection_display_test.dart",
    ],
    "flutter_client/lib/device_display.dart": [
        "test/device_display_test.dart",
    ],
}

# 依赖 dart:html 等浏览器 API 的文件：VM `flutter test` 无法直接加载，需独立浏览器测试覆盖。
BROWSER_ONLY_DART_FILES: Dict[str, str] = {
    "flutter_client/lib/web_api.dart": "依赖 dart:html，需浏览器测试环境（VM flutter test 未加载）",
}

# 默认的关键 Dart 逻辑文件集合（--mode critical 时使用）
CRITICAL_DART_FILES: List[str] = [
    "flutter_client/lib/client_exception.dart",
    "flutter_client/lib/native_web_envelope.dart",
    "flutter_client/lib/published_services.dart",
]

# 仅对高价值、低噪音的运算符与布尔返回进行变异
OPERATOR_MUTATIONS: List[Tuple[str, str, str]] = [
    ("==", "!=", "replace == with !="),
    ("!=", "==", "replace != with =="),
    ("&&", "||", "replace && with ||"),
    ("||", "&&", "replace || with &&"),
    (">=", ">", "replace >= with >"),
    ("<=", "<", "replace <= with <"),
]

BOOL_RETURN_RE = re.compile(r"\breturn\s+(true|false)\s*;")
SKIP_LINE_PREFIXES = (
    "import ",
    "export ",
    "part ",
    "library ",
    "//",
    "/*",
    "*",
    "const ",
    "static const ",
    "@",
    "debugPrint(",
    "print(",
)


@dataclasses.dataclass(frozen=True)
class Mutant:
    file_path: str  # 相对仓库根路径，使用 '/' 分隔
    line_no: int  # 1-based
    col_no: int  # 1-based
    original_line: str
    mutated_line: str
    description: str

    @property
    def label(self) -> str:
        return f"{self.file_path}:{self.line_no}:{self.col_no}: {self.description}"


def parse_unified_diff_lines(diff_text: str) -> Dict[str, Set[int]]:
    """从 unified diff 解析每个被修改文件的新增/改动行号集合（1-based）。"""
    changed: Dict[str, Set[int]] = {}
    current_file: Optional[str] = None
    current_new_line = 0
    hunk_re = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")

    for raw in diff_text.splitlines():
        if raw.startswith("+++ "):
            path = raw[4:].strip()
            if path == "/dev/null":
                current_file = None
            else:
                if path.startswith("b/"):
                    path = path[2:]
                current_file = path.replace("\\", "/")
            continue
        if current_file is None:
            continue
        m = hunk_re.match(raw)
        if m:
            current_new_line = int(m.group(1))
            continue
        if raw.startswith("+") and not raw.startswith("+++"):
            changed.setdefault(current_file, set()).add(current_new_line)
            current_new_line += 1
        elif raw.startswith("-") and not raw.startswith("---"):
            continue
        elif raw.startswith(" ") or raw == "":
            current_new_line += 1

    return changed


def _mask_strings_and_comments(line: str) -> str:
    """将单行中的字符串字面量与行尾注释替换为空格，避免误变异字符串内容。"""
    chars = list(line)
    n = len(chars)
    i = 0
    in_quote: Optional[str] = None
    while i < n:
        ch = chars[i]
        if in_quote is not None:
            chars[i] = " "
            if ch == "\\" and i + 1 < n:
                chars[i + 1] = " "
                i += 2
                continue
            if ch == in_quote:
                in_quote = None
            i += 1
            continue
        if ch == "/" and i + 1 < n and chars[i + 1] == "/":
            for j in range(i, n):
                chars[j] = " "
            break
        if ch in ("'", '"'):
            in_quote = ch
            chars[i] = " "
            i += 1
            continue
        i += 1
    return "".join(chars)


def generate_mutants_for_source(
    rel_path: str,
    source_text: str,
    allowed_lines: Optional[Set[int]] = None,
) -> List[Mutant]:
    """为单个 Dart 源文件生成高价值变异体列表。"""
    mutants: List[Mutant] = []
    lines = source_text.splitlines(keepends=True)
    in_block_comment = False

    for idx, full_line in enumerate(lines, start=1):
        stripped = full_line.strip()
        if in_block_comment:
            if "*/" in stripped:
                in_block_comment = False
            continue
        if stripped.startswith("/*"):
            if "*/" not in stripped[2:]:
                in_block_comment = True
            continue
        if allowed_lines is not None and idx not in allowed_lines:
            continue
        if not stripped or stripped.startswith(SKIP_LINE_PREFIXES):
            continue
        # 跳过纯断言与泛型符号行干扰
        if stripped.startswith("assert(") or stripped.startswith("throw "):
            continue

        masked = _mask_strings_and_comments(full_line)

        # 1. 布尔 return 字面量翻转
        for m in BOOL_RETURN_RE.finditer(masked):
            val = m.group(1)
            replacement = "false" if val == "true" else "true"
            start, end = m.span(1)
            mutated = full_line[:start] + replacement + full_line[end:]
            mutants.append(
                Mutant(
                    file_path=rel_path,
                    line_no=idx,
                    col_no=start + 1,
                    original_line=full_line,
                    mutated_line=mutated,
                    description=f"replace return {val} with return {replacement}",
                )
            )

        # 2. 二元逻辑与比较运算符变异
        for src_op, dst_op, desc in OPERATOR_MUTATIONS:
            search_from = 0
            while True:
                pos = masked.find(src_op, search_from)
                if pos == -1:
                    break
                search_from = pos + len(src_op)
                # 避免把 => 误判，或把 === / !== 之类片段截断
                prev_ch = masked[pos - 1] if pos > 0 else " "
                next_ch = masked[pos + len(src_op)] if pos + len(src_op) < len(masked) else " "
                if src_op in ("==", "!=") and (prev_ch in ("=", "!", "<", ">") or next_ch == "="):
                    continue
                if src_op in (">=", "<=") and prev_ch == "=":
                    continue
                mutated = full_line[:pos] + dst_op + full_line[pos + len(src_op) :]
                mutants.append(
                    Mutant(
                        file_path=rel_path,
                        line_no=idx,
                        col_no=pos + 1,
                        original_line=full_line,
                        mutated_line=mutated,
                        description=desc,
                    )
                )

    return mutants


def resolve_test_targets(rel_path: str, explicit_tests: Sequence[str]) -> List[str]:
    if explicit_tests:
        return list(explicit_tests)
    return list(DEFAULT_TEST_MAP.get(rel_path, []))


def build_flutter_test_command(
    flutter_cmd: str,
    test_targets: Sequence[str],
) -> List[str]:
    return [flutter_cmd, "test", "--no-pub", *test_targets]


def run_flutter_tests(
    flutter_cmd: str,
    flutter_dir: Path,
    test_targets: Sequence[str],
    timeout_sec: int,
) -> Tuple[int, float, str]:
    cmd = build_flutter_test_command(flutter_cmd, test_targets)
    start = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(flutter_dir),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout_sec,
            shell=flutter_cmd.lower().endswith((".bat", ".cmd")),
        )
        return proc.returncode, time.monotonic() - start, proc.stdout
    except subprocess.TimeoutExpired:
        return 124, time.monotonic() - start, "TIMEOUT"


def apply_mutant_text(source_text: str, mutant: Mutant) -> str:
    lines = source_text.splitlines(keepends=True)
    if lines[mutant.line_no - 1] != mutant.original_line:
        raise RuntimeError(f"Line mismatch at {mutant.label}")
    lines[mutant.line_no - 1] = mutant.mutated_line
    return "".join(lines)


def ensure_clean_worktree(repo_root: Path, files: Iterable[str]) -> None:
    rel_list = sorted(set(files))
    if not rel_list:
        return
    proc = subprocess.run(
        ["git", "-C", str(repo_root), "status", "--porcelain", "--", *rel_list],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
    )
    if proc.returncode != 0:
        raise RuntimeError(f"git status failed: {proc.stderr.strip()}")
    if proc.stdout.strip():
        raise RuntimeError(
            "目标 Dart 文件存在未提交修改，为防就地变异破坏工作区已中止；"
            "请先提交或 git stash，或显式传入 --allow-dirty。\n" + proc.stdout.strip()
        )


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Flutter/Dart 轻量级变异测试驱动器")
    parser.add_argument("--repo-root", default=".", help="桌面客户端仓库根目录")
    parser.add_argument("--flutter", default="flutter", help="flutter 可执行文件路径")
    parser.add_argument("--file", action="append", default=[], help="指定待变异的 Dart 文件（相对仓库根）")
    parser.add_argument("--in-diff", help="只对 unified diff 文件中改动到的行生成变异体")
    parser.add_argument("--test", action="append", default=[], help="显式指定 flutter test 目标文件")
    parser.add_argument("--filter", help="仅运行标签匹配该正则的变异体")
    parser.add_argument("--timeout", type=int, default=60, help="单个变异体测试超时秒数")
    parser.add_argument("--list", action="store_true", help="仅列出变异体，不执行测试")
    parser.add_argument("--allow-dirty", action="store_true", help="允许在目标文件有未提交改动时执行")
    args = parser.parse_args(argv)

    repo_root = Path(args.repo_root).resolve()
    flutter_dir = repo_root / "flutter_client"

    diff_lines: Dict[str, Set[int]] = {}
    if args.in_diff:
        diff_text = Path(args.in_diff).read_text(encoding="utf-8", errors="replace")
        diff_lines = parse_unified_diff_lines(diff_text)

    if args.file:
        target_files = [f.replace("\\", "/") for f in args.file]
    elif args.in_diff:
        target_files = sorted(
            p
            for p in diff_lines
            if p.startswith("flutter_client/lib/") and p.endswith(".dart")
        )
    else:
        target_files = list(CRITICAL_DART_FILES)

    filter_re = re.compile(args.filter) if args.filter else None
    mutants_by_file: Dict[str, List[Mutant]] = {}
    total_mutants = 0
    for rel in target_files:
        skip_reason = BROWSER_ONLY_DART_FILES.get(rel)
        if skip_reason is not None:
            print(f"SKIP     {rel}: {skip_reason}")
            continue
        abs_path = repo_root / rel
        if not abs_path.is_file():
            continue
        source = abs_path.read_bytes().decode("utf-8")
        allowed = diff_lines.get(rel) if args.in_diff else None
        ms = generate_mutants_for_source(rel, source, allowed_lines=allowed)
        if filter_re:
            ms = [m for m in ms if filter_re.search(m.label)]
        if ms:
            mutants_by_file[rel] = ms
            total_mutants += len(ms)

    if args.list:
        for rel, ms in mutants_by_file.items():
            for m in ms:
                print(m.label)
        print(f"Total: {total_mutants} Dart mutants")
        return 0

    if total_mutants == 0:
        print("No Dart mutants found for the selected scope.")
        return 0

    if not args.allow_dirty:
        try:
            ensure_clean_worktree(repo_root, mutants_by_file.keys())
        except RuntimeError as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 1

    print(f"Found {total_mutants} Dart mutants across {len(mutants_by_file)} file(s)")
    caught = 0
    missed: List[Mutant] = []
    timeouts = 0
    passed_baselines: Set[Tuple[str, ...]] = set()

    for rel, ms in mutants_by_file.items():
        abs_path = repo_root / rel
        original_bytes = abs_path.read_bytes()
        original_text = original_bytes.decode("utf-8")
        test_targets = resolve_test_targets(rel, args.test)
        baseline_key = tuple(build_flutter_test_command(args.flutter, test_targets))

        # 按实际测试命令缓存已通过的基线，避免对共享同一测试目标的文件重复跑基线
        if baseline_key in passed_baselines:
            print(
                f"ok       Baseline reused for {rel} "
                f"({', '.join(test_targets) or 'all tests'})"
            )
        else:
            rc, elapsed, out = run_flutter_tests(
                args.flutter, flutter_dir, test_targets, args.timeout
            )
            if rc != 0:
                print(
                    f"FAILED   Unmutated baseline for {rel} in {elapsed:.1f}s\n{out}",
                    file=sys.stderr,
                )
                return 1
            passed_baselines.add(baseline_key)
            print(
                f"ok       Baseline for {rel} "
                f"({', '.join(test_targets) or 'all tests'}) in {elapsed:.1f}s"
            )

        try:
            for m in ms:
                mutated_text = apply_mutant_text(original_text, m)
                abs_path.write_bytes(mutated_text.encode("utf-8"))
                try:
                    rc, elapsed, _ = run_flutter_tests(
                        args.flutter, flutter_dir, test_targets, args.timeout
                    )
                finally:
                    abs_path.write_bytes(original_bytes)

                if rc == 0:
                    missed.append(m)
                    print(f"MISSED   {m.label} in {elapsed:.1f}s")
                elif rc == 124:
                    timeouts += 1
                    print(f"TIMEOUT  {m.label} in {elapsed:.1f}s")
                else:
                    caught += 1
                    print(f"caught   {m.label} in {elapsed:.1f}s")
        finally:
            abs_path.write_bytes(original_bytes)

    print(
        f"\nDart mutation summary: {total_mutants} tested, "
        f"{caught} caught, {len(missed)} missed, {timeouts} timeout"
    )
    if missed:
        print("Surviving (MISSED) Dart mutants:")
        for m in missed:
            print(f"  - {m.label}")
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
