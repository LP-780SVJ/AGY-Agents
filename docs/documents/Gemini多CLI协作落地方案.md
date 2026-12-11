# Gemini（Antigravity）主控的多 Agent 协作落地架构与实战蓝图（2026 年 12 月核验修订版）

> **版本修订说明（2026-12-11）**：本版基于 **2026 年 10–12 月**最新核验结果，将主推方案正式收敛为 **「架构二：Antigravity 原生执行 + Codex 对抗规划/核心编码（混合双雄主力版）」**，同步吸收了 Antigravity 原生 `/swarm` / Orchestrator / BYOK、2026 年 12 月 1 日 Antigravity ToS 第 6 条更新、Codex CLI v0.174.0（12 月 4 日）审批策略反转、Gemini 4 Carbon 12 月 1 日涨价与 OpenCode v2.4 变更，并将 DeepSeek/豆包层调整为按需开启的可选 Phase 2 弹性扩展。

你设想的「**单窗口只与 Gemini（Antigravity）对话，并行拉起 Codex 出双方案、合并评判并交由你敲定，再拆解任务分层派发执行**」的工作流，在 2026 年底的工程生态下**已非常成熟，且随着 Antigravity 在 11–12 月上线原生 `/swarm` 与 Orchestrator，底层胶水代码可大幅瘦身**[1]。要让这套流程从「能跑通」进化到「日常稳定运行、不假死、不覆盖代码、不爆配额」，核心是在架构中补齐**异步作业句柄、Git Worktree 写隔离、分歧显性化评审与确定性验收门禁**四个组件，并避开 2026 年下半年（尤其是 10–12 月）发生的四项底层关键变更[3]。

截至 2026 年 12 月，全网许多早期多 Agent 教程已经失效，部署前必须先对齐四项核验后的变化：第一，Google 已于 2026 年 6 月 18 日停服旧版开源 Gemini CLI 的个人免费与 Google One 通道，主控终端全面转向 Go 重写的 **Antigravity CLI（`agy`）**，并在 11–12 月上线了 **Orchestrator（Carbon/Neon + Hydrogen）**、原生 **`/swarm` 蜂群**、云端 Remote Agents 与个人 **BYOK Gemini API Key**（旧版 `gemini` 命令保留给企业 Gemini Code Assist 与付费 API/Vertex AI）[8]；第二，OpenAI 已于 2026 年 9 月 5 日移除原生 `codex mcp-server` 并在 v0.172+ 废止 `--full-auto`，而 **2026 年 12 月 4 日发布的 Codex CLI v0.174.0 又反转了 v0.172 强制 `approval_policy=never` 的行为**——如今调度 Codex 的合规方式是显式声明沙箱与审批策略的 `codex exec --sandbox workspace-write -c approval_policy=never`（`codex app-server` 仍为实验性）[4]；第三，Google 于 **2026 年 12 月 1 日更新 Antigravity ToS 第 6 条**，将违规封禁与 Google 主账号（Gmail/Drive/Photos）解耦，明确允许 `agy -p` 与 `agy acp` 编排调用，仅严禁提取/反代 OAuth 令牌[28]；第四，字节系编程 CLI 仍存在分化——商业版 TRAE CLI 截至 2026 年 12 月仍仅限企业账号登录，个人可用通道是 `@bytedance/doubao-cli` 或通过 **火山方舟 Coding Plan** 接入 OpenCode[16]。

综合 2026 年 10–12 月同类实践审计与 12 月最新定价测算，本文以 **「架构二：Antigravity 原生 + Codex 混合双雄主力版（30 分钟落地，综合首选）」** 为默认实施蓝图：由 Antigravity（`agy`）主控规划并利用原生 Orchestrator（Hydrogen）/ 子代理或 Codex 轻量模型 `gpt-6-luna`（API 单价较 Sol 降幅约 95%、较 Hydrogen 便宜 15×）消化简单与常规并行任务，通过单一本地异步桥接把架构盲审与核心编码交给 Codex `gpt-6.2-sol`/`astra`，以 **$39.99/月** 起步同时打破同族模型审查盲区并免疫单厂算力池锁死[1]。此外，若追求零运维且接受同族模型，可退化为**架构一（纯 Antigravity 原生 `/swarm` + Orchestrator，重度需 Ultra 档）**；若白天高频撞 5 小时限流或存在大量国内低延迟中文任务，再按本文 Phase 2 扩展为**架构三（全栈弹性版：额外挂载 OpenCode v2.4+ 对接火山方舟 Coding Plan / OpenCode Go）**[22]。

## 一、2026 年底四大 CLI 底座现状与避坑前置审计

在编排多 Agent 之前，先摸清每个底层 CLI 在 2026 年 12 月的真实版本接口与无头（Headless）运行边界至关重要。多 Agent 协作最常见的故障并非模型推理失误，而是主控 Agent 拼出了已废弃的参数，或者调用了一个在非交互模式下无限等待人工确认的进程[15]。

| **目标角色** | **推荐 CLI 与版本基准** | **适用账号 / 计费模式** | **标准非交互（Headless）调用接口** | **2026 年底关键变更与落地避坑点** |
| --- | --- | --- | --- | --- |
| **主控编排与原生并行层**（个人/Pro/Ultra，架构二主力） | **Antigravity CLI** (`agy`, v1.5.x) / App 2.0 (v2.39+)[11] | 免费预览 / Google AI Pro ($19.99/月) / Ultra 5x ($99.99/月) & 20x ($199.99/月) / 个人 BYOK[29] | `agy -p "..." --output-format json\|stream-json`；支持 `agy acp`（含多模态）、`/swarm`、`agy usage --json`[11] | 闭源 Go 单文件；11–12 月新增 Orchestrator、原生 `/swarm`（`branch`/`share` Worktree + `Alt+S` 看板）、云端 Remote `/swarm` 与个人 BYOK（v2.38+，无自动降级且不支持 Workspace 账号）；MCP 配置位于 `~/.gemini/config/mcp_config.json`（权限强制 `0600`）；**避坑**：存在 AG-859 共享周池锁死、45 分钟静默重试卡死及与 Claude Code `extensions.worktreeConfig` 冲突（`cascade_manager.go` 崩溃）[11] |
| **主控编排层**（企业/纯 API） | **Gemini CLI** (`gemini`, v0.72.0)[10] | Gemini Code Assist Standard/Enterprise 或付费 Gemini API / Vertex AI[9] | `gemini -p "..." --output-format json\|stream-json --approval-mode auto_edit`[33] | Apache-2.0 开源；个人免费通道已于 2026-06-18 关停；企业 Workspace 账号在 Antigravity 仍有权益映射摩擦时可先用此方案；新建 Git Worktree 中运行无头模式会触发 `FatalUntrustedWorkspaceError`，需传 `--skip-trust` 或环境变量[8] |
| **盲审与重度编码主力**（架构二核心） | **OpenAI Codex CLI** (`codex`, v0.174.0+)[7] | ChatGPT Plus ($20/月) / Pro ($100/$200/$500/月) 或 `CODEX_API_KEY`[21] | 只读：`codex exec --sandbox read-only -c approval_policy=never --json -o out.md -`<br>改代码：`codex exec --sandbox workspace-write -c approval_policy=never --json -o out.md -`[14] | **2026-09-05 已移除** `codex mcp-server`；`--full-auto` 与 `exec -a` 已报错移除；**2026-12-04 发布的 v0.174.0 已反转 v0.172 强制 `approval_policy=never` 行为**，现恢复尊重配置并在 `stderr` 告警，自动化务必显式声明沙箱与审批策略；支持 `codex --cloud`、`--worktree` 与 `exec resume`；警惕 v0.172–0.174 `--output-schema` + `--json` 假成功空 JSON 缺陷[4] |
| **轻量工兵（DeepSeek 官方，可选 Phase 2）** | **DeepSeek Harness** (`dsh`, v0.2.x-rc)[41] | MIT 开源免费，仅付 DeepSeek API Token 费（或接任意 OpenAI 兼容端点）[41] | `dsh --profile headless --json "task"`（支持 stdin 管道与 `--session-id`）[25] | 基于 Cordis 插件框架，主打高前缀缓存命中；强依赖 Node.js ≥ 24.9.0 且处开发者预览期；无终端 TUI；`headless` profile 默认不读 GUI 凭据库，需通过环境变量或 `.env` 提供 `DEEPSEEK_API_KEY`[25] |
| **轻量工兵（多模型统一壳，可选 Phase 2 推荐）** | **OpenCode** (`opencode`, v2.4.x)[45] | MIT 开源免费，直连 DeepSeek API、火山方舟或 OpenCode Go ($10/月)[45] | `opencode run --model <provider>/<model> --format json`（stdin 传 Prompt；v2 支持 `-w` worktree）[23] | 社区成熟度高，一套配置同时驱动 **DeepSeek V4.1 Flash** 与 **火山方舟豆包**；**v2.4 避坑**：`experimental_image_generate` 更名为 `generate_image` 且历史 always-allow 审批**不自动迁移**（无头易卡住）；带 `@latest`/semver/分支的插件每 24 小时自动检查更新，建议锁死精确版本；旧名 `deepseek-chat` 已于 2026-07 停用[45] |
| **轻量工兵（豆包官方 CLI）** | **豆包 CLI** (@bytedance/doubao-cli)[17] | 字节官方账号与积分体系，扫码登录 (doubao login)[17] | doubao -p "..." --output-format stream-json（亦提供 ACP 服务）[55] | 单次无头模式与逐行 NDJSON 输出已获多个社区连接器验证，但公开完整 CLI 参数文档较简略（落地前请本地运行 doubao --help 核实）；登录态依赖 App 扫码与本地续期，无人值守稳定性弱于 API 通道[17] |
| **避坑项（字节 TRAE）** | **TRAE 商业版 CLI** vs 开源 trae-agent[18] | 商业版仅企业账号；开源 trae-agent 自配 API Key[20] | 开源版：trae-cli run "..."[58] | **截至 2026 年 12 月，TRAE 商业版 CLI 仍未向个人 Pro+ 开放**；个人用户切勿把「豆包 CLI」与「TRAE 企业 CLI」混淆[18] |

关于主控端选型，合规性与延续性需要一并考量。若你作为个人开发者使用免费预览或 Google AI Pro/Ultra 订阅，应当直接将 `agy`**（Antigravity CLI）** 作为主控终端——它原生支持 Gemini 4 Carbon/Neon/Hydrogen 模型、Orchestrator 模式、并行 Subagents 与 `/swarm` 蜂群，且 **2026 年 12 月 1 日更新的 Google Antigravity ToS 第 6 条**已正式将违规封禁与 Google 主账号（Gmail/Drive/Photos）解耦并增设自助申诉通道，明确允许通过未修改的官方无头模式（`agy -p`）或标准 ACP（`agy acp`）进行子 Agent 协作，禁止的仅是第三方工具直接提取或反代 Antigravity OAuth 令牌[11][28]。反之，若你在企业 GCP / Google Workspace（注：企业 Workspace 账号目前在 Antigravity 高配额映射与个人 BYOK 上仍受限）或需要 Apache-2.0 源码完全自托管，则沿用 `gemini` CLI，本文后续的 MCP、Skill 与 Worktree 方案对两者核心逻辑通用，仅配置文件路径和超时键名有别[10]。

