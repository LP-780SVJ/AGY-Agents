# AGY-Agents (`multi-agent-lead`)

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

English | [简体中文](README_CN.md)

**A dual-compatible Google Antigravity Plugin & Agent Skill for hybrid multi-agent software engineering.**

Stay in a single **Google Antigravity** conversation while Antigravity acts as your Lead Architect — blindly co-planning with **OpenAI Codex CLI**, surfacing architectural divergences for your explicit approval, dispatching core changes into isolated **Git worktrees**, resuming Codex sessions in-place on test failures, and merging only after deterministic verification.

---

## Why This Skill?

- **Single Window, Cross-Model Brain**: Breaks single-model cognitive monoculture during high-leverage architecture planning without manual copy-pasting between CLIs.
- **Hard Human Approval Gate**: Antigravity writes a structured Consensus Baseline + Divergence Matrix + Blind Spots Caught by Codex, then **stops completely** until you resolve decisions.
- **Zero-Intrusion Across Any Repo**: All planning files, logs, and Git worktrees live outside your target repository under `${AGY_AGENT_RUNS_DIR:-../agent-runs/<repo-name>}/` — zero `git status` or `.gitignore` pollution.
- **Session Resume & KV Cache Preservation**: `--resume` reuses the Codex `thread_id` (`codex exec resume`) for targeted fix rounds (hard-capped at 2 retries, with optional `--model` escalation) instead of restarting from scratch.
- **Full Worker Lifecycle & Watchdog**: Pure Bash 3.2 (macOS, Linux, Windows WSL2) with zero external dependencies — built-in `--status`, `--list`, `--logs`, `--cancel`, `--cleanup`, concurrency caps (`MAX_CONCURRENT_WORKERS`), and graceful `SIGTERM` → 10s → `SIGKILL` timeout watchdogs (`WORKER_TIMEOUT_SECONDS`).

---

## Architecture (4-Stage Hybrid Duo Loop)

```mermaid
flowchart LR
    U["You (Single Antigravity Window)"] --> P1["Phase 1: Blind Dual-Plan<br/>Antigravity + Codex (read-only)"]
    P1 --> P2["Phase 2: Adversarial Merge<br/>& HARD HUMAN GATE"]
    P2 -->|"Approved"| P3A["Core Tasks: Codex<br/>Isolated Git Worktree"]
    P2 -->|"Approved"| P3B["Simple Tasks: Antigravity Native<br/>or codex-lite (gpt-6-luna)"]
    P3A --> P4["Phase 4: Verify -> --resume (max 2)<br/>Sequential Merge -> --cleanup"]
    P3B --> P4
```

---

## Installation

### Option 1: Antigravity Plugin (Recommended)
```bash
agy plugin install https://github.com/LP-780SVJ/AGY-Agents
```

### Option 2: Vercel `skills` CLI (Agent Skills Standard)
```bash
npx skills add LP-780SVJ/AGY-Agents --skill multi-agent-lead
```

### Option 3: Manual Global Install (macOS / Linux / WSL2)
```bash
git clone --depth 1 https://github.com/LP-780SVJ/AGY-Agents.git /tmp/AGY-Agents
mkdir -p ~/.gemini/config/skills
cp -R /tmp/AGY-Agents/skills/multi-agent-lead ~/.gemini/config/skills/multi-agent-lead
chmod +x ~/.gemini/config/skills/multi-agent-lead/scripts/*.sh
rm -rf /tmp/AGY-Agents
```

---

## Prerequisites

- **Google Antigravity** (Antigravity 2.0 Desktop App or `agy` CLI)
- **OpenAI Codex CLI** (`>= 0.174.0`, authenticated via `codex login` or `CODEX_API_KEY`)
- **Git** & **Bash 3.2+** (macOS, Linux, or Windows WSL2)
- *(Optional)* **OpenCode** (`opencode`) if you want to route overflow/domestic tasks to DeepSeek or Volcengine Doubao

