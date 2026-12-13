#!/usr/bin/env bash
set -euo pipefail

HUB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$HUB_DIR/skills" "$HOME/.local/bin" "$HOME/.codex/skills" "$HOME/.codex/agents" \
  "$HOME/.gemini/config" "$HOME/.gemini/config/agents" \
  "$HOME/.config/opencode/plugins" "$HOME/.config/opencode/agents"
chmod +x "$HUB_DIR/install.sh" "$HUB_DIR/hooks/"*.sh "$HUB_DIR/hooks/git/pre-commit"

# 1. Cài gitleaks vào ~/.local/bin nếu chưa có
if ! command -v gitleaks >/dev/null 2>&1; then
  arch=$([ "$(uname -m)" = "aarch64" ] && echo "arm64" || echo "x64")
  curl -fsSL "https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_${arch}.tar.gz" \
    | tar -xz -C "$HOME/.local/bin" gitleaks
  echo "[OK] Installed gitleaks -> ~/.local/bin/gitleaks"
fi

# 2. Git pre-commit toàn cục
git config --global core.hooksPath "$HUB_DIR/hooks/git"

# 3. Tải các skill ngoài vào skills/ nếu chưa có (chỉ tải khi thiếu, không ghi đè)
if [ ! -d "$HUB_DIR/skills/diagnosing-bugs" ] || [ ! -d "$HUB_DIR/skills/grill-me" ] || [ ! -d "$HUB_DIR/skills/grilling" ]; then
  rm -rf /tmp/mp-skills
  git clone --depth 1 https://github.com/mattpocock/skills /tmp/mp-skills
  for s in diagnosing-bugs grill-me grilling; do
    [ -d "$HUB_DIR/skills/$s" ] && continue
    src="$(find /tmp/mp-skills -type d -name "$s" -print -quit)"
    if [ -n "$src" ]; then
      cp -r "$src" "$HUB_DIR/skills/"
    else
      echo "[WARN] Không thấy skill '$s' trong mattpocock/skills"
    fi
  done
  rm -rf /tmp/mp-skills
  echo "[OK] Synced mattpocock skills -> $HUB_DIR/skills/"
fi

if [ ! -d "$HUB_DIR/skills/impeccable" ]; then
  rm -rf /tmp/impeccable
  git clone --depth 1 https://github.com/pbakaus/impeccable /tmp/impeccable
  cp -r /tmp/impeccable/.agents/skills/impeccable "$HUB_DIR/skills/"
  rm -rf /tmp/impeccable
  echo "[OK] Installed impeccable -> $HUB_DIR/skills/impeccable"
fi

# Hàm symlink: có sẵn file khác thì [SKIP] để tự xử lý
link_if_free() {
  local src="$1" dst="$2"
  mkdir -p "$(dirname "$dst")"
  if [ -L "$dst" ] && [ "$(readlink -f "$dst" || true)" = "$(readlink -f "$src")" ]; then
    return 0
  elif [ -d "$dst" ] && [ ! -L "$dst" ] && [ -z "$(ls -A "$dst")" ]; then
    rmdir "$dst"
  elif [ -e "$dst" ] || [ -L "$dst" ]; then
    echo "[SKIP] Đã tồn tại: $dst"
    return 0
  fi
  ln -s "$src" "$dst"
  echo "[LINK] $dst -> $src"
}