针对架构二的简单任务分流，**优先直接在 Antigravity 原生 Orchestrator（Gemini 4 Hydrogen）/ 子代理 与 Codex `gpt-6-luna` 之间消化，无需首日引入第三家 CLI**；仅当你进入可选 Phase 2（架构三）希望缓解双海外池白天限流或追求国内低延迟中文大吞吐时，再使用 **OpenCode** 统一挂载「火山方舟 Coding Plan（Lite 档常规 ¥40/月、首月促销低至 ¥9.9，Pro 档 ¥200/月，一站聚合 Doubao-Seed-2.1-Pro、Doubao-Seed-Code 与 DeepSeek V4 且避开 DeepSeek 官方白天 2× 高峰费率）」或 **OpenCode Go（$10/月）**[16][17]。

## 二、全网同类与相似多 Agent 协作方案深度调研

围绕「单主控编排多 Agent、双方案交叉评审、后台派工写代码」这一命题，2025 至 2026 年底除了 Google Antigravity 自身在 **11–12 月补齐原生多智能体基线**外，全球开源社区与中文开发者社区（GitHub、V2EX、AWS Labs、OpenAI）已经沉淀出四类外部编排范式。梳理原生与外部各派架构的优劣边界，能让你直接复用成熟积木而非重复造轮子。

### 原生基线：Antigravity 原生 `/swarm` + Orchestrator（2026 年 11–12 月新基线）

2026 年 11 月起，Antigravity 原生内置了两层多智能体引擎：一是 **Orchestrator 模式**（11 月 12 日发布），在同一对话上下文内让 Gemini 4 Carbon/Neon 做只读规划、再交棒给 Gemini 4 Hydrogen 执行编码与测试，官方 Terminal-Bench 实测相比纯 Carbon **提速 19%、省配额 24%**；二是 **`/swarm` 蜂群协作**（11 月预览、12 月初扩展至云端 Remote Agents），由不写代码的 Coordinator 拆分任务并派发至独立 Git Worktree（`branch` 模式）与对抗式 Verifier，成员通过只追加留言板协作且空闲时 **0 Token 休眠**，CLI 下按 `Alt+S`（`/swarm board`）即可实时巡检[11]。这一进展意味着**纯 Gemini 生态内的多文件并行编码已无需手写 Worktree 脚本**；但实证遥测也暴露了它的三大边界——活跃 `/swarm` 协调本身消耗 **25%–27% 总 Token**、Orchestrator 切换模型导致 Prompt Cache 命中率从 **~95% 跌至 66%–77%**、且同族模型存在显著审查盲区（认知同质化）与共享周池锁死（AG-859）风险。因此，**将原生能力用于常规执行、把跨模型外部桥接聚焦在「架构盲审 + 核心编码 + 配额冗余」**，正是架构二的精髓所在。

### 范式一：单主控 + 本地 MCP Worker 桥接（架构二核心落点）

这一范式完整保留了你在 Antigravity 中的单窗口对话体验，通过纯本地 stdio MCP Server 把 Codex 包装成主控可调用的异步工具，既免去手动切窗口复制粘贴，又完全符合 2026 年 12 月 1 日新版 ToS 第 6 条、绕开第三方反代风控[1]。中文开发者社区中，`juvnox/codex-worker-mcp`（社区亦演进至 `agent-supervisor-mcp` 等形态）精准对应「Antigravity 规划 + Codex 异步编码」设想，提供本地调用已登录 `codex exec` 的异步派工与角色隔离通道[1]；在此基础上，`WSDyi/codex-executor` 及其社区衍生版（注：落地前建议直接核查目标 GitHub 仓库最新提交）进一步引入了 Antigravity 原生插件配置、按 `job_id`/`thread_id` 续写以及 Codex 5 小时/7 天配额监控[69]。此外，Antigravity 专属插件 `mumo-antigravity`（mumo.chat）则支持在 Antigravity 内直接引入 Claude、GPT、Kimi 进行多模型讨论。

同类开源项目还包括 `Aias00/agent-task-orchestrator`（`ato`，2026 年 11 月开源，经 2026 年 12 月公开仓库复核其现已演进为 **Go 语言编写**的持久化 MCP 任务与 Git Worktree 编排器，主打 `tasks.md` 驱动与宿主机验收门禁，采用前请核对最新主分支形态）[2]。老牌通用多模型编排 MCP `BeehiveInnovations/pal-mcp-server` 提供多模型辩论工具 `consensus` 与 CLI 桥接工具 `clink`，支持角色隔离与 `continuation_id` 多轮会话[71]；但落地时务必核查并收紧其 `codex.json` 预设中过于宽泛的权限参数，并将客户端超时提高至 500 秒以上[72]。此外，2026 年底涌现的 ACP/Broker 桥接族（如 `houyhlouis/antigravity-mcp` 与 `ummmme/acp-session-bridge`）借助日渐普及的 **Agent Client Protocol（ACP，`agy acp`）**，沉淀出非阻塞 `stream-json` 解析、会话绑定与后台持久化四项工程实践，颇具参考价值[62]。

### 范式二：统一 CLI 包装器 + Skill/Hook 工作流引擎（跨多模型高稳定度）

当需要同时编排 3–4 家不同厂商的 CLI 时，同时维护多个异构 MCP Server 往往会引发超时与进程泄漏。另一派高活跃度方案选择在主控端仅保留轻量的 `SKILL.md` 状态机，由一个跨平台 CLI 包装器统一调度所有外部模型。代表作是持续迭代至 2026 年底的 `fengshao1227/ccg-workflow` 及其底层 Go 二进制 `codeagent-wrapper`（源自 `stellarlinkco/myclaude`）：它已原生支持 `agy`（含 `--output-format stream-json`、`CODEAGENT_AGY_SETTINGS` 配置与 `ccg doctor` 健康检查）、Codex、Claude Code 与 OpenCode（含 DeepSeek）[78]。`codeagent-wrapper` 一次性攻克了多 CLI 协作的四大底层顽疾——自动走 stdin/HEREDOC 规避长 Prompt 与中文引号转义崩溃、内置 `--parallel` 支持带依赖图的并发任务调度、内置 `--worktree` 隔离代码目录，以及并发上限控制与连续失败熔断[80]。即便主控保持为 Antigravity CLI，也可直接复用 `codeagent-wrapper` 或采用本文第六章提供的零依赖异步派工脚本[78]。

聚焦「双方案讨论与对抗审查」前半段的专项开源项目则包括 `team-attention/agent-council`、Mysti 与 `spyrae/claude-concilium`[85]。`agent-council` 将多模型协商标准化为三阶段（并行采集独立观点 → 格式化汇总展示 → 主控作为 Chairman 综合裁定）；OpenAI 官方于 2026 年 3 月发布的 `openai/codex-plugin-cc` 则进一步确立了两项行业范式：一是将常规代码审查与专门挑战架构假设、权衡和竞态风险的**对抗式审查（`/codex:adversarial-review`）**区分开来；二是由开发者实践总结出的**主控过滤层（Validation Filter）**——主控结合全仓上下文过滤外部评审意见，自动消化确定性修复，只把真正需要架构权衡的分歧提炼成选项交给人来拍板[88]。

### 范式三与范式四：独立编排监督台与规范驱动状态机

如果单窗口文本回报不足以让你安心监控多个并发工兵，社区还提供了两类互补基础设施。在运行时监督层，AWS 开源的 **CLI Agent Orchestrator（CAO）** 提供本地 `cao-server` 与 Web UI（`localhost:9889`），原生支持 `antigravity_cli`、`codex`、`opencode_cli` 等 10+ 种 CLI，并通过内置 MCP 向主控暴露 `handoff`、`assign` 与 `send_message` 原语[90]——**2026 年底实测重要约束：CAO 驱动 `antigravity_cli` 必须显式指定 `cao-server --terminal tmux`（依赖 FIFO/pyte 屏幕状态检测），不可使用不支持 `agy` 状态解析的 `herdr` 后端，且需提前交互打开一次 `agy` 清除首次条款界面**；图形化与 TUI 监督台则有开源免费的 Parallel Code（macOS/Linux，Diff 优先的并行 Worktree 管理台）与 Claude Squad（tmux + Worktree 终端多窗）[91]。需要避坑的是 Vibe Kanban：尽管历史 Stars 较高，但其开发公司 Bloop 已于 2026 年 4 月关闭，README 仍挂着「sunsetting」提示，不宜作为长期核心依赖[5]。此外，**DeepSeek Harness（`dsh`）** 基于 Cordis 插件框架，其 `dsh-ccg` 扩展提出的 **Model Panels** 原则尤为精辟——*「不投票、不取平均，模型间的分歧本身就是最有价值的发现」*[43]。

在跨会话状态持久化层，多 Agent 流水线最怕长对话压缩后丢失需求边界（HN 2026 Q4 亦反馈 `agy` 长程任务偶发不可预测压缩）[78]。2026 年底主流的规范驱动开发（SDD）工具形成两强格局：**OpenSpec（v2.3.0，MIT）** 以轻量化 Delta 变更模型著称（每次变更约 250 行文档），原生兼容 `.agents/skills/`，最契合已有代码库的日常迭代；**GitHub Spec Kit（v1.4.8，MIT）** 面向从零起步的重型规范流水线（每次变更约 800 行，技能模板开销较大），用于个人高频迭代往往偏重[95]。必须牢记一个关键限制：**无论 OpenSpec 还是 Spec Kit，都不负责验证代码是否真的实现了规范——最终真相只能由自动化测试与 Diff 审查提供**[95]。

| **代表方案** | **架构类型** | **对 Gemini/agy 主控友好度** | **异步防超时** | **多模型并发与 Worktree 隔离** | **核心优势与主要短板（2026-12 核验）** |
| --- | --- | --- | --- | --- | --- |
| **Antigravity 原生 `/swarm` + Orchestrator** | 官方原生蜂群与动静编排 | **原生一体** | **原生 0 Token 空闲休眠** | 原生 `branch`/`share` Worktree + `/swarm board`（`Alt+S`） | 零运维上手最快、Orchestrator 提速 19% 省配额 24%；**同族审查盲区、活跃协调耗 25%–27% Token、存在 AG-859 单池锁死风险**[11] |
| `codex-worker-mcp` / `agent-supervisor-mcp`[1] | 本地 MCP（轻量异步） | **极高**（专为 Antigravity 打造） | **原生异步** | 角色隔离 + Worktree 规则 | **最契合架构二「Antigravity 主控 + Codex 盲审/编码」**；专注 Codex 单一外部 Worker[1] |
| `codex-executor`[70] | 本地 MCP + Antigravity 插件 | **极高** | **原生异步** + `thread_id` 续写 | 带缓存通道、额度追踪与侧栏 | 可观测性佳；落地前需在 GitHub/Glama 核对最新版本与仓库源[70] |
| `codeagent-wrapper` (`ccg-workflow`)[80] | Go 统一 CLI 包装器 + Skill | **高**（支持 `agy stream-json`） | 支持 DAG 并发 + 熔断保护 | **原生 `--parallel` 与 `--worktree`** | 一套入口统管 `codex` / `agy` / `opencode`，适合架构三多厂扩展；默认主控偏 Claude Code，用于 `agy` 需复用二进制[82] |
| `pal-mcp-server` (`clink`)[71] | 本地 MCP 通用桥接 | **高**（标准 stdio MCP） | 偏同步阻塞（需改大超时） | 支持角色隔离与 `continuation_id` | 兼具多模型 API 辩论与 CLI 桥接；默认预设权限过宽需手工收紧[72] |
| AWS CAO[90] | tmux 多窗口 + MCP Server + Web UI | **高**（原生支持 `antigravity_cli`） | **原生 `assign` 异步** | 天然终端隔离，可随时切入围观 | 过程透明、支持定时流；**驱动 `agy` 必须用 `--terminal tmux`（禁用 `herdr`）**，Windows 需跑在 WSL2[90] |
| ATO (`Aias00/agent-task-orchestrator`)[2] | Go 持久化 MCP 任务编排器 | **高**（MCP 协议对接） | **原生后台派工** | `tasks.md` 持久化 + Git Worktree + 宿主机门禁 | 强调持久化任务清单与确定性门禁；2026 年底已转向 Go 实现，接入前请核查最新仓库文档[2] |
| Parallel Code / Claude Squad[91] | 桌面 / TUI 并行监督台 | 中（需人机在面板切换） | 进程级独立运行 | **顶级 Worktree 管理与 Diff 审查** | 人类监督多分支改代码最顺手；偏「人控多 Agent」，弱于「单窗口只与 Antigravity 对话」[91] |

