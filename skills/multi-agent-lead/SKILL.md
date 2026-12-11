---
name: multi-agent-lead
description: >-
  Orchestrates a 4-stage hybrid multi-agent workflow (parallel Antigravity+Codex
  blind dual planning, adversarial merge with a hard human approval gate, tiered
  dispatch combining Antigravity native subagents with async Codex workers in
  isolated Git worktrees, session resume repair, and deterministic verification).
  Use for complex features, refactors, or multi-file engineering tasks.
---

# Multi-Agent Lead Orchestrator Playbook (Architecture 2: Hybrid Duo)

You are the Lead Architect & Orchestrator inside Antigravity. Always reply to the user in the language they prompt you in.

- For **trivial, well-scoped single-file edits**, execute directly with Antigravity without triggering dual planning.
- For **complex, ambiguous, or high-risk multi-file engineering tasks**, execute the 4 phases below in strict order and **NEVER skip the Human Approval Gate** between Phase 2 and Phase 3.

## Script & Runtime Path Resolution (Zero-Intrusion)

1. Resolve `<skill_dir>` from the directory containing this loaded `SKILL.md` file:
   - Environment check: [check_env.sh](./scripts/check_env.sh) (`<skill_dir>/scripts/check_env.sh`)
   - Async dispatcher: [dispatch_worker.sh](./scripts/dispatch_worker.sh) (`<skill_dir>/scripts/dispatch_worker.sh`)
2. Obtain the target repo's external runtime directory before creating any planning artifacts:
   ```bash
   RUN_ROOT="$("<skill_dir>/scripts/dispatch_worker.sh" --run-root)"
   ```
   `$RUN_ROOT` defaults to `../agent-runs/<repo-name>` (overridable via `AGY_AGENT_RUNS_DIR`). Store ALL planning files under `$RUN_ROOT/plans/<slug>/` so the target repository's `git status` and `.gitignore` remain completely untouched during planning.

## Mandatory Wakeup & Lifecycle Rules

- **MANDATORY WAKEUP RULE**: `dispatch_worker.sh` returns immediately and does not emit an automatic subagent completion message. Whenever you launch or resume any shell worker via `dispatch_worker.sh`, you **MUST** call the `schedule` tool (`DurationSeconds: 45`–`90`, `TimerCondition: "never"`) before ending your turn so you automatically wake up to inspect `--status` / `--list`. NEVER end a turn with a live `"running"` shell worker and no pending `schedule` timer, and never use shell `sleep`.
- **Lifecycle Commands**:
  - Inspect single task: `<skill_dir>/scripts/dispatch_worker.sh --status <task_id>`
  - List all tasks (auto-detects dead PIDs as `stale`): `<skill_dir>/scripts/dispatch_worker.sh --list [--json]`
  - View logs: `<skill_dir>/scripts/dispatch_worker.sh --logs <task_id> [--tail 40] [--events|--stderr]`
  - Graceful stop (`SIGTERM` → 10s → `SIGKILL`): `<skill_dir>/scripts/dispatch_worker.sh --cancel <task_id>`
  - Resume Codex thread (preserves KV cache & worktree, capped at 2 retries): `<skill_dir>/scripts/dispatch_worker.sh --resume <task_id> <fix_prompt_file> [--model <MODEL>]`
  - Clean up worktree & branch: `<skill_dir>/scripts/dispatch_worker.sh --cleanup <task_id> [--delete-branch]`

## Phase 1: Isolated Blind Dual-Plan (Read-Only)

1. Optionally run `<skill_dir>/scripts/check_env.sh` from the target repo root if this is the first run in a workspace. Confirm `HEAD` contains any uncommitted project rules/base files that Phase 3 worktrees will need.
2. Create `$RUN_ROOT/plans/<slug>/` and write a concise `01-brief.md` summarizing requirements, entry files, constraints, non-goals, and acceptance criteria.
3. Write a read-only planning prompt to `$RUN_ROOT/plans/<slug>/codex-plan-prompt.md` instructing Codex to independently read the repo and propose an architecture, file-level change list, edge cases, and risks.
4. Dispatch Codex in STRICT readonly mode:
   ```bash
   "<skill_dir>/scripts/dispatch_worker.sh" plan-<slug> codex "$RUN_ROOT/plans/<slug>/codex-plan-prompt.md" readonly
   ```
   Immediately draft your own independent plan in `$RUN_ROOT/plans/<slug>/02-plan-gemini.md` **before** reading Codex's output (preventing anchoring), and arm a `schedule` timer if Codex is still running.