# 4. Symlink AGENTS.md & skills
link_if_free "$HUB_DIR/AGENTS.md" "$HOME/.codex/AGENTS.md"
link_if_free "$HUB_DIR/AGENTS.md" "$HOME/.gemini/GEMINI.md"
link_if_free "$HUB_DIR/AGENTS.md" "$HOME/.gemini/config/GEMINI.md"
link_if_free "$HUB_DIR/AGENTS.md" "$HOME/.config/opencode/AGENTS.md"
link_if_free "$HUB_DIR/skills" "$HOME/.agents/skills"
for d in "$HUB_DIR/skills"/*; do
  [ -d "$d" ] && link_if_free "$d" "$HOME/.codex/skills/$(basename "$d")"
done

# 5. Codex hook (~/.codex)
cat > "$HOME/.codex/agent-hub-hook.py" <<PY
#!/usr/bin/env python3
import json, os, re, subprocess, sys

GUARD = "$HUB_DIR/hooks/guard.sh"
AFTER = "$HUB_DIR/hooks/after-edit.sh"
PATCH_RE = re.compile(r"^\*\*\* (?:Update File|Add File|Delete File|Move to):\s*(.+?)\s*$", re.M)

def patch_paths(ti):
    text = ti if isinstance(ti, str) else str(ti.get("command") or ti.get("input") or ti.get("patch") or "")
    return list(dict.fromkeys(m.group(1).strip().strip('"') for m in PATCH_RE.finditer(text)))

def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, (r.stderr or r.stdout or "").strip()

try:
    phase = sys.argv[1] if len(sys.argv) > 1 else "pre"
    data = json.loads(sys.stdin.read() or "{}")
    tool, ti, cwd = str(data.get("tool_name") or ""), data.get("tool_input") or {}, str(data.get("cwd") or os.getcwd())

    if phase == "pre":
        if tool == "Bash":
            rc, msg = run([GUARD, "--tool", "bash", "--command", str(ti.get("command", "") if isinstance(ti, dict) else ti)])
            if rc != 0:
                print(msg or "Blocked", file=sys.stderr); sys.exit(2)
        elif tool == "apply_patch":
            for p in patch_paths(ti):
                rc, msg = run([GUARD, "--tool", "edit", "--path", p])
                if rc != 0:
                    print(msg or f"Blocked {p}", file=sys.stderr); sys.exit(2)
    elif phase == "post" and tool == "apply_patch":
        paths = [p if os.path.isabs(p) else os.path.join(cwd, p) for p in patch_paths(ti)]
        paths = [p for p in paths if os.path.isfile(p)]
        if paths:
            rc, msg = run([AFTER, *paths])
            if rc != 0:
                print(msg or "after-edit failed", file=sys.stderr); sys.exit(2)
except SystemExit:
    raise
except Exception as e:
    print(f"BLOCKED (hook error): {e}", file=sys.stderr); sys.exit(2)
PY
chmod +x "$HOME/.codex/agent-hub-hook.py"

cat > "$HOME/.codex/hooks.json" <<JSON
{
  "hooks": {
    "PreToolUse": [{ "matcher": "Bash|apply_patch", "hooks": [{ "type": "command", "command": "$HOME/.codex/agent-hub-hook.py pre", "timeout": 5 }] }],
    "PostToolUse": [{ "matcher": "apply_patch", "hooks": [{ "type": "command", "command": "$HOME/.codex/agent-hub-hook.py post", "timeout": 10 }] }]
  }
}
JSON

# 6. agy hook (~/.gemini/config)
cat > "$HOME/.gemini/config/agent-hub-hook.py" <<PY
#!/usr/bin/env python3
import json, os, subprocess, sys

GUARD = "$HUB_DIR/hooks/guard.sh"
AFTER = "$HUB_DIR/hooks/after-edit.sh"
BASH_T = {"run_command", "run_shell_command", "bash"}
READ_T = {"read_file", "view_file", "read"}
WRITE_T = {"write_file", "write_to_file", "write"}
EDIT_T = {"edit_file", "replace", "replace_file_content", "multi_replace_file_content", "edit"}

def emit(decision, reason=""):
    out = {"decision": decision}
    if reason: out["reason"] = reason
    print(json.dumps(out, ensure_ascii=False)); sys.exit(0)

def get_path(args):
    for k in ("Path", "TargetFile", "AbsolutePath", "file_path", "path"):
        if isinstance(args.get(k), str) and args[k].strip():
            return args[k].strip()
    return ""

def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, (r.stderr or r.stdout or "").strip()

try:
    phase = sys.argv[1] if len(sys.argv) > 1 else "pre"
    data = json.loads(sys.stdin.read() or "{}")
    tc = data.get("toolCall") or {}
    tool, args, cwd = str(tc.get("name") or ""), tc.get("args") or {}, str(data.get("cwd") or os.getcwd())

    if phase == "pre":
        if tool in BASH_T:
            rc, msg = run([GUARD, "--tool", "bash", "--command", str(args.get("CommandLine") or args.get("command") or "")])
        elif tool in READ_T:
            rc, msg = run([GUARD, "--tool", "read", "--path", get_path(args)])
        elif tool in WRITE_T:
            rc, msg = run([GUARD, "--tool", "write", "--path", get_path(args)])
        elif tool in EDIT_T:
            rc, msg = run([GUARD, "--tool", "edit", "--path", get_path(args)])
        else:
            emit("allow")
        emit("allow" if rc == 0 else ("force_ask" if rc == 3 else "deny"), msg)

    if phase == "post" and tool in (WRITE_T | EDIT_T):
        p = get_path(args)
        if p and not os.path.isabs(p): p = os.path.join(cwd, p)
        if p and os.path.isfile(p):
            rc, msg = run([AFTER, p])
            if rc != 0: emit("deny", msg)
    emit("allow")
except SystemExit:
    raise
except Exception as e:
    emit("deny", f"hook error: {e}")
PY
chmod +x "$HOME/.gemini/config/agent-hub-hook.py"

cat > "$HOME/.gemini/config/hooks.json" <<JSON
{
  "agent-hub-guard": {
    "PreToolUse": [{ "matcher": ".*", "hooks": [{ "type": "command", "command": "$HOME/.gemini/config/agent-hub-hook.py pre", "timeout": 5 }] }]
  },
  "agent-hub-after-edit": {
    "PostToolUse": [{ "matcher": ".*", "hooks": [{ "type": "command", "command": "$HOME/.gemini/config/agent-hub-hook.py post", "timeout": 10 }] }]
  }
}
JSON

# 7. OpenCode V1 plugin (~/.config/opencode/plugins)
cat > "$HOME/.config/opencode/plugins/agent-hub.ts" <<TS
import type { Plugin } from "@opencode-ai/plugin"
import { spawnSync } from "node:child_process"
import { existsSync } from "node:fs"

const GUARD = "$HUB_DIR/hooks/guard.sh"
const AFTER = "$HUB_DIR/hooks/after-edit.sh"

const getPath = (a?: Record<string, unknown>) =>
  String(a?.filePath ?? a?.path ?? a?.file_path ?? "").trim()

const patchPaths = (a?: Record<string, unknown>) =>
  [...new Set([...String(a?.patchText ?? a?.patch ?? a?.input ?? "").matchAll(/^\*\*\* (?:Update File|Add File|Delete File|Move to):\s*(.+?)\s*$/gm)].map(m => m[1].trim().replace(/^"|"$/g, "")))]

function run(script: string, args: string[]) {
  const r = spawnSync(script, args, { encoding: "utf8" })
  if (r.status !== 0) throw new Error((r.stderr || r.stdout || "Blocked by agent-hub").trim())
}

export const AgentHubPlugin: Plugin = async () => {
  const seen = new Map<string, Record<string, unknown>>()
  return {
    "tool.execute.before": async (input, output) => {
      const args = (output?.args ?? {}) as Record<string, unknown>
      if (input.callID) seen.set(input.callID, args)
      const t = input.tool.toLowerCase()
      if (t === "bash") run(GUARD, ["--tool", "bash", "--command", String(args.command ?? "")])
      else if (t === "read" || t === "write" || t === "edit" || t === "multiedit") {
        const p = getPath(args)
        if (p) run(GUARD, ["--tool", t === "multiedit" ? "edit" : t, "--path", p])
      } else if (t === "patch" || t === "apply_patch") {
        for (const p of patchPaths(args)) run(GUARD, ["--tool", "edit", "--path", p])
      }
    },
    "tool.execute.after": async (input) => {
      const args = ((input as { args?: Record<string, unknown> }).args ?? seen.get(input.callID)) as Record<string, unknown> | undefined
      if (input.callID) seen.delete(input.callID)
      const t = input.tool.toLowerCase()
      const paths = (t === "patch" || t === "apply_patch") ? patchPaths(args) : (["write", "edit", "multiedit"].includes(t) ? [getPath(args)] : [])
      const real = paths.filter(p => p && existsSync(p))
      if (real.length) run(AFTER, real)
    },
  }
}
TS

# 8. Sinh subagents từ $HUB_DIR/agents/*.md cho Codex, OpenCode và agy
python3 - "$HUB_DIR/agents" "$HOME" <<'PY'
import json, os, re, sys

src_dir, home = sys.argv[1], sys.argv[2]
if not os.path.isdir(src_dir):
    sys.exit(0)

DEFAULT_DESC = {
    "repo-explorer": "Explore codebase structure, data flow, and relevant files without editing code.",
    "verifier": "Independent verification after code changes based on the original request, rules, and diff.",
}

def parse_md(path):
    raw = open(path, encoding="utf-8").read()
    m = re.match(r"^---\s*\n(.*?)\n---\s*\n(.*)$", raw, re.S)
    meta = {}
    if m:
        for line in m.group(1).splitlines():
            if ":" in line:
                k, v = line.split(":", 1)
                meta[k.strip()] = v.strip().strip('"').strip("'")
        body = m.group(2).strip()
    else:
        body = raw.strip()
    name = meta.get("name") or os.path.splitext(os.path.basename(path))[0]
    desc = meta.get("description") or DEFAULT_DESC.get(name, "")
    return name, desc, body

def q(s):
    return json.dumps(s, ensure_ascii=False)

def toml_str(s):
    return '"""\n' + s.replace('\\', '\\\\').replace('"""', '\\"\\"\\"') + '\n"""'

for fn in sorted(os.listdir(src_dir)):
    if not fn.endswith(".md"):
        continue
    name, desc, body = parse_md(os.path.join(src_dir, fn))
    is_explorer = (name == "repo-explorer")

    # Codex: ~/.codex/agents/<name>.toml
    codex_lines = [f"name = {q(name)}", f"description = {q(desc)}"]
    if is_explorer:
        codex_lines.append('sandbox_mode = "read-only"')
    codex_lines.append(f"developer_instructions = {toml_str(body)}")
    open(os.path.join(home, ".codex/agents", f"{name}.toml"), "w", encoding="utf-8").write("\n".join(codex_lines) + "\n")

    # OpenCode: ~/.config/opencode/agents/<name>.md (V1 frontmatter, chặn edit cho cả hai)
    oc_fm = f"---\nmode: subagent\ndescription: {q(desc)}\npermission:\n  edit: deny\n---\n\n"
    open(os.path.join(home, ".config/opencode/agents", f"{name}.md"), "w", encoding="utf-8").write(oc_fm + body + "\n")

    # agy: ~/.gemini/config/agents/<name>.md
    if is_explorer:
        agy_fm = f"---\nname: {q(name)}\ndescription: {q(desc)}\nsubagent: true\ntools: [view_file, grep_search]\n---\n\n"
    else:
        agy_fm = f"---\nname: {q(name)}\ndescription: {q(desc)}\nsubagent: true\ntools: [view_file, grep_search, run_command]\ncommandExecutionPolicy: off\n---\n\n"
    open(os.path.join(home, ".gemini/config/agents", f"{name}.md"), "w", encoding="utf-8").write(agy_fm + body + "\n")
PY

echo "==> Done. Mở Codex gõ /hooks để duyệt trust nếu được hỏi."