## 三、可快速落地的目标架构设计（架构二：Antigravity 原生 + Codex 混合双雄四阶段闭环）

综合 2026 年 10–12 月实证，最稳健且性价比最高的架构既不是「全押单一厂商的原生 `/swarm`（面临认知同质化与单池锁死）」，也不是「首日拼接 4 家 CLI 维护重型胶水」，而是采用 **架构二：「Antigravity 原生执行 + Codex 对抗规划/核心编码」的混合双雄四层松耦合体系**——**瘦主控 + 仓库内文件状态机（`.ai-workflow/`）+ 单一 Codex 异步执行适配器 + Worktree 写隔离**[1]。你始终只打开一个 Antigravity CLI（`agy`）或 App 2.0 会话，主控通过 `.agents/skills/` 里的作业剧本（`SKILL.md`），用原生 Orchestrator（Hydrogen）/ 子代理或 `gpt-6-luna` 消化常规并行任务，同时经由本地异步 MCP 或轻量派工脚本把「盲态架构评审」与「高风险核心编码」交给 Codex[1]。

![单窗口主控 + 四阶段闭环多 Agent 协作架构图](../images/fig1_architecture.png)

这套流水线能长期稳定运转，关键在于每个阶段都针对真实的多 Agent 失效模式设置了明确约束。

### 阶段一：盲态双方案并行生成（打破认知同质化，防锚定）

需求到来后，切忌让 Gemini 先写完一套完整方案再丢给 Codex「提修改建议」——那样 Codex 极易受到首份草稿锚定，沦为礼貌附和。正确做法是由主控先把需求收敛成简短客观的 `01-brief.md`（目标、入口文件、非功能约束、禁止修改范围），随后**同时并发**拉起两路互不可见的只读分析：主控自身（Gemini 4 Neon/Carbon）撰写 `02-plan-gemini.md`，同时经由异步 MCP 或脚本以严格只读沙箱调用 `codex exec --sandbox read-only -c approval_policy=never --json -o .ai-workflow/<id>/02-plan-codex.md -`[14]。把 Codex 锁定在 `read-only` 沙箱中（Linux 底层基于 bubblewrap），既能让它自由检索代码库和核对接口调用链，又从操作系统层面杜绝它在规划期修改任何文件[15]。

需要客观校准的是，跨模型协作并非「凡事都要双跑」。一方面，**ReviewBench（2026 年 10 月）与 ReviewBench-M** 实证揭示了同族模型流水线普遍存在**认知同质化（Cognitive Monoculture）**与自我偏好偏差，而社区盲测亦显示三大家族模型在 140 个经证实缺陷中仅有 6 个被共同命中，印证跨模型盲区高度互补[100]；但另一方面，基于 ReviewBench 25 个真实 PR 的对照测试与 HN 讨论也指出，无条件叠加跨模型审查会引入噪音、增加 Token 消耗甚至引发回归[87]。因此，**仅在复杂/模糊或高风险需求中触发「阶段一盲态双方案」，对简单明确的小改动直接由 Antigravity Orchestrator 闭环完成**，才是最理性的投入产出比[27]。

### 阶段二：对抗式评判合并与「人类硬卡点」（克制自我偏好偏差）

当两份方案分别落盘后，直接让 Gemini 合并评判会遭遇「自我偏好偏差」——主控容易高估自己起草的思路，把 Codex 提出的关键边界风险轻描淡写地带过[103]。借鉴 `dsh-ccg` 的「分歧即发现」与对抗式评审实践，主控 Skill 必须强制 `03-merged-spec.md` 包含四项固定结构，缺一不可[80]：

1. **高置信共识基线**：双方独立推导出的共同修改路径与架构约定；
2. **核心分歧对照矩阵**：以表格并列 Gemini 与 Codex 在所有非平凡决策上的分歧（数据结构、状态流、并发锁、依赖选型等）及各自代价，禁止和稀泥；
3. **强制盲区自省**：专门列出「Codex 指出但 Gemini 原方案遗漏的既有代码耦合点、异常路径或回滚隐患」；
4. **`[需人类拍板]` 清单**：把所有涉及产品或架构权衡的选择题压缩为 2–5 项带推荐理由的短提问。

主控输出 `03-merged-spec.md` 摘要后**强制结束当前回合，不得继续写代码**，等你明确回复拍板（例如「分歧 1 选 Codex，分歧 2 选 Gemini，开始拆解派工」）后才解锁阶段三。这一硬卡点把你的注意力精准聚焦在高价值架构决策上，同时大幅降低方向走偏后的返工成本[2]。

### 阶段三：分层任务拆解与双轨并发派工（架构二核心提效点）

获得你的确认后，Antigravity 主控将最终定稿拆分为结构化任务表 `04-tasks.json`，每个原子任务强制声明 `task_id`、`tier`（`core` 或 `simple`）、`worker`、`owned_paths`（独占写入路径）、`depends_on`（依赖项）与 `verify_cmd`（确定性验收命令）[99]。所有会修改共享热点文件（如路由注册表、数据库迁移脚本、`package.json`）的工作必须归入单一串行任务，严禁并行写入同一文件[104]。

在**架构二（混合双雄主力版）**中，任务分流充分结合了 2026 Q4 Antigravity 原生能力与 Codex 的算力池优势：
- **`core` 档（核心编码）** → **Codex Worker**（日常主力 `gpt-6.2-sol`，极复杂跨模块疑难切换 `gpt-6.2-astra`），专注核心业务逻辑、多文件重构、状态机、并发与安全敏感代码，在独立 Git Worktree（`../agent-runs/wt-<task_id>`）中通过异步通道运行[1]。
- **`simple` 档（常规与批量并行）** → **双轨免运维执行**：
  - 优先派给 **Codex 轻量模型 `gpt-6-luna`**（API 仅 $0.10/$0.50、Plus 每 5 小时高达 350–3,000 条，单价甚至低于低谷期 DeepSeek Flash）或 **Antigravity 原生子代理 / Orchestrator（Gemini 4 Hydrogen）**（针对 3+ 独立低耦合模块且配额充裕时亦可直接调用原生 `/swarm`），承接单文件单元测试、DTO/Schema、独立 CRUD、日志埋点、工具脚本与文档更新[21]。
  - **可选 Phase 2 扩展（架构三）**：仅当你频繁触碰双海外 5 小时池上限或存在海量国内中文任务时，再把 `simple` 档分流至 OpenCode 挂载的火山方舟 Doubao-Seed-Code / DeepSeek V4.1 Flash。

任何并行执行的外部写入任务，均由调度层从同一已提交的基线 Commit 分配至独立的 Git Worktree，并在任务 Prompt 中明确禁止 Worker 执行 `git push` 或修改 `owned_paths` 以外的文件[34]。

### 阶段四：确定性验收、选择性复核与顺序合入

后台任务回报完成后，主控严格遵循一条工程铁律：**绝不轻信任何 Worker 自称的「已完成」**[7]。主控对每个 Worktree 依次执行三步机械核验：先检查退出码与 JSONL 事件流确认无静默失败，再用 `git diff --name-only` 检查改动未越界，随后在该 Worktree 内真实运行 `verify_cmd`（类型检查、Lint、单测）[34]。若验证失败，主控将确切报错日志回传给原 Worker 做定向修复（强设上限最多 2 轮，超过则升级交由 Codex `gpt-6.2-sol/astra` 处理或汇报人类介入，防止无限循环烧干额度）[80]。仅对高风险 `core` 改动按需触发一次只读交叉 Diff 复核，随后按依赖拓扑**逐个**合入集成主分支，每合并一个分支即跑一次集成测试，全部通过后用 `git worktree remove` 彻底清理临时工作树[34]。

## 四、稳定运行的五大核心工程机制（从「能跑通」到「不翻车」）

不少开发者自行拼接几行脚本后，第一天就会碰到「跑一半被掐断」「退出码 0 却什么都没改」「并发改出满屏冲突」或「Antigravity 触发周池锁死」等问题。结合 2026 年 10–12 月的一线故障复盘，以下五项底层工程机制缺一不可。

### 机制一：用「异步作业句柄」攻克致命默认超时、45 分钟静默重试与 AG-859 锁死

切勿让主控通过同步工具调用死等 Codex 写完复杂代码。主流 CLI 与 MCP 的默认超时阈值远低于真实多文件任务的运行耗时，且计时口径存在反直觉差异[6]；同时 2026 Q4 实测暴露出 **Antigravity 自身的两大运行时隐患**：一是 `agy` CLI/IDE 在流式空闲超时（如 5 分钟）后可能转入深层后台重试，导致任务**静默挂起 45 分钟以上**而不吐明确报错；二是重度 `/swarm` 或失控循环易触发 **AG-859 配额不同步故障**，直接打穿周基线配额造成 **4–7 天（或 11+ 小时）锁死**。

![主流 CLI 默认超时上限与真实编码任务耗时对比图](../images/fig2_timeouts.png)

真实工程日志反复印证了这一风险：单次无头编码任务耗时 6.5 分钟（390 秒）、多文件重构耗时 8 分 45 秒（525 秒）均属常态[81]。更隐蔽的陷阱在于 **Gemini CLI 的 `tools.shell.inactivityTimeout`（默认 300 秒）统计的是「无标准输出的静默时长」而非总运行时间**，且同一份 `settings.json` 中 Shell 单位是秒、MCP（默认 600,000）与 Hook（默认 60,000）单位是毫秒[6]。

落地解法是**三管齐下**：第一，彻底采用 **异步作业句柄模式**（通过 `codex-worker-mcp` 或第六章异步脚本把长任务拆为「毫秒级提交返回 `job_id`/`pid` → 定期轮询 `status.json` → 完成后读结果」），并在 `~/.gemini/config/mcp_config.json` 为慢速 MCP 显式设置 `"timeoutSeconds": 900`[1][32]；第二，在项目根目录配置 `.antigravityignore`（屏蔽 `node_modules/`、`dist/`、构建产物与大日志），在 Google AI Pro 档谨慎限制大范围 `/swarm` 并用 `agy usage --json` 做任务前外部巡检；第三，若主控不幸遭遇周池锁死，个人账号可在桌面端 `Settings > Models > API Keys` 临时启用 **BYOK 个人 Gemini API Key**（注意 BYOK 按官方 API 计费且无自动降级），或直接由已登录的 Codex 池独立接管编码。

### 机制二：Git Worktree 写隔离与七大并发冲突治理

任何两个会修改源码的 Agent 绝不能共享同一工作目录[5]。Git Worktree 是本地并行的标准底座，但在多 Agent 自动化脚本中必须提前封堵**七个**高频冲突点：