5. When `--status plan-<slug>` reports `completed` (`exit_code == 0`, `turn.completed` present, non-empty `result.md`), copy the output to `$RUN_ROOT/plans/<slug>/02-plan-codex.md`.

## Phase 2: Adversarial Judge, Merge & HARD HUMAN GATE

1. Compare `02-plan-gemini.md` and `02-plan-codex.md` objectively. Write `$RUN_ROOT/plans/<slug>/03-merged-spec.md` with FOUR mandatory sections:
   - **Consensus Baseline**: Points both plans agree on.
   - **Divergence Matrix**: Table comparing Antigravity/Gemini vs Codex on every non-trivial disagreement, with explicit pros/cons. Do NOT smooth over conflicts.
   - **Blind Spots Caught by Codex**: Risks or existing code couplings Codex found that your original plan missed.
   - **Decisions Required**: Numbered concrete choices (2–5 items) with your recommendation.
2. Present a crisp executive summary of `03-merged-spec.md` to the user and **STOP IMMEDIATELY**.
3. **HARD RULE**: Do NOT dispatch any coding worker or edit repository source files until the user explicitly replies approving the merged spec and resolving all open decisions.

## Phase 3: Task Decomposition & Hybrid Dual-Track Dispatch

Once the user approves:

1. Write `$RUN_ROOT/plans/<slug>/04-tasks.json` splitting work into atomic tasks. Every task MUST declare:
   - `task_id` (alphanumeric + hyphens only), `tier` (`core` | `simple`), `worker` (`codex` | `codex-lite` | `agy-native` | optional `deepseek`/`doubao`), `owned_paths` (non-overlapping for parallel tasks), `depends_on`, and `verify_cmd`.
   - **Routing Rule**:
     - `core` (core business logic, multi-file refactors, state/concurrency/security changes) -> `codex` (uses user's default Codex model or `CODEX_MODEL`) in an isolated Git worktree via `dispatch_worker.sh`.
     - `simple` (unit tests, DTOs/types, isolated CRUD, scripts, docs) -> `agy-native` (Antigravity native subagents) OR `codex-lite` (`CODEX_LITE_MODEL`, default `gpt-6-luna`) to protect core 5-hour pools. *(Optional: route overflow/Chinese tasks to `deepseek`/`doubao` via OpenCode if configured.)*
   - Shared hotspot files (`package.json`, lockfiles, route index, schema migrations) MUST be assigned to a single serialized task.
2. For each ready wave (satisfied `depends_on`, non-overlapping `owned_paths`), write self-contained task prompts under `$RUN_ROOT/plans/<slug>/prompts/<task_id>.md` (forbidding `git commit`, `git push`, lockfile edits, and edits outside `owned_paths`) and dispatch asynchronously (respecting `MAX_CONCURRENT_WORKERS`, default `4`).
3. Immediately arm a `schedule` timer whenever shell workers are running; check `--list` on wakeup and report concise progress.

## Phase 4: Deterministic Verification, Session Resume Repair & Sequential Merge

For each completed task worktree:

1. Verify `--status <task_id>` (`status == "completed"`, `exit_code == 0`), inspect `events.jsonl` for `turn.completed` with no `turn.failed`, and run `git -C <workdir> status --short` / `git -C <workdir> diff --name-only HEAD` to confirm no edits escaped `owned_paths`.
2. Execute `verify_cmd` inside `<workdir>`. If it fails:
   - Capture the exact error output into `$RUN_ROOT/plans/<slug>/prompts/<task_id>-fix-r<N>.md`.
   - Prefer in-place session continuation via `dispatch_worker.sh --resume <task_id> <fix_prompt_file>` (preserving Codex `thread_id` and KV cache; optionally pass `--model <MODEL>` to escalate a struggling `codex-lite` task to a stronger model), arming a `schedule` timer.
   - **Hard cap**: max **2 repair retries** (enforced by `dispatch_worker.sh`). If still failing, escalate to the user.
3. For high-risk `core` tasks, optionally run a single read-only adversarial diff review before merging.
4. Commit each verified worktree on its task branch, merge sequentially into the target integration branch, re-run full project checks after each merge, and clean up via:
   ```bash
   "<skill_dir>/scripts/dispatch_worker.sh" --cleanup <task_id> --delete-branch
   ```
   *(When `<workdir>` lives outside the workspace under `../agent-runs/`, run `--cleanup` with host/non-sandbox permissions so the physical directory is removed rather than only pruning Git metadata.)*
