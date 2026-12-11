# AGY-Agent 极速上手指南

面向已拉取本仓库的 **macOS / Linux** 开发者，基于**架构二（Antigravity 主控 + Codex 异步 Worktree）**，5 分钟完成环境自检、四阶段编排启动与只读通道冒烟测试。

## 1. 打开仓库并运行环境自检

- **主控端**：**Antigravity 2.0 桌面端**与 **`agy` CLI** 均可作为主控入口；**Codex CLI（≥ 0.174.0）** 为异步 Worker 执行依赖。
- 在仓库根目录执行以下自检命令（如尚未登录 Codex，可按需运行 `codex login`）：

```bash
./scripts/check_env.sh               # 基础环境与依赖检查
./scripts/check_env.sh --check-auth  # 额外校验 Codex 登录态（按需先执行 codex login）
./scripts/check_env.sh --json        # 以 JSON 输出自检结果，便于脚本解析
```

> **提示**：使用 **Antigravity 2.0 桌面端**时，若自检报告 `agy` 缺失的 `WARN` 属于正常现象，直接继续下一步即可。

## 2. 启动 `/multi-agent-lead` 四阶段编排

在 Antigravity 中打开本仓库，直接发送：

```text
/multi-agent-lead <你的需求描述>
```

主控将严格按以下四阶段闭环推进：

1. **Phase 1 盲态双方案（只读）**：Antigravity 与 Codex 并行独立阅读代码并各自产出方案，互不干扰。
2. **Phase 2 对抗评判与人类硬卡点拍板**：汇总共识、分歧矩阵与盲点，列出 `[需人类拍板]` 事项并**立即暂停——只有等你明确回复确认后，主控才会开始写代码**。
3. **Phase 3 按 `owned_paths` 分层派工**：拆分为路径互不重叠的原子任务；核心复杂变更走 Codex 隔离 Worktree，简单任务走原生子代理或 `gpt-6-luna`。
4. **Phase 4 确定性验收与顺序合入**：逐一校验改动边界与验收命令，通过后依次提交、顺序合入并清理 Worktree。

## 3. 跑一次只读冒烟测试（验证 Codex 异步通道）

在仓库根目录准备一个只读测试提示词，并触发一次异步派工：

```bash
mkdir -p .ai-workflow/quickstart
printf '读取根目录 AGENTS.md 并报告行数，不要修改任何文件\n' > .ai-workflow/quickstart/prompt.md
git status --short
.agents/skills/multi-agent-lead/scripts/dispatch_worker.sh quickstart-ro codex .ai-workflow/quickstart/prompt.md readonly
```

- **配额与日志说明**：本步骤会真实调用 Codex 模型并消耗少量配额；所有产物落在仓库外的 `../agent-runs/logs/<task_id>/`（本次为 `../agent-runs/logs/quickstart-ro/`）。
- **4 项成功判定标准**（待 `status.json` 中 `status` 变为 `completed` 后检查）：
  1. `status.json` 中 `exit_code == 0`；
  2. `events.jsonl` 包含 `turn.completed`，且无 `turn.failed`；
  3. `result.md` 非空且返回了 `AGENTS.md` 行数；
  4. 派工前后执行 `git status --short` 输出完全无变化。

```bash
cat ../agent-runs/logs/quickstart-ro/status.json
cat ../agent-runs/logs/quickstart-ro/result.md
git status --short
```

## 4. 高频排障速查

- **GUI / 非登录 Shell 找不到 `agy`**：登录终端（如 `zsh -lc`）会加载 profile，而 GUI 应用或非登录 Shell 的 `PATH` 可能未包含 `agy` 所在目录；使用 Antigravity 2.0 桌面端不受此影响，CLI 场景可在 `~/.zshenv` 或系统路径中补齐。
- **Codex 登录与 v0.174+ 审批策略**：自 Codex v0.174.0 起，`codex exec` 恢复尊重配置中的 `approval_policy`；本仓库 `dispatch_worker.sh` 已显式传入 `--sandbox` 与 `-c approval_policy=never`，若仍报鉴权失败请重新执行 `codex login`。
- **`invalid transport` 报错**：通过 `CODEX_DISABLE_MCPS` 屏蔽并行 Worker 的 MCP 时，只能填写 `~/.codex/config.toml` 中**已存在**的 MCP 名称，切勿传入未定义名称（Codex ≥ 0.177 会直接报错退出）。
- **Git 配置冲突（`extensions.worktreeConfig`）**：切勿在本仓库启用 `extensions.worktreeConfig`（会触发 Antigravity `cascade_manager.go` 崩溃）；如已存在配置冲突，请参阅下方完整架构蓝图按规程处理，本文不提供就地降级命令。
- **提交后仍在后台运行**：`dispatch_worker.sh` 为异步设计，命令立即返回包含 `status_file` 的 JSON，轮询该 `status.json` 即可获知完成状态。

## 5. 延伸阅读

- [AGENTS.md](../AGENTS.md)：仓库硬边界、验证命令与工作流约定
- [multi-agent-lead Skill](../.agents/skills/multi-agent-lead/SKILL.md)：四阶段编排完整执行手册
- [dispatch_worker.sh](../.agents/skills/multi-agent-lead/scripts/dispatch_worker.sh)：异步 Worker 派工与日志状态脚本
- [完整架构蓝图：Gemini多CLI协作落地方案.md](./documents/Gemini多CLI协作落地方案.md)：架构设计、安装配置、MCP 调优与排障详述
