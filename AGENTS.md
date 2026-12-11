# Project Rules (AGENTS.md)

## Overview

- Multi-agent workspace orchestrated by Antigravity (`agy` / App 2.0) under Architecture 2 (Hybrid Duo: Antigravity native subagents/Hydrogen + OpenAI Codex async workers).
- Blueprint & design reference: `docs/documents/Gemini多CLI协作落地方案.md` (read on demand).

## Verification Commands

- Git & Worktree Check: `git status --short && git worktree list`
- Script Syntax Check: `bash -n .agents/skills/multi-agent-lead/scripts/dispatch_worker.sh`
- Project Build / Test: *(Add your stack's exact lint / typecheck / unit test commands here once application code is added, e.g., `pnpm run lint && pnpm run typecheck && pnpm test`)*

## Hard Boundaries

- NEVER read, print, or commit `.env*`, API keys, or credential files.
- NEVER modify lockfiles (`pnpm-lock.yaml`, `package-lock.json`, `uv.lock`, etc.) inside a parallel worker worktree.
- NEVER run `git push`, `git reset --hard`, or `rm -rf` on parent directories or worktrees (always use `git worktree remove` + `git worktree prune`).
- NEVER upgrade `.git/config` repository format or enable `extensions.worktreeConfig` (causes Antigravity `cascade_manager.go` crashes).
- Worker agents MUST ONLY edit files explicitly listed in their task prompt's `owned_paths`, and MUST NOT run `git commit` unless explicitly instructed.
- Cap automated verify-fix retries at **2 rounds** per task; escalate to Codex (`gpt-6.2-sol`/`astra`) or report to the user if still failing.

## Workflow Pointers

- Active multi-agent plans, divergence specs, and task manifests live in `.ai-workflow/` (gitignored).
- Worker logs and isolated worktrees MUST stay outside the repository under `../agent-runs/`.
- Orchestration playbook: `.agents/skills/multi-agent-lead/SKILL.md`.
