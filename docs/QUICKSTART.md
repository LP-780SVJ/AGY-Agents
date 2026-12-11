# AGY-Agents 极速上手指南

面向 **macOS / Linux / Windows WSL2** 开发者，基于**架构二（Antigravity 主控 + Codex 异步 Worktree）**，5 分钟完成环境自检、四阶段编排启动与后台 Worker 全生命周期验证。

## 1. 环境自检（支持任意目标仓库）

- **主控端**：**Antigravity 2.0 桌面端**与 **`agy` CLI** 均可作为主控；**Codex CLI（≥ 0.174.0）** 为异步 Worker 执行依赖。
- 在任意目标仓库根目录运行自检脚本（全局安装时将路径替换为 `<skill_dir>/scripts/check_env.sh`）：

```bash
./skills/multi-agent-lead/scripts/check_env.sh               # 默认检查当前工作目录
./skills/multi-agent-lead/scripts/check_env.sh --check-auth  # 额外校验 Codex 登录态
./skills/multi-agent-lead/scripts/check_env.sh --json        # JSON 输出（适配 CI / 脚本）
./skills/multi-agent-lead/scripts/check_env.sh --repo /path/to/repo  # 指定目标仓库
```

> **提示**：使用 Antigravity 2.0 桌面端时看到 `agy` 缺失 `WARN`，或在全新仓库看到尚未建立 `AGENTS.md` 的 `WARN`，均属正常现象，可直接继续。

## 2. 启动 `/multi-agent-lead` 四阶段编排

在 Antigravity 中打开任意代码仓库，直接发送：

```text
/multi-agent-lead <你的需求描述>
```

主控将按四阶段零侵入闭环推进（所有规划文档与日志均落在仓库外的 `../agent-runs/<repo-name>/`，不污染目标仓 `git status`）：

1. **Phase 1 盲态双方案（只读）**：Antigravity 与 Codex 并行独立阅读代码并各自落盘方案。
2. **Phase 2 对抗评判与人类硬卡点拍板**：输出共识基线、分歧矩阵、Codex 发现的盲区与待拍板清单后**强制暂停——等你明确回复后才开始写代码**。
3. **Phase 3 分层并发派工**：核心复杂任务走 Codex 隔离 Worktree，简单任务走 Antigravity 原生子代理或 `codex-lite`（默认 `gpt-6-luna`）。
4. **Phase 4 确定性验收、续写修复与顺序合入**：校验越界与验收命令；失败时通过 `--resume` 保留 Codex `thread_id` 与 KV 缓存原地定向修复（硬上限 2 轮），通过后依次合入并执行 `--cleanup`。

## 3. 后台 Worker 全生命周期常用命令

```bash
DISPATCH="./skills/multi-agent-lead/scripts/dispatch_worker.sh"

# 查看外部运行目录（默认 ../agent-runs/<repo-name>）
RUN_ROOT="$("$DISPATCH" --run-root)"

# 1) 只读冒烟派工（会真实调用 Codex 并消耗少量配额）
mkdir -p "$RUN_ROOT/plans/smoke"
printf '读取当前仓库根目录 README.md 并用 2 句话总结，不要修改任何文件。\n' > "$RUN_ROOT/plans/smoke/p.md"
"$DISPATCH" smoke-ro codex "$RUN_ROOT/plans/smoke/p.md" readonly

# 2) 查看全仓任务看板 / 单任务状态 / 日志
"$DISPATCH" --list
"$DISPATCH" --status smoke-ro
"$DISPATCH" --logs smoke-ro --tail 40

# 3) 失败或追加指令时按原 thread_id 续写（支持 --model 升级模型，默认硬锁 2 轮修复）
"$DISPATCH" --resume smoke-ro "$RUN_ROOT/plans/smoke/fix.md" --model gpt-6.2-sol

# 4) 优雅取消运行中任务（SIGTERM -> 10s -> SIGKILL）或清理 Worktree 与分支
"$DISPATCH" --cancel smoke-ro
"$DISPATCH" --cleanup <task_id> --delete-branch
```

## 4. 常用环境变量与排障速查

| 环境变量 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `AGY_AGENT_RUNS_DIR` | `../agent-runs/<repo>` | 自定义外部规划、日志与 Worktree 根目录 |
| `CODEX_MODEL` / `CODEX_LITE_MODEL` | 本机默认 / `gpt-6-luna` | 覆盖 `codex` / `codex-lite` 模型 |
| `CODEX_REASONING_EFFORT` | 未设置 | 传入 `-c model_reasoning_effort=<val>` |
| `CODEX_DISABLE_MCPS` | 空 | 逗号分隔的**已在 `~/.codex/config.toml` 定义**的 MCP 名称（切勿填未定义名称，Codex ≥ 0.177 会报 `invalid transport`） |
| `WORKER_TIMEOUT_SECONDS` | `900` | 单任务纯 Bash Watchdog 硬超时（`0` 禁用，超时返回 `timed_out` / 124） |
| `MAX_CONCURRENT_WORKERS` | `4` | 同仓库最大并发存活 Worker 数（`0` 禁用） |

- **GUI / 非登录 Shell 找不到 `agy`**：登录终端（`zsh -lc`）会加载 profile，GUI/非登录 Shell 的 `PATH` 可能未含 `agy`；Antigravity 2.0 桌面端不受影响。
- **Codex v0.174+ 审批策略**：`dispatch_worker.sh` 已显式传入 `--sandbox` 与 `-c approval_policy=never`；若鉴权失败请重新执行 `codex login`。
- **Git 配置冲突（`extensions.worktreeConfig`）**：切勿在本仓库启用该扩展（会触发 Antigravity `cascade_manager.go` 崩溃），遇到冲突请查阅完整蓝图。

## 5. 延伸阅读

- [AGENTS.md](../AGENTS.md)：仓库硬边界、验证命令与协作规范
- [multi-agent-lead Skill](../skills/multi-agent-lead/SKILL.md)：四阶段主控剧本
- [dispatch_worker.sh](../skills/multi-agent-lead/scripts/dispatch_worker.sh)：异步派工、续写与超时熔断脚本
- [完整架构蓝图：Gemini多CLI协作落地方案.md](./documents/Gemini多CLI协作落地方案.md)：架构设计、成本测算、多 CLI 扩展与排障详述
