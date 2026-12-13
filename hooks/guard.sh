#!/usr/bin/env bash
set -euo pipefail

python3 - "$@" <<'PY'
import argparse
import os
import re
import shlex
import sys

ALLOWED_ENV_NAMES = {
    ".env.example",
    ".env.sample",
    ".env.template",
    ".env.schema",
}
SENSITIVE_EXACT = {".env", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"}
SENSITIVE_EXTS = (".pem", ".key", ".p12", ".pfx")

DANGEROUS_RM_TARGETS = {
    ".", "./", "/", "/*", "~", "~/", "$HOME", "$HOME/", "${HOME}", "${HOME}/",
    "..", "../", "*", "./*",
}
PROTECTED_BRANCHES = {"main", "master", "refs/heads/main", "refs/heads/master"}
PROTECTED_REFSPEC_SUFFIXES = (":main", ":master", ":refs/heads/main", ":refs/heads/master")

FILE_ACCESS_VERBS = {
    "cat", "less", "more", "head", "tail", "bat", "nl", "od", "xxd", "strings",
    "grep", "egrep", "fgrep", "rg", "awk", "sed", "perl", "python", "python3",
    "node", "ruby", "tee", "cp", "mv", "rm", "dd", "truncate", "chmod", "chown",
    "source", ".", "vim", "vi", "nano", "base64", "curl", "wget", "scp", "rsync",
}

def is_sensitive_path(raw: str) -> bool:
    if not raw:
        return False
    cleaned = raw.strip("\"'`()[]{}<>;,&|")
    if not cleaned:
        return False
    base = os.path.basename(cleaned.rstrip("/"))
    if not base or base in ALLOWED_ENV_NAMES:
        return False
    return base in SENSITIVE_EXACT or base.startswith(".env.") or base.endswith(SENSITIVE_EXTS)

def main() -> None:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--tool", default="")
    parser.add_argument("--command", default="")
    parser.add_argument("--path", default="")
    args, _ = parser.parse_known_args()

    tool = args.tool.strip().lower()
    cmd = args.command.strip()
    path = args.path.strip()

    def block(msg: str) -> None:
        print(f"BLOCKED ({tool or 'hook'}): {msg}", file=sys.stderr)
        sys.exit(2)

    def ask(msg: str) -> None:
        print(f"CONFIRM ({tool or 'hook'}): {msg}", file=sys.stderr)
        sys.exit(3)

    if tool in {"read", "write", "edit"}:
        if is_sensitive_path(path):
            block(f"Không được {tool} file nhạy cảm '{path}'. Dùng .env.example hoặc nhờ người dùng tự thao tác.")
        sys.exit(0)

    if tool == "bash" and cmd:
        try:
            lexer = shlex.shlex(cmd, posix=True, punctuation_chars=True)
            lexer.whitespace_split = False
            raw_tokens = list(lexer)
        except ValueError:
            raw_tokens = cmd.split()

        segments, cur = [], []
        for tok in raw_tokens:
            if tok in {";", "&&", "||", "|", "&", "\n"}:
                if cur:
                    segments.append(cur)
                    cur = []
            else:
                cur.append(tok)
        if cur:
            segments.append(cur)

        ask_reason = None

        for seg in segments:
            for idx, tok in enumerate(seg):
                if tok in {">", ">>", "<", ">|"} and idx + 1 < len(seg):
                    if is_sensitive_path(seg[idx + 1]):
                        block(f"Không được đọc/ghi chuyển hướng với file nhạy cảm '{seg[idx + 1]}'.")
                m_redir = re.match(r"^(?:[012]?>>?|<)(.+)$", tok)
                if m_redir and is_sensitive_path(m_redir.group(1)):
                    block(f"Không được đọc/ghi chuyển hướng với file nhạy cảm '{m_redir.group(1)}'.")

            i = 0
            while i < len(seg) and (
                re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[i])
                or seg[i] in {"sudo", "env", "command"}
            ):
                i += 1
            if i >= len(seg):
                continue

            verb = os.path.basename(seg[i])
            rest = seg[i + 1 :]

            if verb in FILE_ACCESS_VERBS:
                for arg in rest:
                    candidate = arg.split("=", 1)[1] if (arg.startswith("-") and "=" in arg) else arg
                    if is_sensitive_path(candidate):
                        block(f"Không được đọc/ghi file nhạy cảm '{candidate}' qua Bash ({verb}).")

            if verb == "rm":
                has_r = has_f = end_opts = False
                targets = []
                for arg in rest:
                    if not end_opts and arg == "--":
                        end_opts = True
                    elif not end_opts and arg.startswith("--"):
                        if arg == "--recursive":
                            has_r = True
                        elif arg == "--force":
                            has_f = True
                    elif not end_opts and arg.startswith("-") and len(arg) > 1:
                        if "r" in arg or "R" in arg:
                            has_r = True
                        if "f" in arg:
                            has_f = True
                    else:
                        targets.append(arg)
                if has_r and has_f:
                    for t in targets:
                        if t in DANGEROUS_RM_TARGETS or t.startswith(("~/*", "$HOME/*", "${HOME}/*")):
                            block(f"Cấm 'rm -rf' vào đường dẫn nguy hiểm '{t}'. Chỉ định thư mục con cụ thể.")

            if verb == "git" and rest:
                j = 0
                while j < len(rest) and rest[j].startswith("-"):
                    j += 2 if rest[j] in {"-C", "-c", "--git-dir", "--work-tree"} else 1
                if j < len(rest):
                    sub = rest[j]
                    sub_args = rest[j + 1 :]

                    if sub == "reset" and "--hard" in sub_args:
                        block("Cấm 'git reset --hard'. Nếu thật sự cần, báo người dùng tự chạy.")

                    if sub == "clean":
                        has_f = any(
                            a == "--force" or (a.startswith("-") and not a.startswith("--") and "f" in a)
                            for a in sub_args
                        )
                        has_d = any(
                            a.startswith("-") and not a.startswith("--") and "d" in a
                            for a in sub_args
                        )
                        if has_f and has_d:
                            block("Cấm 'git clean -fd' vì xoá vĩnh viễn file chưa track.")

                    if sub == "push":
                        non_flags = [a for a in sub_args if not a.startswith("-")]
                        has_force_flag = any(
                            a in {"-f", "--force", "--force-with-lease"}
                            or a.startswith("--force-with-lease=")
                            or (a.startswith("-") and not a.startswith("--") and "f" in a)
                            for a in sub_args
                        )
                        targets_protected = any(
                            a.lstrip("+") in PROTECTED_BRANCHES
                            or a.endswith(PROTECTED_REFSPEC_SUFFIXES)
                            for a in non_flags
                        )
                        has_plus_force_protected = any(
                            a.startswith("+")
                            and (
                                a[1:] in PROTECTED_BRANCHES
                                or a.endswith(PROTECTED_REFSPEC_SUFFIXES)
                            )
                            for a in non_flags
                        )
                        if (has_force_flag and targets_protected) or has_plus_force_protected:
                            block("Cấm force-push trực tiếp lên main/master.")
                        ask_reason = ask_reason or "Cần xác nhận trước khi chạy 'git push'."

                    if sub in {"commit", "tag"}:
                        ask_reason = ask_reason or f"Cần xác nhận trước khi chạy 'git {sub}'."

            if verb == "gh" and len(rest) >= 2 and rest[0] == "pr" and rest[1] in {"create", "merge"}:
                ask_reason = ask_reason or f"Cần xác nhận trước khi chạy 'gh pr {rest[1]}'."

        if ask_reason:
            ask(ask_reason)

    sys.exit(0)

if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        print(f"BLOCKED (guard internal error): {exc}", file=sys.stderr)
        sys.exit(2)
PY