Verify your environment inside any Git repository:
```bash
# Replace <skill_dir> with your installed path (e.g. ~/.gemini/config/skills/multi-agent-lead)
<skill_dir>/scripts/check_env.sh
<skill_dir>/scripts/check_env.sh --check-auth
<skill_dir>/scripts/check_env.sh --json
```

---

## Usage

Open any Git repository in Antigravity and invoke the skill:

```text
/multi-agent-lead Add idempotent retry and dead-letter queue handling to the order service.
```

### Direct Worker CLI Lifecycle Commands

```bash
DISPATCH="<skill_dir>/scripts/dispatch_worker.sh"

# Print external runtime directory (../agent-runs/<repo-name>)
"$DISPATCH" --run-root

# Dispatch a task (readonly or isolated write worktree)
"$DISPATCH" task-01 codex /path/to/prompt.md write
"$DISPATCH" task-02 codex-lite /path/to/prompt.md write

# Inspect live status & list all tasks (detects dead PIDs as stale)
"$DISPATCH" --list
"$DISPATCH" --list --json
"$DISPATCH" --status task-01
"$DISPATCH" --logs task-01 --tail 40

# Resume a Codex thread in-place (keeps KV cache & worktree; optional model escalation)
"$DISPATCH" --resume task-01 /path/to/fix-prompt.md --model gpt-6.2-sol

# Gracefully stop a running worker or clean up worktree & branch
"$DISPATCH" --cancel task-01
"$DISPATCH" --cleanup task-01 --delete-branch
```

---

## Configuration (Environment Variables)

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `AGY_AGENT_RUNS_DIR` | `../agent-runs/<repo>` | External root for plans, logs, and worktrees |
| `CODEX_MODEL` | *(Codex default)* | Model override for `codex` worker |
| `CODEX_LITE_MODEL` | `gpt-6-luna` | Model for `codex-lite` simple tasks |
| `CODEX_REASONING_EFFORT` | *(unset)* | Passes `-c model_reasoning_effort=<value>` |
| `CODEX_DISABLE_MCPS` | *(empty)* | Comma-separated MCP names **already defined** in `~/.codex/config.toml` to disable in parallel workers (never pass undefined names; Codex `>=0.177` errors with `invalid transport`) |
| `WORKER_TIMEOUT_SECONDS` | `900` | Pure-Bash watchdog wall-clock timeout (`0` disables; exits `124` / `timed_out`) |
| `MAX_CONCURRENT_WORKERS` | `4` | Max live concurrent workers per repo (`0` disables; exits `4`) |
| `WORKER_MAX_RETRIES` | `2` | Hard retry cap for `--resume` (bypass manually with `--force`) |
| `DEEPSEEK_MODEL` / `DOUBAO_MODEL` | `deepseek/deepseek-v4-flash` / `volcengine/doubao-seed-code` | Optional OpenCode extension worker models |

---

## Repository Structure

```text
AGY-Agents/
├── plugin.json                               # Antigravity plugin manifest
├── LICENSE                                   # Apache 2.0
├── README.md / README_CN.md                  # Bilingual documentation
├── .agents/skills.json                       # Local workspace skill discovery
├── skills/multi-agent-lead/
│   ├── SKILL.md                              # 4-stage orchestrator playbook
│   └── scripts/
│       ├── check_env.sh                      # Zero-dep environment self-check
│       └── dispatch_worker.sh                # Async worktree dispatcher, resume & watchdog
├── tests/test_scripts.py                     # Automated local stub test suite (Bash 3.2 + Linux)
└── docs/
    ├── QUICKSTART.md                         # Concise Chinese quickstart
    └── documents/Gemini多CLI协作落地方案.md   # Deep architecture & cost analysis blueprint (CN)
```

## Development & Testing

```bash
/bin/bash -n skills/multi-agent-lead/scripts/check_env.sh
/bin/bash -n skills/multi-agent-lead/scripts/dispatch_worker.sh
python3 tests/test_scripts.py
```

## License

Licensed under the [Apache 2.0 License](LICENSE).