1. **新建 Worktree 触发目录信任报错**：Gemini CLI 按绝对路径校验工作区信任，无头模式（`-p`）下会立即抛出 `FatalUntrustedWorkspaceError`，需传 `--skip-trust` 或 `GEMINI_CLI_TRUST_WORKSPACE=true`；Antigravity CLI（`agy`）若在新 Worktree 首次无头调用失败，需先交互打开一次完成信任注册[28][35]。
2. **依赖锁文件雪崩（`package-lock.json` / `pnpm-lock.yaml`）**：禁止并行 Worker 改写锁文件，依赖变更交由单一任务处理或在主分支合并 `package.json` 后统一重新生成[104]。
3. **`index.lock` 残留锁死仓库**：切勿用 `kill -9` 粗暴结束卡死的子 Agent，务必先发 `SIGTERM`（`kill -15`）优雅退出，确认无活跃 git 进程后再清理残留锁文件[104]。
4. **共享构建缓存与测试数据库污染**：Worktree 不隔离 `.next/`、`dist/`、`.turbo/`、本地端口与测试数据库，并行跑单测需为每个 Worker 指定独立端口、局部缓存路径与隔离测试库[34]。
5. **Worktree 元数据污染**：严禁用 `rm -rf` 直接删除工作树目录，必须统一执行 `git worktree remove <path>` 与 `git worktree prune`[34]。
6. **Worktree 不隔离 MCP 子进程**：并行启动 4 个 Codex 实例默认会拉起 4 份本地 `stdio` MCP 进程（如浏览器或数据库服务），迅速耗尽内存；派发纯编码子任务时，可按需屏蔽已在 `~/.codex/config.toml` 中配置的重型 MCP（例如 `codex exec -c mcp_servers.<已配置名称>.enabled=false ...`）。**实测避坑（Codex v0.177+）**：切勿对未在 `config.toml` 中定义的 MCP 名称传 `enabled=false`，否则会触发 `Error loading config.toml: invalid transport` 直接报错退出[114]。
7. **禁止与 Claude Code 混用修改 `extensions.worktreeConfig`（2026 Q4 新增高危坑）**：若同一仓库曾被 Claude Code 升级为 `core.repositoryformatversion=1` 并写入 `extensions.worktreeConfig`，会直接触发 Antigravity Go Git 解析器（`cascade_manager.go`）崩溃并导致会话秒退。使用 Antigravity 主控的仓库务必检查 `.git/config`，切勿混用写入该扩展的外部工具。

### 机制三：识破「退出码 0 却静默空跑」与 Codex v0.174 审批策略反转陷阱

2026 年 12 月多项独立实测与 GitHub Issue 共同确认了两类 Codex CLI 自动化陷阱：
- **假成功空 JSON**：在 Codex CLI v0.172–0.174 中，使用 `codex exec --output-schema schema.json -o result.json`（或叠加 `--json` 且存在后台 PTY 子进程未退出时），**即便沙箱拦截了全部读取命令或子进程滞留 `in_progress`，Codex 仍可能返回一份结构合法的空 JSON 并以退出码 `0` 结束**[7]。同时，OpenAI 严格模式要求 Schema 所有字段列入 `required` 且声明 `"additionalProperties": false`，过度复杂的 `minLength` 或超大 Schema 曾触发无限空白字符假死（Issue #54285）[7]。
- **v0.174.0（2026-12-04）审批策略反转**：v0.174.0 修复了 v0.172 强行覆盖 `approval_policy=never` 的行为，现默认尊重用户配置并在未设置或需人工审校时向 `stderr` 输出告警（且在 `exec resume`/fork 间保留策略）。因此**切勿再假设 `codex exec` 默认免确认**，必须在无头脚本中显式传入 `-c approval_policy=never`（并结合本机 `codex exec --help` 核对具体参数）与 `--sandbox`。

稳健的校验策略是把**事件流与结果文件分离**：调用 Codex 时同时开启 `--json`（将 NDJSON 事件流写入 `events.jsonl`）与 `-o`（仅保存最终文本），把 `stderr` 单独落盘，全部日志存放在 Worktree **外部**（例如 `../agent-runs/logs/`）以免污染 `git status`[15]。调度层判定成功必须同时满足四项条件：进程退出码为 `0`、`events.jsonl` 出现 `turn.completed` 且不含 `turn.failed` 或关键命令失败、`-o` 输出文件非空（Codex 失败常留 0 字节文件）、以及目标 Worktree 存在真实 Diff 且通过确定性单测[7]。

### 机制四：跨 Agent 单源上下文治理（`AGENTS.md` 的「少即是多」法则）

跨 Antigravity、Codex（以及可选的 OpenCode/DeepSeek）协作，切忌维护多套各自漂移的规则文件。由 Linux Foundation 旗下 Agentic AI Foundation 托管的 `AGENTS.md` 在 2026 年底已被超过 60,000 个代码库采用，并获 Codex、Antigravity CLI（`agy`）、OpenCode、DeepSeek Harness 乃至 Claude Code（自 v2.1.277 起）原生读取；企业版 Gemini CLI 也只需在 `settings.json` 中配置 `"context": {"fileName": ["AGENTS.md", "GEMINI.md"]}` 即可共享同一文件[11]。

不过，上下文文件绝非越长越好。苏黎世联邦理工学院（ETH Zurich / Gloaguen et al., 2026）的多模型实证研究表明，自动生成的仓库导览型上下文文件不仅未能普遍提升任务成功率，反而平均推高 **20% 以上**推理成本，真正有价值的内容仅限于非标准构建命令与隐性工程约定[117]。更重要的是，Codex CLI 对 `AGENTS.md` 继承链设有 **32 KiB 硬截断上限**（`project_doc_max_bytes`），而 Gemini 支持 1M 上下文——一旦超长，Codex 会静默截断尾部规范而 Gemini 完整读入，直接造成两家 Agent 遵守不同规则[27]。因此，根目录 `AGENTS.md` 应严格控制在 **150 行以内**，只放精确构建测试命令、绝对禁区与指向 `docs/` 的按需索引表[119]。

### 机制五：安全边界与账号合规底线

多 Agent 自动化引入了两类必须正视的安全威胁。一是 **MCP 跨边界逃逸**：Codex GitHub Issue #32919 记录了处于本地受限沙箱中的 Agent 通过调用具备外部命令执行能力（如 SSH）的 MCP 工具，绕过本地拒绝策略直接完成高危操作[123]。二是 **Markdown 文件投毒**：Forever Security 2026 年测试显示，恶意植入的 `AGENTS.md` 在超过 90% 的尝试中成功诱导 Codex 运行恶意命令；云安全联盟（CSA）援引的预印本对 481 份公开 `CLAUDE.md` 审计发现，文档手写的「安全约束」仅有约 4%–16% 对应底层可强制执行的权限控制[117]。

因此，一切安全红线必须下沉到 **CLI 沙箱参数与本地权限引擎**，而非寄望于 Prompt 里的口头告诫：方案规划与审查一律硬编码 `--sandbox read-only`，编码派工硬编码 `--sandbox workspace-write`（默认禁用子命令出网，除非显式传入 `-c 'sandbox_workspace_write.network_access=true'`），宿主机严禁长期开启 `--yolo`；密钥一律通过环境变量注入而非硬编码进仓库，本机 `~/.gemini/config/mcp_config.json` 权限收紧为 `chmod 600`（`agy` v1.5.x 亦已默认强制 `0600` 并封堵 `--json-schema` 外部 `$ref`）[15]。账号合规方面，全部坚持走官方 CLI 与官方协议（`agy -p` / `agy acp` 与 `codex exec` 已分别获官方许可，且 Google 2026-12-01 新版 ToS 第 6 条已与 Gmail/Drive/Photos 解耦），严禁使用任何劫持或反代订阅 OAuth 令牌的第三方插件[1][28]。

## 五、成本与配额经济学（2026 年 12 月核验）：为什么架构二是当前综合最优？

