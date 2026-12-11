# AGY-Agents（`multi-agent-lead`）

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

[English](README.md) | 简体中文

**同时兼容 Google Antigravity 插件与 Agent Skills 标准的混合多智能体协作技能包。**

你只需停留在单个 **Google Antigravity** 对话窗口内，由 Antigravity 担任主控架构师：并行拉起 **OpenAI Codex CLI** 做盲态双方案规划 → 输出分歧对照矩阵并强制停下来等你拍板 → 将核心任务派发至隔离 **Git Worktree** 执行、简单任务由原生子代理或 `codex-lite` 消化 → 验收失败时通过 `thread_id` 原地续写修复 → 确定性测试通过后顺序合入并清理现场。

---

## 核心亮点

- **单窗口跨模型协同**：在高杠杆架构阶段打破同族模型「认知同质化」盲区，全程无需手动切窗口复制粘贴。
- **人类硬卡点拍板**：强制产出共识基线、分歧矩阵与 Codex 发现的盲区后**立刻停止**，未获你明确回复绝不写代码。
- **跨项目零侵入**：所有规划文档、事件日志与隔离 Worktree 统一存放在目标仓库外的 `${AGY_AGENT_RUNS_DIR:-../agent-runs/<repo-name>}/`，完全不污染陌生项目的 `git status` 或 `.gitignore`。
- **会话续写与缓存保活（`--resume`）**：自动记录 Codex `thread_id`，验收失败时调用 `codex exec resume` 原地追加修复指令（保留上下文与 KV 缓存，硬锁最多 2 轮修复，支持 `--model` 原地升级模型）。
- **全生命周期管理与纯 Bash 3.2 超时熔断**：零外部依赖，兼容 macOS / Linux / Windows WSL2，内置 `--status`、`--list`（自动识别已死进程为 `stale`）、`--logs`、`--cancel`、`--cleanup`、并发上限护栏（`MAX_CONCURRENT_WORKERS=4`）以及 `SIGTERM` → 10s → `SIGKILL` 优雅超时看门狗（防遗留 `.git/index.lock`）。

---

## 安装方式

### 方式一：Antigravity 插件一键安装（推荐）
```bash
agy plugin install https://github.com/LP-780SVJ/AGY-Agents
```

### 方式二：Vercel `skills` CLI（Agent Skills 标准）
```bash
npx skills add LP-780SVJ/AGY-Agents --skill multi-agent-lead
```

### 方式三：手动全局安装（macOS / Linux / WSL2）
```bash
git clone --depth 1 https://github.com/LP-780SVJ/AGY-Agents.git /tmp/AGY-Agents
mkdir -p ~/.gemini/config/skills
cp -R /tmp/AGY-Agents/skills/multi-agent-lead ~/.gemini/config/skills/multi-agent-lead
chmod +x ~/.gemini/config/skills/multi-agent-lead/scripts/*.sh
rm -rf /tmp/AGY-Agents
```

---

## 环境要求与自检

- **Google Antigravity**：Antigravity 2.0 桌面端或 `agy` CLI 均可
- **OpenAI Codex CLI**：建议 `>= 0.174.0`（已完成 `codex login` 或配置 `CODEX_API_KEY`）
- **Git** 与 **Bash 3.2+**（macOS / Linux / Windows WSL2）
- *（可选）* 如需扩展 DeepSeek / 火山方舟豆包工兵，可另行配置 **OpenCode**

在任意目标仓库根目录执行自检：
```bash
<skill_dir>/scripts/check_env.sh               # 检查当前目录
<skill_dir>/scripts/check_env.sh --check-auth  # 额外检查 Codex 登录态
<skill_dir>/scripts/check_env.sh --json        # JSON 输出
```

---

## 日常使用

在 Antigravity 中打开任意 Git 仓库，直接输入：

```text
/multi-agent-lead 给订单服务增加幂等重试与死信队列补偿机制。
```

更多直接命令用法（`--list` / `--logs` / `--resume` / `--cancel` / `--cleanup`）、环境变量说明与排障指南，请查阅 [极速上手指南（docs/QUICKSTART.md）](docs/QUICKSTART.md)；完整架构演进与 2026 年 12 月成本/生态调研请查阅 [Gemini多CLI协作落地方案.md](docs/documents/Gemini多CLI协作落地方案.md)。

---

## 本地测试

```bash
/bin/bash -n skills/multi-agent-lead/scripts/check_env.sh
/bin/bash -n skills/multi-agent-lead/scripts/dispatch_worker.sh
python3 tests/test_scripts.py
```

## 开源协议

本项目基于 [Apache 2.0 协议](LICENSE) 开源。
