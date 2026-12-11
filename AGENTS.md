# Project Rules (AGENTS.md)

## Overview

- Dual-compatible Antigravity Plugin + Agent Skills repository (`LP-780SVJ/AGY-Agents`) implementing Architecture 2 (Hybrid Duo: Antigravity native subagents + OpenAI Codex async workers in isolated Git worktrees).
- Blueprint & design reference: `docs/documents/Gemini多CLI协作落地方案.md` (read on demand).

## Verification Commands

- Git & Worktree Check: `git status --short && git worktree list`
- Script Syntax Check: `/bin/bash -n skills/multi-agent-lead/scripts/dispatch_worker.sh && /bin/bash -n skills/multi-agent-lead/scripts/check_env.sh`
- Automated Test Suite: `python3 tests/test_scripts.py`
- Environment Self-Check: `./skills/multi-agent-lead/scripts/check_env.sh`

## Hard Boundaries

- NEVER read, print, or commit `.env*`, API keys, or credential files.
- NEVER modify lockfiles (`pnpm-lock.yaml`, `package-lock.json`, `uv.lock`, etc.) inside a parallel worker worktree.
- NEVER run `git push`, `git reset --hard`, or `rm -rf` on parent directories or worktrees (always use `dispatch_worker.sh --cleanup` or `git worktree remove` + `git worktree prune`).
- NEVER upgrade `.git/config` repository format or enable `extensions.worktreeConfig` (causes Antigravity `cascade_manager.go` crashes).
- Worker agents MUST ONLY edit files explicitly listed in their task prompt's `owned_paths`, and MUST NOT run `git commit` unless explicitly instructed.
- Cap automated verify-fix retries at **2 rounds** per task (`dispatch_worker.sh --resume` enforces this cap); escalate or report to the user if still failing.

## Workflow Pointers

- Skill source of truth: `skills/multi-agent-lead/SKILL.md` (registered locally via `.agents/skills.json` and globally via `plugin.json`).
- Runtime plans, worker logs, and isolated worktrees stay outside the repository under `${AGY_AGENT_RUNS_DIR:-../agent-runs/<repo-name>}/`.