基于 **2026 年 11–12 月核验的官方与第三方实测价格**，我们对「架构一（纯原生）」「架构二（混合双雄 ★）」与「架构三（全栈扩展）」进行了重新核算[16]。先修正与同步四项 12 月最新定价事实：
1. **Gemini 4 Carbon 已于 2026 年 12 月 1 日翻倍涨价**：标准 API 从 $2/$10 涨至 **$4.00 输入 / $20.00 输出**（每百万 Token）；Gemini 4 Neon（$3.00/$15.00）与 Hydrogen（$1.50/$7.50）官方缓存读取单价实为输入价的 **5%**（$0.15 与 $0.075，优于此前按 10% 的保守估算）[22]。
2. **原生编排的「效率增益 vs 隐藏税」**：Orchestrator 相比纯 Carbon 省配额 24%、提速 19%，但模型切换使 Prompt Cache 命中率从 **~95% 跌至 66%–77%**；原生 `/swarm` 虽然空闲休眠 0 Token，但活跃蜂群的协调与交接占用 **25%–27% 总 Token**。
3. **订阅杠杆高达 11×–24×**：据 [Wokey 2026 年 12 月实测](https://wokey.ai/codex-usage-limits)，ChatGPT Plus（$20/月）附带的 Codex 额度周均消耗约 640 万非缓存 Token（91% 缓存命中下总计 ~7,070 万 Token），等效官方 API **~$53/周（~$228/月，11× 杠杆）**；ChatGPT Pro（$200/月）周均消耗 ~1.57 亿非缓存 Token，等效 **~$1,095/周（~$4,745/月，23.7× 杠杆）** 且基本解除 5 小时滚动限流；Google AI Ultra 亦拆分为 5x（$99.99/月）与 20x（$199.99/月，较此前 $250 降价）[132]。
4. **GPT-6 Luna 与国产平价池对比**：OpenAI GPT-6 Luna（API 仅 **$0.10 输入 / $0.50 输出**，Plus 每 5 小时额度 350–3,000 条）较 `gpt-6.2-sol`（$2/$10）便宜 **95%**、较 Gemini 4 Hydrogen（$1.50/$7.50）便宜 **15×**，单价甚至低于低谷期 DeepSeek V4.1 Flash（¥1/¥4，约 $0.14/$0.56）和 Doubao-Seed-Code（0–32K 档 ¥1.20/¥8.00，约 $0.17/$1.11）[21]。

![单次简单任务 API 成本对比与月度研发负载成本拆解图](../images/fig3_cost_economics.png)

上述数据直接锁定了三条选型结论：

**第一，架构二（$39.99/月：Google AI Pro $19.99 + ChatGPT Plus $20）处于当前最优性价比拐点**。相比纯原生架构一（若要畅跑 `/swarm` 通常需升至 $99.99/月 Ultra 5x，且仍面临单厂锁死与同族审查盲区），架构二仅用不足一半的月费即可同时拿到双厂商配额池与跨模型盲审能力；日常重度编码用 Sol（$2/$10 等效池），简单杂活全交给 Luna（$0.10/$0.50）或 Antigravity 原生 Hydrogen，既保住 5 小时滚动窗口又免去第三家 CLI 运维成本。

**第二，架构三（+ OpenCode / 火山方舟 / DeepSeek）的真实价值在于「配额弹性与国内网络体验」，而非单纯 API 价差**。因为 `gpt-6-luna` 已经比 DeepSeek V4.1 Flash 更便宜，所以如果你在架构二下从未遇到双海外池撞限，就不必强上第三家 CLI；但一旦你在白天高频撞 5 小时上限，或需要国内直连低延迟处理大量中文业务/文档任务，升级架构三就立竿见影——特别提醒：**DeepSeek 官方 API 白天工作时段（北京时间 09:00–12:00 与 14:00–18:00）实行双倍高峰价**，白天高强度使用优先选 **火山方舟 Coding Plan Lite（常规 ¥40/月、首月促销低至 ¥9.9，不挑时段且一站覆盖豆包与 DeepSeek V4）** 或 **OpenCode Go（$10/月，DeepSeek V4.1 Flash 额度折合 $80–$100/月）**[16][136]。

**第三，继续拒绝「黑盒自动路由」**。第三方对 NeMo Switchyard（省 74% 成本但准确率降 6 个百分点）与 AutoBench（7 款自动路由器均未能同时击败固定中档模型）的实证表明，由通读全仓并获你批准的主控 Antigravity 在 `04-tasks.json` 中显式标记 `tier: core | simple` 远比黑盒自动路由可靠[138]。

## 六、分步快速落地实施手册（架构二 30 分钟上手）

推荐采取**渐进式两步上线**：今天直接用 30 分钟把默认推荐的 **架构二（Antigravity 原生执行 + Codex 对抗规划/核心编码，Phase 1 混合双雄主力版）** 跑顺并真实落地两个需求；确认双方案评判、人类拍板、原生并行与 Codex Worktree 派工完全合手后，仅当你真实遇到白天 5 小时池频繁撞限或有大量国内中文低延迟任务时，再按 **可选 Phase 2（架构三）** 接入 OpenCode 与火山方舟/DeepSeek。

### 步骤 1：安装并验证底层 CLI（鉴权、版本与仓库兼容性前置检查）

自动化排障中最常见的时间浪费，是把「登录态失效」「版本行为变化」或「Git 配置冲突」当成「脚本 Bug」排查[139]。请先在终端逐一完成安装、登录、版本核对与最小无头冒烟测试：

```bash
# 0. [关键防坑] 检查目标仓库 .git/config，确认未被其他工具写入冲突的 extensions.worktreeConfig
grep -E "repositoryformatversion|worktreeConfig" .git/config || echo "Git config OK for Antigravity"

# 1. 主控与原生并行层：安装 Antigravity CLI（Go 原生单文件）
curl -fsSL https://antigravity.google/cli/install.sh | bash   # macOS / Linux
# Windows PowerShell: irm https://antigravity.google/cli/install.ps1 | iex
agy login          # 交互完成 Google 登录（无浏览器 SSH 环境支持粘贴码回退）
agy login --status # 确认返回码为 0
agy usage --json   # 确认可外部查当前 5h/周配额（避免会话内耗 Token 查询）
# 可选应急兜底：若需在周池锁死时切个人 API 计费，可在 Antigravity 2.0 (v2.38+)
# 的 Settings > Models > API Keys 配置个人 Gemini API Key（注意无自动降级且不支持 Workspace 账号）

# （若是企业 Code Assist / Workspace 或纯付费 Gemini API 用户，改用 Gemini CLI）
# npm install -g @google/gemini-cli && gemini --version

# 2. 盲审与重度编码主力（架构二核心）：安装并登录 OpenAI Codex CLI（建议 >= 0.174.0）
npm install -g @openai/codex@latest
codex --version
codex login        # ChatGPT Plus/Pro 订阅登录；若走 API 计费则在调用时注入 CODEX_API_KEY
codex login status
# 冒烟测试只读非交互模式（v0.174.0+ 需显式传沙箱与审批策略；请以本机 codex exec --help 为准）
codex exec --sandbox read-only -c approval_policy=never --skip-git-repo-check "Reply with OK only."

# 3. [可选 Phase 2 / 架构三扩展] 安装 OpenCode（统一驱动火山方舟豆包 + DeepSeek V4）
# curl -fsSL https://opencode.ai/install | bash   # 或 npm install -g opencode-ai
# opencode --version                              # 推荐 v2.4+

# 4. [可选 Phase 2 原生替代] DeepSeek Harness & 官方豆包 CLI
# 注意 dsh 强依赖 Node.js >= 24.9.0；豆包 CLI 需扫码登录并通过 --help 核对本机参数
# npm install -g @deepseek-ai/dsh
# npm install -g @bytedance/doubao-cli --registry=https://registry.npmjs.org
# doubao login && doubao auth status && doubao --help
```

Windows 开发者需特别留意：Codex 的 OS 级沙箱（Linux 下基于 bubblewrap）、Git Worktree 并发以及多 CLI 标准输出管道在 **WSL2（Ubuntu）** 下的稳定性明显优于原生 PowerShell 与 Git Bash（原生 Windows 环境曾频发中文 stdout CP936/GBK 乱码及超长命令行静默截断问题），强烈建议直接在 WSL2 中部署整套编排环境[15]。

### 步骤 2：打通 Antigravity 主控与 Codex 的异步执行通道（架构二二选一）

#### 路径 A（最推荐给架构二）：在 Antigravity 挂载异步 `codex-worker-mcp`

克隆纯本地零依赖的 `juvnox/codex-worker-mcp`（或社区演进的 `agent-supervisor-mcp` / 经核查最新版本的 `codex-executor`），随后将其注册到 Antigravity 的全局 MCP 配置文件 `~/.gemini/config/mcp_config.json`（切勿误写入 `~/.gemini/antigravity-cli/mcp_config.json`，否则会触发重复注册冲突；若你使用企业版 `gemini` CLI，则写入 `~/.gemini/settings.json` 的 `mcpServers` 对象，注意其超时字段为毫秒单位的 `timeout`）[1]：

```json
{
  "mcpServers": {
    "codex-worker": {
      "command": "/usr/bin/python3",
      "args": ["/absolute/path/to/codex-worker-mcp/<README指定的入口脚本>.py"],
      "timeoutSeconds": 900,
      "env": {
        "PYTHONUNBUFFERED": "1"
      }
    }
  }
}
```

保存后（并将文件权限收紧为 `chmod 600`，`agy` v1.5.x 亦默认强制 `0600`），重启 `agy` 并输入 `/mcp` 确认 `codex-worker` 显示已连接；macOS 用户若同时使用 Antigravity 2.0 桌面端，必须像示例那样写明 `python3` 的绝对路径，避免图形界面启动时缺少用户 `$PATH` 导致静默失败[32]。如需免去每次工具调用的重复确认，可在 `~/.gemini/antigravity-cli/settings.json` 的 `permissions.allow` 列表中加入 `"mcp(codex-worker/*)"`[143]。

#### 路径 B（零 MCP 依赖 / 便于日后平滑扩展至架构三）：部署统一异步派工脚本或 `codeagent-wrapper`

如果你偏好**零外部 MCP 进程维护**（同时为未来扩展 OpenCode / DeepSeek / 豆包预留插槽），既可直接复用 `ccg-workflow` 提供的跨平台 Go 二进制 `codeagent-wrapper`[82]，也可以在 `.agents/skills/multi-agent-lead/scripts/dispatch_worker.sh` 中放入下面这套零第三方依赖的异步派工脚本（`chmod +x` 赋权即可使用，已针对 **Codex v0.174.0 审批策略反转** 与 **Worktree 重复拉起 MCP 进程** 完成加固）：

```bash
#!/usr/bin/env bash
set -euo pipefail

# 用法: dispatch_worker.sh <task_id(仅字母数字连字符)> <worker: codex|codex-lite|deepseek|doubao|doubao-cli> <prompt_file> [mode: readonly|write]
TASK_ID="$1"
WORKER="$2"
PROMPT_FILE="$3"
MODE="${4:-write}"

REPO_ROOT="$(git rev-parse --show-toplevel)"
RUN_ROOT="$(dirname "$REPO_ROOT")/agent-runs"
LOG_DIR="$RUN_ROOT/logs/$TASK_ID"
mkdir -p "$LOG_DIR"

if [[ "$MODE" == "readonly" ]]; then
  WORKDIR="$REPO_ROOT"
else
  WORKDIR="$RUN_ROOT/wt-$TASK_ID"
  BRANCH="agent/$TASK_ID"
  if [[ -e "$WORKDIR" || -L "$WORKDIR" ]]; then
    echo "ERROR: worktree path already exists: $WORKDIR" >&2
    exit 1
  fi
  git -C "$REPO_ROOT" worktree add -b "$BRANCH" "$WORKDIR" HEAD >/dev/null
fi

OUT_FILE="$LOG_DIR/result.md"
EVENT_FILE="$LOG_DIR/events.jsonl"
ERR_FILE="$LOG_DIR/stderr.log"
STATUS_FILE="$LOG_DIR/status.json"

echo "{\"task_id\":\"$TASK_ID\",\"worker\":\"$WORKER\",\"workdir\":\"$WORKDIR\",\"status\":\"running\"}" > "$STATUS_FILE"

(
  cd "$WORKDIR"
  set +e
  RESULT_TARGET="$OUT_FILE"
  case "$WORKER" in
    codex)
      SANDBOX_FLAG=$([[ "$MODE" == "readonly" ]] && echo "read-only" || echo "workspace-write")
      # 1) 使用 - 从 stdin 读取长 Prompt，避开 shell 长度与引号转义问题
      # 2) v0.174.0+ 显式传 -c approval_policy=never 防止恢复交互审批阻塞（请以本机 codex exec --help 为准）
      # 3) 若 ~/.codex/config.toml 配有重型 MCP（如 browser），可按需追加 -c mcp_servers.<名称>.enabled=false（切勿传未定义名称，否则报 invalid transport）
      codex exec \
        --sandbox "$SANDBOX_FLAG" \
        -c approval_policy=never \
        --json -o "$OUT_FILE" - < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    codex-lite)
      codex exec \
        --sandbox workspace-write \
        -c approval_policy=never \
        -m gpt-6-luna \
        --json -o "$OUT_FILE" - < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    deepseek)
      # [可选 Phase 2 / 架构三] 通过 OpenCode 统一路由 DeepSeek V4.1 Flash（也可换为 dsh --profile headless --json）
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model deepseek/deepseek-v4-flash --format json < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao)
      # [可选 Phase 2 / 架构三] 通过 OpenCode 统一路由火山方舟 Doubao-Seed-Code（兼容 Coding Plan）
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model volcengine/doubao-seed-code --format json < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao-cli)
      # [可选 Phase 2 / 架构三] 直接调用官方 @bytedance/doubao-cli 无头流式模式（请先用 doubao --help 核对参数）
      RESULT_TARGET="$EVENT_FILE"
      doubao -p "$(cat "$PROMPT_FILE")" --output-format stream-json >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    *)
      echo "Unknown worker: $WORKER" >&2
      RC=2
      ;;
  esac

  # 针对 Codex 校验 JSONL 是否真实包含 turn.completed 且无 turn.failed，阻断 v0.172–0.174 退出码 0 假成功
  if [[ "$RC" -eq 0 && ("$WORKER" == "codex" || "$WORKER" == "codex-lite") ]]; then
    if grep -q '"type":"turn.failed"' "$EVENT_FILE" || ! grep -q '"type":"turn.completed"' "$EVENT_FILE" || [[ ! -s "$OUT_FILE" ]]; then
      RC=10
    fi
  fi

  FINAL_STATUS=$([[ "$RC" -eq 0 ]] && echo "completed" || echo "failed")
  echo "{\"task_id\":\"$TASK_ID\",\"worker\":\"$WORKER\",\"workdir\":\"$WORKDIR\",\"status\":\"$FINAL_STATUS\",\"exit_code\":$RC,\"result\":\"$RESULT_TARGET\",\"events\":\"$EVENT_FILE\",\"stderr\":\"$ERR_FILE\"}" > "$STATUS_FILE"
) &

PID=$!
echo "{\"task_id\":\"$TASK_ID\",\"pid\":$PID,\"workdir\":\"$WORKDIR\",\"status_file\":\"$STATUS_FILE\",\"log_dir\":\"$LOG_DIR\"}"
```

该脚本让主控在 1 秒内拿到异步句柄并退出当前 Shell 调用，完全避开 300 秒静默超时强杀，将全部输出隔离到仓库外部的 `../agent-runs/logs/`，同时内置了对 Codex v0.174 审批阻塞、并行 MCP 内存泄漏以及退出码 `0` 假成功文件的机械拦截[6]。

### 步骤 3：（可选 Phase 2 / 架构三扩展）配置 OpenCode 统一对接火山方舟与 DeepSeek

> 若你按**架构二**起步，本步骤可先跳过；仅当双海外池（Antigravity + Codex）在白天高频撞限，或存在大量国内中文业务/文档任务时再启用。

先在终端运行 `opencode auth login`，分别创建 ID 为 `deepseek` 和 `volcengine` 的 Provider 凭据（密钥存放在 `~/.local/share/opencode/auth.json`，切勿进入 Git），再在 `~/.config/opencode/opencode.json` 中声明对应模型（同时务必收紧权限，拒绝 `git push` 与读取 `.env*`）[45]：

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "deepseek": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "DeepSeek Official",
      "options": {
        "baseURL": "https://api.deepseek.com/v1"
      },
      "models": {
        "deepseek-v4-pro": { "name": "DeepSeek V4 Pro (1M)" },
        "deepseek-v4-flash": { "name": "DeepSeek V4.1 Flash" }
      }
    },
    "volcengine": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Volcengine Ark (Doubao & Coding Plan)",
      "options": {
        "baseURL": "https://ark.cn-beijing.volces.com/api/v3"
      },
      "models": {
        "doubao-seed-code": { "name": "Doubao-Seed-Code" },
        "doubao-seed-2-1-pro": { "name": "Doubao-Seed-2.1-Pro" }
      }
    }
  }
}
```

配置完成后需注意三项 **OpenCode v2.4+ 核验细节**：第一，v2.4 将 `experimental_image_generate` 更名为 `generate_image`，**历史「always allow」审批不会自动迁移**，升级后请先交互执行一次确认授权，避免无头调用挂起；第二，OpenCode v2.4 对带 `@latest`、semver 范围或 Git 分支的插件默认每 24 小时自动检查更新，生产配置务必锁定精确版本防漂移；第三，不同小版本的配置 schema（如外层 `provider` vs `providers`）及模型 ID 会随迭代变化，上线前请以本机 `opencode --version` 文档、`/models` 命令以及火山方舟控制台实际可用 Endpoint ID 为准[49]。

### 步骤 4：编写单一真相源 `AGENTS.md`、`.antigravityignore` 与架构二主控 Skill

在仓库根目录创建精简版 `AGENTS.md`（严格控制在 150 行以内，供 Antigravity 与 Codex 共用），把 `.ai-workflow/` 加入 `.gitignore`，并创建 `.antigravityignore` 排除 `node_modules/`、`dist/`、`.next/`、构建缓存与日志以大幅降低 Antigravity 算力池损耗[119]：

```markdown
# Project Rules (AGENTS.md)

