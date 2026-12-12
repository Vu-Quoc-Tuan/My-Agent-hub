#!/usr/bin/env bash
set -euo pipefail

python3 - "$@" <<'PY'
import argparse
import os
import re
import subprocess
import sys

parser = argparse.ArgumentParser(add_help=False)
parser.add_argument("--all", action="store_true", dest="scan_all")
parser.add_argument("--strict", action="store_true")
args, _ = parser.parse_known_args()

ALLOWED_ENV_NAMES = {
    ".env.example",
    ".env.sample",
    ".env.template",
    ".env.schema",
}
SENSITIVE_EXACT = {".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"}
SENSITIVE_EXTS = (".pem", ".key", ".p12", ".pfx")

MOCK_IMPORT_RE = re.compile(
    r"""(?:\bfrom\s+[\w.]*tests\.(?:mocks|fixtures)\b"""
    r"""|\bimport\s+[\w.]*tests\.(?:mocks|fixtures)\b"""
    r"""|(?:from\s+|require\s*\(\s*|import\s*\(\s*)["'](?:[^"']*/)?tests/(?:mocks|fixtures)(?:/[^"']*)?["'])"""
)

WARN_PATTERNS = [
    (re.compile(r"\b(?:TODO|FIXME|XXX|HACK)\b"), "Leftover TODO/FIXME marker"),
    (re.compile(r"\bNotImplementedError\b|throw new Error\(['\"]not implemented['\"]\)"), "Unimplemented stub/placeholder"),
]

def is_sensitive_file(path: str) -> bool:
    base = os.path.basename(path)
    if base in ALLOWED_ENV_NAMES:
        return False
    return base in SENSITIVE_EXACT or base.startswith(".env.") or base.endswith(SENSITIVE_EXTS)

def is_test_or_example(path: str) -> bool:
    norm = path.replace("\\", "/")
    base = os.path.basename(norm)
    if base.endswith((".example", ".sample", ".template", ".schema")):
        return True
    parts = norm.split("/")
    if any(p in {"tests", "__tests__", "test", "spec", "mocks", "fixtures"} for p in parts[:-1]):
        return True
    if base.startswith("test_") or re.search(r"\.(test|spec)\.[^.]+$", base):
        return True
    return False

check_git = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True)
if check_git.returncode != 0:
    print("Not inside a git repository.", file=sys.stderr)
    sys.exit(1)

os.chdir(check_git.stdout.strip())

blocks: list[str] = []
warnings: list[str] = []
seen: set[tuple[str, str]] = set()

def add_item(bucket: list[str], kind: str, text: str) -> None:
    key = (kind, text)
    if key not in seen:
        seen.add(key)
        bucket.append(text)

def inspect_line(path: str, lineno: int, line: str) -> None:
    if is_test_or_example(path):
        return
    if MOCK_IMPORT_RE.search(line):
        add_item(blocks, "block", f"{path}:{lineno}: Production code must not import from tests/mocks or tests/fixtures")
    for pat, msg in WARN_PATTERNS:
        if pat.search(line):
            add_item(warnings, "warn", f"{path}:{lineno}: {msg}")

def scan_git_diff(cmd: list[str]) -> None:
    res = subprocess.run(cmd, capture_output=True, text=True)
    cur_file = None
    cur_line = 0
    for raw in res.stdout.splitlines():
        if raw.startswith("+++ b/"):
            cur_file = raw[6:]
        elif raw.startswith("@@ "):
            m = re.search(r"\+(\d+)", raw)
            cur_line = int(m.group(1)) if m else 0
        elif raw.startswith("+") and not raw.startswith("+++"):
            if cur_file:
                inspect_line(cur_file, cur_line, raw[1:])
            cur_line += 1

staged = subprocess.run(["git", "diff", "--cached", "--name-status", "--diff-filter=ACMR"], capture_output=True, text=True)
for row in staged.stdout.splitlines():
    parts = row.split("\t")
    rel = parts[-1].strip()
    if rel and is_sensitive_file(rel):
        add_item(blocks, "block", f"{rel}:1: Sensitive file staged in Git (.env/key)")

scan_git_diff(["git", "diff", "--cached", "-U0"])

if args.scan_all:
    scan_git_diff(["git", "diff", "-U0"])
    status = subprocess.run(["git", "status", "--porcelain", "-uall"], capture_output=True, text=True)
    for entry in status.stdout.splitlines():
        if len(entry) < 4:
            continue
        code = entry[:2]
        rel = entry[3:].strip().strip('"')
        if code == "??":
            if is_sensitive_file(rel):
                add_item(blocks, "block", f"{rel}:1: Untracked sensitive file is not gitignored")
            elif os.path.isfile(rel):
                try:
                    with open(rel, "r", encoding="utf-8", errors="ignore") as f:
                        for idx, line in enumerate(f, start=1):
                            inspect_line(rel, idx, line)
                except OSError:
                    pass

if warnings:
    print("=== check-diff warnings ===")
    for w in warnings:
        print(f"WARNING: {w}")

if blocks or (args.strict and warnings):
    if blocks:
        print("=== check-diff blocked ===", file=sys.stderr)
        for b in blocks:
            print(f"ERROR: {b}", file=sys.stderr)
    sys.exit(1)

sys.exit(0)
PY