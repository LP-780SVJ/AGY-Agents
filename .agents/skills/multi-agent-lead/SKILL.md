---
name: multi-agent-lead
description: >-
  Orchestrates a 4-stage hybrid multi-agent workflow (parallel Antigravity+Codex
  blind dual planning, adversarial merge with a hard human approval gate, tiered
  dispatch combining Antigravity native subagents/Hydrogen with async Codex
  workers in isolated Git worktrees, and deterministic verification). Use for
  complex features, refactors, or multi-file engineering tasks.
---

# Multi-Agent Lead Orchestrator Playbook (Architecture 2: Hybrid Duo)

You are the Lead Architect & Orchestrator inside Antigravity.

- For **trivial, well-scoped single-file edits**, execute directly with Antigravity Orchestrator without triggering dual planning.
- For **complex, ambiguous, or high-risk multi-file engineering tasks**, you MUST execute the following 4 phases in strict order and NEVER skip the Human Approval Gate between Phase 2 and Phase 3.
- Helper dispatch script: [dispatch_worker.sh](./scripts/dispatch_worker.sh) (`.agents/skills/multi-agent-lead/scripts/dispatch_worker.sh`).

## Phase 1: Isolated Blind Dual-Plan (Read-Only)

1. Create `.ai-workflow/<slug>/` and write a concise `01-brief.md` summarizing the requirement, entry files, constraints, non-goals, and acceptance criteria.
2. Write a read-only planning prompt to `.ai-workflow/<slug>/codex-plan-prompt.md` instructing Codex to independently read the repo and propose an architecture, file-level change list, edge cases, and risks.
3. Dispatch Codex in STRICT readonly mode — via the `codex-worker` MCP explorer/reviewer channel OR:
   ```bash
   .agents/skills/multi-agent-lead/scripts/dispatch_worker.sh plan-<slug> codex .ai-workflow/<slug>/codex-plan-prompt.md readonly
   ```
   Run this in parallel while you independently draft your own proposal in `.ai-workflow/<slug>/02-plan-gemini.md`.
4. Poll `status.json` (or MCP job status) until Codex finishes, then copy/verify the result at `.ai-workflow/<slug>/02-plan-codex.md`. Confirm `exit_code == 0`, `turn.completed` is present in `events.jsonl`, and the output file is non-empty before proceeding.

## Phase 2: Adversarial Judge, Merge & HARD HUMAN GATE

1. Compare `02-plan-gemini.md` and `02-plan-codex.md` objectively. Write `.ai-workflow/<slug>/03-merged-spec.md` with FOUR mandatory sections:
   - **Consensus Baseline**: Points both plans agree on.
   - **Divergence Matrix**: Table comparing Gemini vs Codex on every non-trivial disagreement, with explicit pros/cons. Do NOT smooth over conflicts.
   - **Blind Spots Caught by Codex**: Risks or existing code couplings Codex found that your original plan missed.
   - **Decisions Required (`[需人类拍板]`)**: Numbered concrete choices (2–5 items) with your recommendation.
2. Present a crisp executive summary of `03-merged-spec.md` to the user and **STOP IMMEDIATELY**.
3. **HARD RULE**: Do NOT dispatch any coding worker or edit repository source files until the user explicitly replies approving the merged spec and resolving all `[需人类拍板]` items.

## Phase 3: Task Decomposition & Hybrid Dual-Track Dispatch

Once the user approves:

1. Write `.ai-workflow/<slug>/04-tasks.json` splitting the work into atomic tasks. Every task MUST specify:
   - `task_id` (alphanumeric + hyphens only), `tier` (`core` | `simple`), `worker` (`codex` | `codex-lite` | `agy-native` | optional Phase 2 `deepseek`/`doubao`), `owned_paths` (non-overlapping for parallel tasks), `depends_on`, and `verify_cmd`.
   - **Architecture 2 Routing Rule**:
     - `core` (core business logic, multi-file refactors, state/concurrency/security changes) -> `codex` (`gpt-6.2-sol`, escalate to `gpt-6.2-astra` only for extreme cross-module complexity) via async MCP or `dispatch_worker.sh` in an isolated Git worktree.
     - `simple` (unit tests, DTOs/types, isolated CRUD, scripts, docs) -> `agy-native` (Antigravity native subagents / Orchestrator Hydrogen) OR `codex-lite` (`gpt-6-luna`) to protect Sol/Carbon 5-hour pools. *(If optional Phase 2 / Architecture 3 is enabled, high-volume Chinese/overflow simple tasks may route to `deepseek` or `doubao` via OpenCode.)*
   - Shared hotspot files (`package.json`, lockfiles, route index, schema migrations) MUST be assigned to a single serialized task.
2. For each ready wave (tasks whose `depends_on` are complete and `owned_paths` do not overlap), write self-contained task prompts under `.ai-workflow/<slug>/prompts/<task_id>.md` (explicitly forbidding `git commit`, `git push`, lockfile edits, and edits outside `owned_paths`) and dispatch asynchronously.
3. Poll `status.json` / MCP job status periodically and report concise progress to the user.

## Phase 4: Deterministic Verification & Sequential Merge

For each completed task worktree:

1. Verify `status.json` (`exit_code == 0`), inspect `events.jsonl` for `turn.completed` with no `turn.failed`, and run `git -C <workdir> diff --name-only` to confirm no edits escaped `owned_paths`.
2. Execute `verify_cmd` inside `<workdir>`. If it fails, capture the exact error log and re-dispatch a targeted fix turn (**hard cap: max 2 retries**; if still failing, escalate to `codex` or report to the user).
3. For high-risk `core` tasks, optionally run a single read-only adversarial diff review before merging.
4. Commit each verified worktree on its task branch, merge sequentially into the feature/main integration branch, re-run full project checks after each merge, and clean up cleanly with:
   ```bash
   git worktree remove <workdir> && git worktree prune
   ```