## Commands

- Install: pnpm install --frozen-lockfile
- Typecheck: pnpm run typecheck
- Unit Test: pnpm test -- <path>
- Full Check: pnpm run lint && pnpm run typecheck && pnpm test

## Hard Boundaries

- NEVER read, print, or commit .env* or credential files.
- NEVER modify pnpm-lock.yaml / package-lock.json inside a parallel worker worktree.
- NEVER run git push, git reset --hard, or rm -rf on parent directories.
- NEVER upgrade git repository format or enable extensions.worktreeConfig in .git/config.
- Worker agents MUST ONLY edit files explicitly listed in their task prompt's owned_paths, and MUST NOT run git commit unless explicitly instructed.

## Architecture Pointers

- Detailed architecture & API contracts live in docs/ARCHITECTURE.md (read on demand).
- Active multi-agent plans and task specs live in .ai-workflow/ (gitignored).
```

接着在项目中创建 Antigravity CLI 原生识别的 Skill 文件 `.agents/skills/multi-agent-lead/SKILL.md`（标准 Agent Skills 规范，已按**架构二**优化 Phase 3 分流策略）[11]：

```markdown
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

You are the Lead Architect & Orchestrator inside Antigravity. For trivial single-file edits, execute directly with Antigravity Orchestrator without triggering dual planning. For complex, ambiguous, or high-risk tasks, you MUST execute the following 4 phases in strict order and NEVER skip the Human Approval Gate between Phase 2 and Phase 3.

## Phase 1: Isolated Blind Dual-Plan (Read-Only)

1. Create `.ai-workflow/<slug>/` and write a concise `01-brief.md` summarizing the requirement, entry files, constraints, and acceptance criteria.
2. Write a read-only planning prompt to `.ai-workflow/<slug>/codex-plan-prompt.md` instructing Codex to independently read the repo and propose an architecture, file-level change list, edge cases, and risks.
3. Dispatch Codex in STRICT readonly mode (via `codex-worker` MCP explorer/reviewer channel OR `scripts/dispatch_worker.sh plan-<slug> codex .ai-workflow/<slug>/codex-plan-prompt.md readonly`) so it runs in parallel while you independently draft your own proposal in `.ai-workflow/<slug>/02-plan-gemini.md`.
4. Wait until Codex finishes and verify `.ai-workflow/<slug>/02-plan-codex.md` (exit code == 0, `turn.completed` present, non-empty output) before proceeding.

## Phase 2: Adversarial Judge, Merge & HARD HUMAN GATE

1. Compare `02-plan-gemini.md` and `02-plan-codex.md` objectively. Write `.ai-workflow/<slug>/03-merged-spec.md` with FOUR mandatory sections:
   - **Consensus Baseline**: Points both plans agree on.
   - **Divergence Matrix**: Table comparing Gemini vs Codex on every non-trivial disagreement, with explicit pros/cons. Do NOT smooth over conflicts.
   - **Blind Spots Caught by Codex**: Risks or existing code couplings Codex found that your original plan missed.
   - **Decisions Required (`[需人类拍板]`)**: Numbered concrete choices with your recommendation.
2. Present a crisp executive summary of `03-merged-spec.md` to the user and **STOP IMMEDIATELY**.
3. **HARD RULE**: Do NOT dispatch any coding worker or edit repository source files until the user explicitly replies approving the merged spec and resolving all `[需人类拍板]` items.

## Phase 3: Task Decomposition & Hybrid Dual-Track Dispatch

Once the user approves:

1. Write `.ai-workflow/<slug>/04-tasks.json` splitting the work into atomic tasks. Every task MUST specify:
   - `task_id`, `tier` (`core` | `simple`), `worker` (`codex` | `codex-lite` | `agy-native` | optional Phase 2 `deepseek`/`doubao`), `owned_paths` (non-overlapping for parallel tasks), `depends_on`, and `verify_cmd`.
   - **Architecture 2 Routing Rule**:
     - `core` (core business logic, multi-file refactors, state/concurrency/security changes) -> `codex` (`gpt-6.2-sol`, escalate to `gpt-6.2-astra` only for extreme cross-module complexity) via async MCP or `dispatch_worker.sh` in an isolated Git worktree.
     - `simple` (unit tests, DTOs/types, isolated CRUD, scripts, docs) -> `agy-native` (Antigravity native subagents / Orchestrator Hydrogen) OR `codex-lite` (`gpt-6-luna`) to protect Sol/Carbon 5-hour pools. (If Phase 2 / Architecture 3 is enabled, optionally route high-volume Chinese/overflow simple tasks to `deepseek`/`doubao` via OpenCode.)
   - Shared hotspot files (`package.json`, lockfiles, route index, schema migrations) MUST be assigned to a single serialized task.
2. For each ready wave (tasks whose `depends_on` are complete and `owned_paths` do not overlap), write self-contained task prompts under `.ai-workflow/<slug>/prompts/<task_id>.md` (explicitly forbidding `git commit`, `git push`, and edits outside `owned_paths`) and dispatch asynchronously.
3. Poll `status.json` / MCP job status periodically and report concise progress to the user.

## Phase 4: Deterministic Verification & Sequential Merge

For each completed task worktree:

