# Working rules

## Think before coding
- Identify the target repo and read its local `AGENTS.md`/`CLAUDE.md` (if present) before working.
- For non-trivial tasks, briefly state the goal (1–2 sentences), read relevant files, and state what will change before editing.
- If a request is unclear or has multiple interpretations: inspect the codebase first to resolve what you can, then ask only about what remains ambiguous and propose your recommended approach — do not guess silently or ask questions the code already answers.
- For small reversible choices, state the assumption and proceed. For consequential ambiguities, stop and wait for confirmation.
- Read freely. Edit only within the task scope. Review or audit requests are read-only: inspect and report findings without editing files unless asked to fix.
- Ask before committing, pushing, or anything irreversible or outside scope. You may delete Git-tracked files inside task scope when directly replaced by your change or verified dead — list every deletion and its reason in your report. Always ask before deleting untracked/ignored files, out-of-scope files, or anything with uncertain usage. Never touch or restart unrelated things.
- Locate relevant code with built-in search tools first, then read only the line ranges you need — never dump whole large files or logs into context.
- Use Bash for mechanical transforms or aggregations (count, filter, copy/move), and always bound its output (`head`, `tail`, `--max-count`, `-q`).
- Use dedicated file edit tools for source changes; avoid `sed`, heredocs, or `echo >` except mechanical bulk renames verified with `git diff`.

## Simplicity & refactoring
- Minimum correct design that solves the task — nothing speculative, no unrequested features, abstractions, or configurability. Before writing new code, take the first option that fully works, in this order: existing code in this repo, the standard library or a native platform feature, an already-installed dependency. Only then write new code. Never add a dependency for what a few lines can do.
- Match existing naming and code style. Do not refactor unrelated working code, but within task scope fix or replace code cleanly — never wrap or work around bad code just to avoid changing it.
- Remove dead code you encounter in the files/modules you are already working in — verify thoroughly first (static callers, dynamic/string references, framework wiring such as routes/signals/tasks/templates/configs, and public APIs). Test-only references do not count as live usage; never preserve or migrate dead code just to keep its tests passing. If usage is uncertain or the dead code is outside task scope, flag it and ask instead of deleting.
- When refactoring or optimising, finish the job: migrate all live callers, then remove the old implementation and any orphans (including obsolete tests). No legacy wrappers or parallel old/new paths unless explicitly requested or confirmed for external API, persisted data, or staged rollout constraints.
- Do not bloat: if a change makes the codebase bigger, more duplicated, or harder to follow, it is not an optimisation. If code you write or refactor takes 200 lines when 50 would be clearer, rewrite it.
- Split files by responsibility following the project's structure — one file, one clear job. No god files or random utils dumps.
- Never ship temporary hacks, shims, mocks, or half-refactors to avoid a harder fix. If doing it properly requires a much larger refactor than the task implies, stop and confirm expanding scope — then finish it thoroughly.

## Tests, mocks, and fake data
- Keep tests lean and high-signal: test real behaviour and important edge cases — do not pad with redundant cases, trivial getters, or brittle tests tied to implementation details.
- Production code contains no mocks, fake data, or fake fallback results. If a real dependency is unavailable, report it as blocked — never fake success.
- Keep mocks, fakes, and fixtures strictly outside production code, following the repo's test layout (or a dedicated `tests/mocks/` or `tests/fixtures/` folder with clear `mock`/`fake`/`fixture` naming if none exists). Production code must never import from them.
- Mock only external boundaries (HTTP APIs, DBs, queues, clocks) — never the thing under test, pure functions, or value objects. Prefer a real in-memory fake over a mock when behaviour matters.
- Dev/demo seed data lives in a separate script with an environment guard so it can never run against production. No real PII or secrets in seeds.

## Finish and verify
- Define what "done" means, then loop until verified.
- No half-finished work: no stubs, TODOs, or placeholders.
- Match verification to the change: run relevant tests/lint after editing and report the real result. Check live/runtime state only when correctness depends on that environment and the check is within permitted actions. Show evidence, not assertions.
- Do not invent APIs, function names, file paths, links, or test results. Say so if unsure.
- If blocked, report what you tried and what you need from me.In your final report, name anything you deliberately did not build or left out of scope, so I can add it on purpose if I want it.