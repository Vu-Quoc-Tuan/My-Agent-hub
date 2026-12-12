#!/usr/bin/env bash
set -euo pipefail

[ "$#" -eq 0 ] && exit 0

python3 - "$@" <<'PY'
import glob
import os
import re
import shutil
import subprocess
import sys

SKIP_DIR_PARTS = {".git", "node_modules", ".venv", "venv", "__pycache__", "dist", "build"}
FORMAT_TIMEOUT_SEC = 3

SECRET_PATTERNS = [
    (re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----"), "Private key header detected"),
    (re.compile(r"\bsk-(?:proj-)?[A-Za-z0-9_-]{20,}\b"), "Possible API secret key (sk-...)"),
    (re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "Possible AWS Access Key ID (AKIA...)"),
    (re.compile(r"\bghp_[A-Za-z0-9]{36}\b"), "Possible GitHub personal access token"),
    (re.compile(r"\bglpat-[A-Za-z0-9_-]{20,}\b"), "Possible GitLab personal access token"),
    (re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"), "Possible Slack token"),
]

MOCK_IMPORT_RE = re.compile(
    r"""(?:\bfrom\s+[\w.]*tests\.(?:mocks|fixtures)\b"""
    r"""|\bimport\s+[\w.]*tests\.(?:mocks|fixtures)\b"""
    r"""|(?:from\s+|require\s*\(\s*|import\s*\(\s*)["'](?:[^"']*/)?tests/(?:mocks|fixtures)(?:/[^"']*)?["'])"""
)

def ancestors_to_repo_root(file_path: str) -> list[str]:
    dirs = []
    cur = os.path.dirname(os.path.abspath(file_path))
    while True:
        dirs.append(cur)
        if os.path.exists(os.path.join(cur, ".git")):
            break
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    return dirs

def file_contains(path: str, pattern: str) -> bool:
    if not os.path.isfile(path):
        return False
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            return re.search(pattern, f.read()) is not None
    except OSError:
        return False

def find_local_bin(dirs: list[str], rel_paths: list[str], global_name: str | None = None) -> str | None:
    for d in dirs:
        for rel in rel_paths:
            cand = os.path.join(d, rel)
            if os.path.isfile(cand) and os.access(cand, os.X_OK):
                return cand
    return shutil.which(global_name) if global_name else None

def run_quiet(cmd: list[str], cwd: str) -> None:
    try:
        subprocess.run(
            cmd,
            cwd=cwd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=FORMAT_TIMEOUT_SEC,
        )
    except Exception:
        pass

def format_file(abs_path: str) -> None:
    dirs = ancestors_to_repo_root(abs_path)
    root = dirs[-1]
    ext = os.path.splitext(abs_path)[1].lstrip(".").lower()

    if ext in {"ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "css", "scss", "md", "yaml", "yml"}:
        has_biome_cfg = any(
            os.path.isfile(os.path.join(d, "biome.json")) or os.path.isfile(os.path.join(d, "biome.jsonc"))
            for d in dirs
        )
        if has_biome_cfg:
            biome = find_local_bin(dirs, ["node_modules/.bin/biome"])
            if biome:
                run_quiet([biome, "format", "--write", abs_path], cwd=root)
                return

        has_prettier_cfg = any(
            glob.glob(os.path.join(d, ".prettierrc*"))
            or glob.glob(os.path.join(d, "prettier.config.*"))
            or file_contains(os.path.join(d, "package.json"), r'"prettier"\s*:')
            for d in dirs
        )
        if has_prettier_cfg:
            prettier = find_local_bin(dirs, ["node_modules/.bin/prettier"])
            if prettier:
                run_quiet([prettier, "--write", abs_path], cwd=root)
                return

    elif ext == "py":
        has_ruff_cfg = any(
            os.path.isfile(os.path.join(d, "ruff.toml"))
            or os.path.isfile(os.path.join(d, ".ruff.toml"))
            or file_contains(os.path.join(d, "pyproject.toml"), r"\[tool\.ruff")
            for d in dirs
        )
        if has_ruff_cfg:
            ruff = find_local_bin(dirs, [".venv/bin/ruff", "venv/bin/ruff"], global_name="ruff")
            if ruff:
                run_quiet([ruff, "format", abs_path], cwd=root)
                return

        has_black_cfg = any(
            file_contains(os.path.join(d, "pyproject.toml"), r"\[tool\.black")
            for d in dirs
        )
        if has_black_cfg:
            black = find_local_bin(dirs, [".venv/bin/black", "venv/bin/black"], global_name="black")
            if black:
                run_quiet([black, "-q", abs_path], cwd=root)
                return

    elif ext == "go":
        if any(os.path.isfile(os.path.join(d, "go.mod")) for d in dirs):
            gofmt = shutil.which("gofmt")
            if gofmt:
                run_quiet([gofmt, "-w", abs_path], cwd=root)

    elif ext == "rs":
        if any(os.path.isfile(os.path.join(d, "Cargo.toml")) for d in dirs):
            rustfmt = shutil.which("rustfmt")
            if rustfmt:
                run_quiet([rustfmt, abs_path], cwd=root)

def is_example_file(path: str) -> bool:
    base = os.path.basename(path.replace("\\", "/"))
    return base.endswith((".example", ".sample", ".template", ".schema"))

def is_test_file(path: str) -> bool:
    norm = path.replace("\\", "/")
    base = os.path.basename(norm)
    parts = norm.split("/")
    if any(p in {"tests", "__tests__", "test", "spec", "mocks", "fixtures"} for p in parts[:-1]):
        return True
    return base.startswith("test_") or re.search(r"\.(test|spec)\.[^.]+$", base) is not None

def get_changed_lines(abs_path: str) -> list[tuple[int, str]]:
    """Quét toàn bộ diff so với HEAD (cả staged và unstaged) nếu file đã có trong repo có HEAD."""
    file_dir = os.path.dirname(abs_path)
    in_git = subprocess.run(
        ["git", "-C", file_dir, "ls-files", "--error-unmatch", "--", abs_path],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    has_head = subprocess.run(
        ["git", "-C", file_dir, "rev-parse", "--verify", "HEAD"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if in_git.returncode == 0 and has_head.returncode == 0:
        res = subprocess.run(
            ["git", "-C", file_dir, "diff", "HEAD", "-U0", "--", abs_path],
            capture_output=True,
            text=True,
        )
        lines = []
        cur_line = 0
        for raw in res.stdout.splitlines():
            if raw.startswith("@@ "):
                m = re.search(r"\+(\d+)", raw)
                cur_line = int(m.group(1)) if m else 0
            elif raw.startswith("+") and not raw.startswith("+++"):
                lines.append((cur_line, raw[1:]))
                cur_line += 1
        return lines

    try:
        with open(abs_path, "r", encoding="utf-8", errors="ignore") as f:
            return list(enumerate(f, start=1))
    except OSError:
        return []

violations = []

for raw_path in sys.argv[1:]:
    if not raw_path or not os.path.isfile(raw_path):
        continue
    abs_path = os.path.abspath(raw_path)
    if any(p in SKIP_DIR_PARTS for p in abs_path.replace("\\", "/").split("/")):
        continue

    format_file(abs_path)

    if is_example_file(abs_path):
        continue

    skip_mock_check = is_test_file(abs_path)
    for lineno, line in get_changed_lines(abs_path):
        for pat, msg in SECRET_PATTERNS:
            if pat.search(line):
                violations.append(f"{raw_path}:{lineno}: {msg}")
        if not skip_mock_check and MOCK_IMPORT_RE.search(line):
            violations.append(f"{raw_path}:{lineno}: Production code must not import from tests/mocks or tests/fixtures")

if violations:
    print("=== after-edit rule violations ===", file=sys.stderr)
    for v in violations:
        print(f"ERROR: {v}", file=sys.stderr)
    sys.exit(2)

sys.exit(0)
PY