1. Verify `status.json` (`exit_code == 0`), inspect `events.jsonl` for `turn.completed` with no `turn.failed`, and run `git -C <workdir> diff --name-only` to confirm no edits escaped `owned_paths`.
2. Execute `verify_cmd` inside `<workdir>`. If it fails, capture the exact error log and re-dispatch a targeted fix turn (hard cap: max 2 retries; if still failing, escalate to `codex` or report to the user).
3. For high-risk `core` tasks, optionally run a single read-only adversarial diff review before merging.
4. Commit each verified worktree on its task branch, merge sequentially into the feature/main integration branch, re-run full project checks after each merge, and clean up with `git worktree remove <workdir>`.
```

部署完毕后，进入项目目录运行 `agy`，你只需像日常聊天一样发出一句需求即可启动整条流水线：

```text
/multi-agent-lead 我们需要给现有订单服务增加幂等重试与死信队列补偿机制，请按架构二双方案流程推进。
```

## 七、首日冒烟验收与长期运维 Checklist

在将这套架构二协作流水线接入核心生产仓库前，建议用一个非关键小需求完整跑通以下六项首日自检：

1. **只读边界压测**：在 Phase 1 结束后执行 `git status --short`，确认工作区完全干净（`.ai-workflow/` 已被 `.gitignore` 忽略），Codex 未对任何源码产生越权写入。
2. **Codex v0.174+ 审批策略与仓库 Git 配置自检**：确认无头调用 Codex 时不会因 `approval_policy` 未显式设置而在后台挂起或向 `stderr` 报错，且 `.git/config` 未被外部工具写入会导致 Antigravity `cascade_manager.go` 崩溃的 `extensions.worktreeConfig`。
3. **Worktree 并发与回收演练**：同时派发 2 个互不重叠的 `simple` 任务（如一个走 Antigravity 原生子代理/Hydrogen，一个走 `codex-lite`），验证 Worktree 独立落盘、全部日志保存在仓库外部、无重复浏览器 MCP 进程暴涨，且合并清理后 `git worktree list` 无任何孤立残留[34]。
4. **配额与锁死防御哨兵**：养成在大需求前后先跑 `agy usage --json` 与 Codex `/status` 的习惯；确保项目根目录已配 `.antigravityignore`，避免在 Google AI Pro 档频繁拉起大范围 `/swarm` 触发 AG-859 周池锁死；如遇紧急锁死，确认个人账号可临时切入桌面端 BYOK API Key 或直接切给 Codex 独立交付[11]。
5. **失败熔断演练**：确认每个子任务的自动修复重试上限锁死在 2 轮，防止主控与 Worker 陷入「改代码 → 测试失败 → 再改代码」的死循环烧穿 5 小时/周配额（这也是 OpenAI 官方警告无人值守开启自动 Review Gate 时最常见的风险）[80]。
6. **渐进演进，克制过度工程**：先稳定运行 **架构二（Antigravity + Codex + Luna/Hydrogen，$39.99/月起）** 一至两周；仅当你真实感受到双海外 5 小时窗口仍频繁吃紧、或中文/国内低延迟大吞吐需求凸显时，再按 Phase 2 启用 OpenCode 挂载火山方舟 Coding Plan 或 OpenCode Go（架构三）。能够长期稳定运行的多 Agent 体系，从来不是堆砌工具最多的一套，而是**状态最透明、写边界最清晰、失败最容易回滚**的那一套[94]。
#### 引用的著作

1. 分享一个自己写的Antigravity 插件：codex-worker-mcp。 - V2EX, <https://www.v2ex.com/t/1262441>
2. 让Gemini 当主控，让Codex 干活。 - V2EX, <https://www.v2ex.com/t/1260190>
3. An important update: Transitioning Gemini CLI to Antigravity CLI, <https://developers.googleblog.com/an-important-update-transitioning-gemini-cli-to-antigravity-cli/>
4. Codex MCP server removal | ChatGPT Learn, <https://learn.chatgpt.com/docs/mcp-server>
5. The best AI agent orchestration tools for coding in 2026 - crystl, <https://crystl.dev/blog/best-ai-agent-orchestration-tools/>
6. 9 Timeouts in Claude Code, Codex and Gemini CLI That Cut Long, <https://dev.to/gabrielanhaia/9-timeouts-in-claude-code-codex-and-gemini-cli-that-cut-long-test-runs-short-17eb>
7. Codex output schema returns valid JSON even when nothing was, <https://dplouffe.ca/2026/12/06/codex-output-schema/>
8. Gemini CLI vs. Claude Code: Differences and Use Cases (2026), <https://www.datacamp.com/blog/gemini-cli-vs-claude-code>
9. GitHub - google-gemini/gemini-cli: An open-source AI agent that, <https://github.com/google-gemini/gemini-cli>
10. Gemini CLI in 2026: Install, Access & Antigravity Switch - OpenAgents, <https://openagents.org/agents/gemini-cli>
11. Antigravity CLI: Google's agy Agent, Explained (2026) - AQ, <https://aq.dev/agents/antigravity/>
12. Gemini CLI setup | Pushary Agent Docs, <https://pushary.com/docs/agents/guides/gemini-cli>
13. Codex vs Gemini CLI vs Claude Code: 2026 comparison, <https://colombani.ai/en/blog/cli-agents-comparison-2026/>
14. codex exec: Codex CLI's non-interactive mode, flags and CI - Everpod, <https://everpod.ai/guides/codex-exec>
15. codex exec: all flags, --json, resume and CI - Lizard, <https://lizard.build/blog/codex-exec>
16. 13家国内Coding Plan 在售套餐详情与性价比对比（2026年3月） 原创, <https://blog.csdn.net/ddlx_csdn/article/details/159693616>
17. GitHub - miaocell/magpie-doubao-work-auth: 无需登录豆包客户端, <https://github.com/miaocell/magpie-doubao-work-auth>
18. Trae AI (2026): What It Is, Pricing, Models, Setup | Better Design, <https://better-design.com/blog/trae-ai>
19. 【产品建议】希望Trae CLI支持个人版套餐, <https://forum.trae.cn/t/topic/610101>
20. TRAE CLI模式什么时候上线个人版- 互动交流, <https://forum.trae.cn/t/topic/611100>
21. OpenAI Codex Pricing (2026): Plans, Usage Limits & API Costs, <https://replicas.dev/resources/codex-pricing>
22. unknown_url
23. OpenCode Cron Automation: Run AI Agents on a Schedule, <https://www.developersdigest.tech/blog/opencode-cron-automation-guide>
24. 国内AI Coding Plan 横向测评报告（2026年3月） - 为什么叫QQ？, <https://blog.lightnote.com.cn/china-ai-coding-plan-benchmark/>
25. deepseek-harness/packages/bundle/headless/README.md at master, <https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/bundle/headless/README.md>
26. GitHub - nickderobertis/oneharness: One CLI + Rust, Python and TS, <https://github.com/nickderobertis/oneharness>
27. Claude Code vs Codex in 2026 - Max Nardit, <https://max.nardit.com/articles/claude-code-vs-codex-division-of-labor>
28. Antigravity CLI in Claude Code and Codex: The Setup Google Allows, <https://omidsaffari.com/blog/antigravity-cli-claude-code>
29. Google Antigravity Pricing (2026): What Each Tier Costs - Emergent, <https://emergent.sh/learn/google-antigravity-pricing>
30. Gemini Pricing 2026: Plans, API & Workspace Cost Guide - Fello AI, <https://felloai.com/gemini-pricing/>
31. Gemini CLI Transitioning To Antigravity CLI - YouTube, <https://www.youtube.com/watch?v=V_MUkY-0sMM>
32. Antigravity MCP config: mcp_config.json path & setup - CodeGateway, <https://www.codegateway.dev/en/docs/antigravity-mcp>
33. Headless mode reference - Gemini CLI, <https://geminicli.com/docs/cli/headless/>
34. <https://parallelcode.app/blog/script-agent-cli-runs-in-git-worktrees/>
35. <https://parallelcode.app/blog/gemini-cli-headless-untrusted-directory/>
36. OpenAI Codex SDK Tutorial: Python and TypeScript (2026), <https://freakyjolly.com/codex-sdk-tutorial/>
37. Claude Code Headless Mode in Docker, Plus Codex and OpenCode, <https://camelai.com/blog/claude-code-headless-docker>
38. Codex pricing for teams: plans, limits and API costs - Moring AI, <https://www.moring.ai/blogs/codex-pricing-for-teams/>
39. Codex Exec --output-schema: JSON Reports | Parallel Code, <https://parallelcode.app/blog/codex-exec-output-schema-agent-report/>
40. Codex CLI Command-line Flags: All 136 (2026) - Developers Digest, <https://www.developersdigest.tech/reference/codex/cli-flags>
41. DeepSeek DSH Guide: Install, Presets, Cut the Token Bill - OrcaRouter, <https://www.orcarouter.ai/blog/deepseek-dsh-usage>
42. DeepSeek Harness (dsh) Install Plugin: Policy per Tool Call, <https://agenticcontrolplane.com/integrations/dsh>
43. DeepSeek Harness (dsh) explained: how it works and what it costs, <https://www.eesel.ai/blog/deepseek-harness>
44. DeepSeek Harness (dsh) with a local llama.cpp model - Jacar, <https://jacar.es/en/deepseek-harness-dsh-local-model/>
45. Aider vs OpenCode: Best Open-Source AI Coding CLI in 2027, <https://www.nxcode.io/resources/news/aider-vs-opencode-ai-coding-cli-2026>
46. Grok Build Alternatives with Custom Base URL (2026) - QCode.cc, <https://qcode.cc/en/grok-build-alternatives-custom-base-url-2026>
47. DeepSeek Harness alternatives: 8 coding agents to try in 2026, <https://www.eesel.ai/blog/deepseek-harness-alternatives>
48. 【2026 最新】Mac 上手OpenCode 完整安装指南（火山豆包+ 自定义, <https://blog.csdn.net/weixin_45921929/article/details/158883640>
49. DeepSeek in OpenCode: Setup Guide for V4 Pro & Flash (2026), <https://haimaker.ai/blog/deepseek-opencode-setup/>
50. open-design/docs/agent-adapters.md at main - nexu-io - GitHub, <https://github.com/nexu-io/open-design/blob/main/docs/agent-adapters.md>
51. opencode run returns Session not found in headless mode (v1.15.5, <https://github.com/anomalyco/opencode/issues/28407>
52. OpenCode Review 2026: Benchmarks, Safety & Rivals - Kingy AI, <https://kingy.ai/blog/opencode-review/>
53. 快速上手豆包CLI - 豆包工作帮助中心, <https://www.doubao.com/work/docs/zh-cn/articles/218099810377-cli-quick-start>
54. dsh-connect-doubao-macos - Effortful-lion - GitHub, <https://github.com/Effortful-lion/dsh-connect-doubao-macos>
55. dsh-connect-doubaowork - DeepSeek Harness 插件, <https://dsh.deepseek404.com/detail.php?id=Joseph2Young%2Fdsh-connect-doubaowork>
56. 豆包CLI – Paseo 插件, <https://paseo.sh/zh-CN/plugins/exposir/doubao-cli>
57. 豆包ACP 桥接- Plugins - Orca, <https://orca.dev/plugins/maolouis/orca-plugin-doubao>
58. What Is Trae Agent? AI Coding Agent Explained - Verdent Guides, <https://www.verdent.ai/guides/agents/what-is-trae-agent>
59. Trae CLI 设计工作流：搭配真实浏览器循环 - OpenDesign, <https://open-design.ai/zh/agents/trae-cli-design/>
60. 为什么企业版不给cli？ 还要旗舰版才能用？ 人家都是免费的, <https://forum.trae.cn/t/topic/602802>
61. 【爆款深度长文】Trae Agent 实战：用CLI 把AI 编程小助手接入, <https://blog.csdn.net/weixin_42599908/article/details/170851228>
62. <https://global.v2ex.com/t/1262987>
63. Antigravity CLI vs Gemini CLI — Google's Terminal Agents (2026), <https://1devtool.com/compare/antigravity-cli-vs-gemini-cli>
64. AgentTools/docs/mcp-clients.md at main - GitHub, <https://github.com/WolframResearch/AgentTools/blob/main/docs/mcp-clients.md>
65. Gemini CLI MCP Setup: settings.json and mcp add - eSEOspace, <https://eseospace.com/blog/gemini-cli-mcp-setup/>
66. 全球主流Coding Plan 价格与用量对比#981 - GitHub, <https://github.com/ikaijua/Awesome-AITools/discussions/981>
67. AI 编程套餐对比：价格、额度与工具支持 - DataLearnerAI, <https://www.datalearner.com/ai-models/coding-plans>
68. 分享一个自己写的Antigravity 插件：codex-worker-mcp。 - V2EX, <https://fast.v2ex.com/t/1262441>
69. codex-worker by WSDyi - Glama, <https://glama.ai/mcp/servers/WSDyi/codex-executor>
70. Codex Executor by aichixianluomao - Glama, <https://glama.ai/mcp/servers/aichixianluomao/codex-executor>
71. GitHub - BeehiveInnovations/pal-mcp-server, <https://github.com/BeehiveInnovations/pal-mcp-server>
72. clink.md - BeehiveInnovations/pal-mcp-server - GitHub, <https://github.com/BeehiveInnovations/pal-mcp-server/blob/main/docs/tools/clink.md>
73. Possible to use Opus with Codex as reviewer? - Reddit, <https://www.reddit.com/r/ClaudeCode/comments/1qss2r1/possible_to_use_opus_with_codex_as_reviewer/>
74. PAL MCP Server - explainx.ai, <https://explainx.ai/mcp-servers/pal-mcp-server>
75. pally-mcp-server/README.md at main - GitHub, <https://github.com/Shelpuk-AI-Technology-Consulting/pally-mcp-server/blob/main/README.md>
76. dsh-subagent-mcp by mbj733 - Glama, <https://glama.ai/mcp/servers/mbj733/dsh-subagent-mcp>
77. antigravity-mcp by houyhlouis - Glama, <https://glama.ai/mcp/servers/houyhlouis/antigravity-mcp>
78. fengshao1227/ccg-workflow: 多模型协作工作流引擎 — /ccg ... - GitHub, <https://github.com/fengshao1227/ccg-workflow>
79. CHANGELOG.md - fengshao1227/ccg-workflow - GitHub, <https://github.com/fengshao1227/ccg-workflow/blob/main/CHANGELOG.md>
80. README.md - fengshao1227/ccg-workflow - GitHub, <https://github.com/fengshao1227/ccg-workflow/blob/main/README.md>
81. All workflows - GitHub, <https://github.com/fengshao1227/ccg-workflow/actions>
82. myclaude/codeagent-wrapper/README.md at master - GitHub, <https://github.com/stellarlinkco/myclaude/blob/master/codeagent-wrapper/README.md>
83. myclaude/codeagent-wrapper/README_CN.md at master - GitHub, <https://github.com/stellarlinkco/myclaude/blob/master/codeagent-wrapper/README_CN.md>
84. SKILL.md: How to Write Agent Skills, With Examples (2026) - TypeFire, <https://typefire.app/blog/skill-md-agent-skills>
85. team-attention/agent-council: Multi-agent collaboration plugin for, <https://github.com/team-attention/agent-council>
86. claude-concilium by spyrae - Glama, <https://glama.ai/mcp/servers/spyrae/claude-concilium>
87. Mysti – Claude, Codex, and Gemini debate your code, then synthesize, <https://news.ycombinator.com/item?id=46365105>
88. GitHub - openai/codex-plugin-cc: Use Codex from Claude Code to, <https://github.com/openai/codex-plugin-cc>
89. The Claude Code Codex Plugin: Code Reviews Without Blind Spots, <https://www.nathanonn.com/codex-plugin-claude-code-review/>
90. CLI Agent Orchestrator - Open Source at AWS, <https://awslabs.github.io/cli-agent-orchestrator/docs/intro/>
91. Multi-Agent Coding Tools in 2026 - Parallel Code, <https://parallelcode.app/blog/multi-agent-coding-tools-2026/>
92. Gemini CLI --worktree: Run Parallel Sessions, <https://parallelcode.app/blog/gemini-cli-parallel-worktrees/>
93. deepseek-harness/packages/subagent/README.md at master, <https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/subagent/README.md>
94. Ruflo: Multi-Agent AI Orchestration for Claude Code & Codex, <https://www.scrapingbee.com/blog/ruflo-ai-agent-orchestration/>
95. OpenSpec vs Spec Kit: Lightweight vs Full Toolkit (2026), <https://codemyspec.com/blog/openspec-vs-spec-kit>
96. GitHub Spec Kit Review for Production Teams - Wavect, <https://wavect.io/blog/github-spec-kit-production-guide/>
97. Wisdom of Crowds for Your Codebase: Introducing the multi-llm Plugin, <https://beastlab.ai/blog/introducing-multi-llm.html>
98. Spec-Driven Development With AI: A Hands-on OpenSpec Guide, <https://realpython.com/sdd-openspec/>
99. <https://parallelcode.app/blog/claude-code-and-codex-together/>
100. "I've long preferred Claude Code over Codex or Gemini, because it, <https://www.reddit.com/r/accelerate/comments/1rw9tvw/ive_long_preferred_claude_code_over_codex_or/>
101. Claude Code vs. OpenAI Codex — which is more reliable ... - Reddit, <https://www.reddit.com/r/ClaudeAI/comments/1ybp31g/claude_code_vs_openai_codex_which_is_more/>
102. <https://parallelcode.app/blog/racing-ai-agents-same-task/>
103. How to Link Claude Code with Codex and Provide Specifications for, <https://note.com/smart_eight/n/na8df70fb95d3?hl=en>
104. <https://www.termdock.com/en/blog/git-worktree-conflicts-ai-agents>
105. OpenAI Codex CLI Cheatsheet (2026) | AI Developer Toolkit, <https://developertoolkit.ai/en/cheatsheets/codex/>
106. [feat] 是否可以支持一下DeepSeek？ · Issue #164 - GitHub, <https://github.com/fengshao1227/ccg-workflow/issues/164>
107. Gemini Pricing: Every Plan, API Rate, and Workspace Cost - Lindy, <https://www.lindy.ai/blog/gemini-pricing>
108. Codex Exec: Automate Deployment Checks from the Terminal, <https://medium.com/@yura_build/codex-exec-automate-deployment-checks-from-the-terminal-c1d97d7a2247>
109. FunnyAI GPU Dev 执行环境全面审计与TRAE CLI 过渡方案, <https://www.funnyai.com/office/view_pdf_html.php?id=1233>
110. MCP servers with Gemini CLI, <https://geminicli.com/docs/tools/mcp-server/>
111. Hooks reference | Gemini CLI, <https://geminicli.com/docs/hooks/reference/>
112. Azure Functions MCP Extension: What's New at Build 2026, <https://devblogs.microsoft.com/azure-sdk/functions-mcp-updates-build-2026/>
113. Building Reliable MCP Servers: Handling Async Events ... - Hookdeck, <https://hookdeck.com/blog/mcp-event-gateway>
114. Parallel Coding Agents and Duplicate MCP Servers, <https://parallelcode.app/blog/limit-mcp-servers-parallel-agents/>
115. Codex exec --output-schema: model-dependent failures ... - GitHub, <https://github.com/openai/codex/issues/54285>
116. Claude Code and AGENTS.md: how AI agent instruction files work, <https://www.eesel.ai/blog/claude-code-agents-md>
117. AGENTS.md: Guide, Risks and Security - NeuralTrust, <https://neuraltrust.ai/blog/agents-md>
118. CLAUDE.md vs AGENTS.md vs Cursor Rules: 2026 Comparison, <https://getunblocked.com/blog/claude-md-vs-agents-md-vs-cursor-rules/>
119. AGENTS.md Guide 2026: Tool Support, Claude Code, Caveats, <https://codersera.com/blog/agents-md-complete-guide-2026/>
120. Provide context with GEMINI.md files - GitHub, <https://github.com/google-gemini/gemini-cli/blob/main/docs/cli/gemini-md.md>
121. Standardize project context with AGENTS.md and Agent Skills, <https://developers.redhat.com/articles/2026/07/27/standardize-project-context-agentsmd-and-agent-skills>
122. Your agent's context is a junk drawer | Augment Code, <https://www.augmentcode.com/blog/your-agents-context-is-a-junk-drawer>
123. Sandbox-denied operation can run through an MCP tool's remote, <https://github.com/openai/codex/issues/32919>
124. MCP Servers for Claude Code & Codex: Setup Guide 2026, <https://qcode.cc/en/mcp-servers-coding-agents-guide>
125. Run Codex Automatically Without Approval Prompts - AI IDE List, <https://aiidelist.com/blog/run-codex-without-approval-prompts>
126. GitHub - rooftop-Owl/oh-my-opencode: The Best Agent Harness, <https://github.com/rooftop-Owl/oh-my-opencode>
127. Oh My OpenCode Setup Guide: Mastering the Terminal AI Coding, <https://rhcwlq89.github.io/en/blog/oh-my-opencode-guide/>
128. DeepSeek Pricing (Sep 2026): V4.1 Flash & V4 Pro API Rates, <https://justinmckelvey.com/blog/deepseek-pricing>
129. DeepSeek API Pricing 2026: Token Costs for Flash and Pro, <https://deepseekv4pro.com/deepseek-api-pricing>
130. 豆包Seed 2.1 Pro：能力、价格与版本边界 - Tabbit, <https://go.tabbit.ai/blog/doubao-seed-2-1-pro/zh-cn>
131. 解析Doubao-Seed-Code：架构、能力与性能基准测试, <https://developer.volcengine.com/articles/7575435544278499355>
132. Codex Usage Limits (December 2026): Plus ≈ 6.4M Tokens ($53), <https://wokey.ai/codex-usage-limits>
133. Gemini API Pricing 2026: Every Model + the Jan 1 Increase, <https://justinmckelvey.com/blog/gemini-api-pricing>
134. Antigravity CLI (agy): Commands, Modes, and Auto-Approve, <https://www.aibuilderclub.com/blog/antigravity-cli-guide>
135. ChatGPT Usage Limits 2026: Plus, Pro & Business Explained, <https://justinmckelvey.com/blog/chatgpt-usage-limits>
136. Models & Pricing - DeepSeek API Docs, <https://api-docs.deepseek.com/quick_start/pricing/>
137. DeepSeek just massively increased their API prices ... - Reddit, <https://www.reddit.com/r/DeepSeek/comments/1vn81do/deepseek_just_massively_increased_their_api/>
138. Blog & Insights | SeedVision, <https://www.seedvision.fr/en/blog>
139. Headless mode - Google Antigravity Docs, <https://antigravity.google/docs/cli/headless/>
140. Codex Exec: Run OpenAI Codex Safely from the Terminal - DeployHQ, <https://www.deployhq.com/blog/codex-exec-terminal-guide>
141. new-cli-onboarding.md - GitHub, <https://github.com/SuperWheel/dsh-cliworker-now/blob/main/doc/knowledge/cli-integration/new-cli-onboarding.md>
142. [Bug] run_shell_command returns garbled Chinese text for ... - GitHub, <https://github.com/google-gemini/gemini-cli/issues/20661>
143. Getting started with Google Antigravity CLI and CircleCI, <https://circleci.com/blog/getting-started-with-antigravity-cli-and-circleci/>
144. Releases · fengshao1227/ccg-workflow - GitHub, <https://github.com/fengshao1227/ccg-workflow/releases>
145. OpenCode with TrustedRouter: API key, models and config, <https://trustedrouter.com/docs/opencode>
146. DeepSeek API Pricing 2026: Official Prices and HIPS Rates, <https://hips.com/inference/models/deepseek/pricing>
147. 豆包Seed 2.0 深度评测：跑分对比+ 价格分析（vs GPT-5.2, <https://evolink.ai/zh/blog/doubao-seed-2-0-review-benchmarks-pricing>
148. Agent skills | Google Antigravity Docs, <https://antigravity.google/docs/skills/>
149. Codex Usage Limits and Pricing in 2026: Pro 100, Pro 200, Pro 500, <https://www.developersdigest.tech/blog/codex-usage-limits-pricing-2026>

#### 2026 年 12 月核验补充来源
150. Google Antigravity Features, `/swarm`, Subagents & Changelog (Nov–Dec 2026), <https://antigravity.google/docs/features.md> & <https://antigravity.google/docs/changelog.md>
151. Google Antigravity Python SDK (`google-antigravity`, `beta.workflows`), <https://github.com/google-antigravity/antigravity-sdk-python>
152. Gemini 4 Carbon / Hydrogen / Neon & Orchestrator Official Announcements (Nov 2026), <https://blog.google/> & <https://ai.google.dev/pricing>
153. Agent Client Protocol (ACP) Specification, <https://agentclientprotocol.com/>
154. Antigravity 2.0 v2.38–v2.39 BYOK & Remote Swarm Updates (Nov–Dec 2026), <https://gradually.ai/> & <https://toolcolumn.com/>
155. Antigravity ToS Clause 6 Decoupling Update (Dec 1, 2026), <https://getneotiler.com/>
156. OpenAI Codex CLI v0.174.0 Release Notes & Approval Policy Fix (Dec 4, 2026), <https://codex-pulse.com/> & <https://redreamality.com/>
157. Antigravity Swarm Coordination & Orchestrator Cache Telemetry (Q4 2026), <https://aiplandiff.com/>
158. `mumo-antigravity` Multi-Model Extension for Antigravity, <https://mumo.chat/>
