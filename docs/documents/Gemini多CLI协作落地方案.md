# Gemini 主控的多 Agent 协作落地架构与实战蓝图

你设想的「**单窗口只与 Gemini 对话，由 Gemini 并行拉起 Codex 出双方案、合并评判并交由你敲定，再拆解任务派发给 Codex 与 DeepSeek/豆包 CLI 执行**」的工作流，在 2026 年底的工程生态下**完全可行，且已有多个社区开源项目跑通了相似路径**[1]。但要让这套流程从「能跑通」进化到「日常稳定运行、不假死、不覆盖代码、不爆配额」，必须在架构中补齐**异步作业句柄、Git Worktree 写隔离、分歧显性化评审与确定性验收门禁**四个核心组件，并避开 2026 年下半年发生的三大底层破坏性变更[3]。

截至 2026 年 12 月，全网许多早期多 Agent 教程已经失效，部署前必须先对齐三项关键变化：第一，Google 已于 2026 年 6 月 18 日停服旧版开源 Gemini CLI 的个人免费与 Google One 通道，主控终端已转向 Go 重写的 **Antigravity CLI（**agy**）**，旧版 gemini 命令主要保留给企业 Gemini Code Assist 与付费 Gemini API/Vertex AI 用户[8]；第二，OpenAI 已于 2026 年 9 月 5 日彻底移除原生 codex mcp-server 命令并在 0.172+ 版本中废止 --full-auto 参数，如今调度 Codex 的生产级合规通道是 codex exec --sandbox workspace-write（codex app-server 仍标记为实验性、不建议直接用于生产）[4]；第三，字节系编程 CLI 存在明显分化——商业版 TRAE CLI 截至 2026 年 12 月仍仅限企业账号登录（个人 Pro+ 暂无法使用），个人可用的官方通道是 @bytedance/doubao-cli（doubao -p）或借助 **火山方舟 Coding Plan** 接入 OpenCode[16]。

综合全网同类实践审计与 2026 年 12 月定价模型测算，本文提供两条可立即落地的演进路线：**路线 A（30 分钟极简稳健版：Antigravity/Gemini + Codex 双雄）**，利用零依赖本地异步 MCP 插件把重度编码交给 Codex GPT-6.2 Sol/Astra，简单任务直接切给同家族轻量模型 GPT-6 Luna（按 API 基准测算单次成本相对 Sol 降幅达 94.7%）或主控 Flash 子 Agent，运维面最小[1]；**路线 B（1 小时全栈弹性版：Antigravity/Gemini + Codex + DeepSeek/豆包）**，在路线 A 基础上挂载 OpenCode（或原生 dsh + doubao）工兵层对接 DeepSeek V4.1 Flash 与火山方舟 Doubao-Seed-Code，在保护 Codex 5 小时/周核心额度的同时兼顾国内直连延迟与中文任务性价比[22]。

## 一、2026 年底四大 CLI 底座现状与避坑前置审计

在编排多 Agent 之前，先摸清每个底层 CLI 在 2026 年 12 月的真实版本接口与无头（Headless）运行边界至关重要。多 Agent 协作最常见的故障并非模型推理失误，而是主控 Agent 拼出了已废弃的参数，或者调用了一个在非交互模式下无限等待人工确认的进程[15]。

| **目标角色** | **推荐 CLI 与版本基准** | **适用账号 / 计费模式** | **标准非交互（Headless）调用接口** | **2026 年底关键变更与落地避坑点** |
| --- | --- | --- | --- | --- |
| **主控编排层**（个人/Pro/Ultra） | **Antigravity CLI** (agy, v1.5.22–1.5.28+)[11] | 免费预览 / Google AI Pro ($19.99/月) / Ultra ($99.99–$199.99/月)[29] | agy -p "..." --output-format json\|stream-json；支持 agy acp 与 agy usage[11] | 闭源 Go 单文件；MCP 配置迁至 ~/.gemini/config/mcp_config.json 与 .agents/mcp_config.json，远程键名改为 serverUrl；Skills 迁至 .agents/skills/；无固定日次数，改按 5 小时+周算力池限流（免费版仅按周重置）[11] |
| **主控编排层**（企业/纯 API） | **Gemini CLI** (gemini, v0.72.0)[10] | Gemini Code Assist Standard/Enterprise 或付费 Gemini API / Vertex AI[9] | gemini -p "..." --output-format json\|stream-json --approval-mode auto_edit[33] | Apache-2.0 开源；个人免费通道已于 2026-06-18 关停；新建 Git Worktree 中运行无头模式会触发 FatalUntrustedWorkspaceError，需传 --skip-trust 或环境变量[8] |
| **重度编码主力** | **OpenAI Codex CLI** (codex, v0.172–0.174)[7] | ChatGPT Plus ($20/月) / Pro ($100–$500/月) 或 CODEX_API_KEY[21] | 只读：codex exec --sandbox read-only --json -o out.md "..."<br>改代码：codex exec --sandbox workspace-write --json "..."[14] | **2026-09-05 已移除** codex mcp-server；--full-auto **与** exec -a **已移除报错**；exec 审批固定为 never（除非加 --approve-for-me），但默认沙箱在不同配置下可能漂移，务必显式传 --sandbox；支持 --worktree 与 codex exec resume[4] |
| **轻量工兵（DeepSeek 官方）** | **DeepSeek Harness** (dsh, v0.2.x-rc)[41] | MIT 开源免费，仅付 DeepSeek API Token 费（或接任意 OpenAI 兼容端点）[41] | dsh --profile headless --json "task"（支持 stdin 管道与 --session-id）[25] | **强依赖 Node.js ≥ 24.9.0**；处于开发者预览期，破坏性更新频繁；无终端 TUI（仅 Web/Desktop/Headless/SDK/ACP）；headless profile 默认不读 GUI 凭据库，需通过环境变量或 .env 提供 DEEPSEEK_API_KEY[25] |
| **轻量工兵（多模型统一壳，推荐）** | **OpenCode** (opencode, v2.4.x / v1.19.x)[45] | MIT 开源免费，直连 DeepSeek API、火山方舟或 OpenCode Go ($10/月)[45] | opencode run --model <provider>/<model> --format json（stdin 传 Prompt；v2 支持 -w worktree）[23] | 社区成熟度高（约 23 万 GitHub Stars）；一套配置同时驱动 **DeepSeek V4** 与 **火山方舟豆包**；默认权限偏宽松需手工加固；Windows 下 v1.15.5 曾有 Session not found 无头 Bug，建议升级至 v2.4+ 或运行在 Linux/WSL2；旧名 deepseek-chat 已于 2026-07 停用[45] |
| **轻量工兵（豆包官方 CLI）** | **豆包 CLI** (@bytedance/doubao-cli)[17] | 字节官方账号与积分体系，扫码登录 (doubao login)[17] | doubao -p "..." --output-format stream-json（亦提供 ACP 服务）[55] | 单次无头模式与逐行 NDJSON 输出已获多个社区连接器验证，但公开完整 CLI 参数文档较简略（落地前请本地运行 doubao --help 核实）；登录态依赖 App 扫码与本地续期，无人值守稳定性弱于 API 通道[17] |
| **避坑项（字节 TRAE）** | **TRAE 商业版 CLI** vs 开源 trae-agent[18] | 商业版仅企业账号；开源 trae-agent 自配 API Key[20] | 开源版：trae-cli run "..."[58] | **截至 2026 年 12 月，TRAE 商业版 CLI 仍未向个人 Pro+ 开放**；个人用户切勿把「豆包 CLI」与「TRAE 企业 CLI」混淆[18] |

关于主控端选型，合规性与延续性需要一并考量。若你作为个人开发者使用免费预览或 Google AI Pro/Ultra 订阅，应当直接将 agy**（Antigravity CLI）** 作为主控终端——它原生支持 Gemini 4 Neon/Hydrogen 模型与并行 Subagents，且据 2026 年 12 月开发者对 Google 使用条款的公开核查，通过官方无头模式（agy -p）或标准 ACP（agy acp）进行跨脚手架调用与子 Agent 协作属于明确允许的使用范围，禁止的只是第三方工具直接劫持或复用 Antigravity OAuth 令牌本身[11]。反之，若你在企业 GCP / Gemini Code Assist 环境中或需要 Apache-2.0 源码完全自托管，则沿用 gemini CLI，本文后续的 MCP、Skill 与 Worktree 方案对两者核心逻辑完全通用，仅配置文件路径和超时键名有别[10]。

针对「简单任务交由 DeepSeek 和豆包 CLI 完成」这一需求，工程上最省心的折中方案是**优先使用** OpenCode **统一挂载「DeepSeek 官方 API + 火山方舟（豆包 Seed-Code / Coding Plan）」**，仅当你希望直接消耗豆包 App 个人积分时再额外接入 @bytedance/doubao-cli[17]。火山方舟 Coding Plan（Lite 档 ¥40/月，Pro 档 ¥200/月，注：存在 5 小时/周/月请求次数上限及每日限量放库存情况，以控制台实时规则为准）在同一个 API 网关下聚合了 Doubao-Seed-2.1-Pro、Doubao-Seed-Code 与 DeepSeek V4 系列模型[16]。用单一无头 Runner 承接两大国产模型，意味着只需维护一套 CLI 参数解析、一套超时逻辑与一套权限规则，运维复杂度直接减半。

## 二、全网同类与相似多 Agent 协作方案深度调研

围绕「单主控编排外部 CLI、双方案交叉评审、后台派工写代码」这一命题，2025 至 2026 年底全球开源社区与中文开发者社区（GitHub、V2EX、AWS Labs、OpenAI）已经沉淀出四类代表性范式。梳理各派架构的优劣边界，能让你直接复用成熟积木而非从零试错。

### 范式一：单主控 + 本地 MCP Worker 桥接（最契合你的单窗口假想）

这一范式完整保留了你在 Gemini/Antigravity 中的对话体验，通过纯本地 stdio MCP Server 把其他 CLI 包装成主控可调用的工具，既免去手动切窗口复制粘贴，又完全绕开第三方反代账号风控[1]。中文开发者社区中，juvnox/codex-worker-mcp（2026 年底 V2EX 开源）几乎精确对应你的设想：它以 Antigravity（Gemini）负责沟通、规划与编排，在本地零依赖（纯 Python 3.11+）调用已登录的 codex exec，支持**单任务异步派发、最多 100 项并发批处理、共享验收命令**，并内置了 worker**（编码）、**explorer**（只读探索）、**reviewer**（代码审查）** 三条角色通道[1]。在此基础上更进一步的是 WSDyi/codex-executor 及其演进版 aichixianluomao/codex-executor（v2.0）：它原生提供 Antigravity plugin.json 与可视化 MCP App 侧边栏，支持按 job_id 异步启停、基于 thread_id 追加指令（follow-up）、热切换模型与推理强度（reasoning_effort）、监控 Codex 5 小时/7 天剩余配额，以及按目录隔离 Prompt Cache 通道[69]。

同类开源项目还有 Aias00/agent-task-orchestrator（ATO，2026 年 11 月 V2EX 开源），其「Gemini 主控派工 + Codex Worker 后台推进 + 开发者继续讨论下一个想法」的交互理念与你高度重合，但社区审计指出当前仓库偏重（近 200 个 Python 脚本且门禁环节繁多），尚处精简优化阶段[2]。老牌通用多模型编排 MCP BeehiveInnovations/pal-mcp-server（超过 11,000 GitHub Stars）则提供了多模型辩论工具 consensus 与 CLI 桥接工具 clink，支持以 planner/codereviewer 角色隔离拉起外部 CLI，并通过 continuation_id 维持多轮会话，也可在 conf/cli_clients/ 下扩展自定义 CLI[71]；但落地时必须修改其内置 codex.json 预设中过于宽泛的 --dangerously-bypass-approvals-and-sandbox 参数，并将客户端工具超时提高至 500 秒以上[72]。此外，2026 年底涌现的 ACP/Broker 桥接族（如 ummmme/acp-session-bridge、houyhlouis/antigravity-mcp、mbj733/dsh-subagent-mcp）虽然大多以 Claude Code 或 Codex 为宿主反向调用 agy 或 dsh，但它们沉淀出的**跨天会话绑定、防模型静默降级校验、发送前上下文预览与后台 SQLite 持久化进程**四项机制极具参考价值[62]。

### 范式二：统一 CLI 包装器 + Skill/Hook 工作流引擎（跨多模型最高稳定度）

当需要同时编排 3–4 家不同厂商的 CLI 时，同时维护多个异构 MCP Server 往往会引发超时与进程泄漏。另一派高活跃度方案选择在主控端仅保留轻量的 SKILL.md 状态机，由一个跨平台 CLI 包装器统一调度所有外部模型。其中代表作是持续迭代至 2026 年 11 月（v3.7.6）的 fengshao1227/ccg-workflow 及其底层 Go 二进制 codeagent-wrapper（源自 stellarlinkco/myclaude）：它已于 v3.1.0 原生集成 Antigravity（agy）后端，同时支持 Codex、Claude Code 与 OpenCode（含 DeepSeek），并推出 DeepSeek Harness 原生版本 dsh-ccg[78]。codeagent-wrapper 一次性攻克了多 CLI 协作的四大底层顽疾——自动走 stdin/HEREDOC 规避长 Prompt 与中文引号转义崩溃、内置 --parallel 支持带 dependencies 依赖图的并发任务调度、内置 --worktree 隔离代码目录，以及并发上限控制（ccg-workflow 默认 4 路防护，独立版 codeagent-wrapper 默认 10 路）与连续失败熔断（默认 3 次）[80]。即便你不想把主控换成 Claude Code，也可以直接复用 codeagent-wrapper 二进制并将其编排逻辑移植为 Antigravity CLI 的 SKILL.md[78]。

聚焦「双方案讨论与对抗审查」前半段的专项开源项目则包括 team-attention/agent-council、Mysti 与 spyrae/claude-concilium[85]。agent-council 将多模型协商标准化为三阶段（并行采集独立观点 → 格式化汇总展示 → 主控作为 Chairman 综合裁定）；OpenAI 官方于 2026 年 3 月发布的 openai/codex-plugin-cc 则进一步确立了两项行业范式：一是将常规代码审查与专门挑战架构假设、权衡和竞态风险的**对抗式审查（**/codex:adversarial-review**）区分开来；二是由开发者实践总结出的主控过滤层（Validation Filter）**——主控结合全仓上下文过滤外部评审意见，自动消化确定性修复，只把真正需要架构权衡的分歧提炼成选项交给人来拍板[88]。

### 范式三与范式四：独立编排监督台与规范驱动状态机

如果单窗口文本回报不足以让你安心监控多个并发工兵，社区还提供了两类互补基础设施。在运行时监督层，AWS 开源的 CLI Agent Orchestrator**（CAO）** 为每个 Agent 分配独立的 tmux 窗口，原生支持 antigravity_cli、codex、opencode_cli 等 10 种 CLI，并通过内置 MCP 向主控（Conductor）暴露 handoff（同步交接）、assign（异步派发）与 send_message（跨窗口通信）三种编排原语[90]；图形化与 TUI 监督台则有开源免费的 Parallel Code（macOS/Linux，Diff 优先的并行 Worktree 管理台）与 Claude Squad（tmux + Worktree 终端多窗）[91]。需要避坑的是 Vibe Kanban：尽管它拥有约 28,000 Stars 且支持 Windows 看板视图，但其开发公司 Bloop 已于 2026 年 4 月关闭，项目经历近五个月停更后虽于秋季恢复零星社区提交，README 仍挂着「sunsetting」提示，不宜作为长期核心依赖[5]。此外，**DeepSeek Harness（**dsh**）** 也支持通过第一方插件反向调度 Codex（经由 app-server）与 Claude Code，其 dsh-ccg 扩展提出的 **Model Panels** 原则尤为精辟——*「不投票、不取平均，模型间的分歧本身就是最有价值的发现」*[43]。

在跨会话状态持久化层，多 Agent 流水线最怕长对话压缩后丢失需求边界[78]。2026 年底主流的规范驱动开发（SDD）工具形成两强格局：OpenSpec**（v2.3.0，MIT）** 以轻量化 Delta 变更模型著称（据 Augment Code 2026 年 3 月横向测评每次变更约 250 行文档），原生兼容 .agents/skills/，最契合已有代码库的日常迭代；GitHub Spec Kit**（v1.4.8，MIT）** 面向从零起步的重型规范流水线（同口径每次变更约 800 行，据第三方博客对 v1.4.7 统计仅技能指令模板每次就消耗 12,216–27,988 Token），用于个人高频迭代往往偏重[95]。不过必须牢记一个关键限制：**无论 OpenSpec 还是 Spec Kit，都不负责验证代码是否真的实现了规范——最终真相只能由自动化测试与 Diff 审查提供**[95]。

| **代表方案** | **架构类型** | **对 Gemini/agy 主控友好度** | **异步防超时** | **多模型并发与 Worktree 隔离** | **核心优势与主要短板** |
| --- | --- | --- | --- | --- | --- |
| codex-worker-mcp[1] | 本地 MCP（纯 Python 零依赖） | **极高**（专为 Antigravity 打造） | **原生异步** + 百项批处理 | 内置三角色通道；需配合 Worktree 规则 | 最贴合「Antigravity 规划 + Codex 编码」；原生仅接 Codex，DeepSeek/豆包需另配[1] |
| codex-executor v2.0[70] | 本地 MCP + Antigravity 插件 | **极高**（含原生 plugin.json） | **原生异步** + thread_id 续写 | 带缓存通道、额度追踪与监控侧栏 | 可观测性最佳，直观监控 Codex 5h/7d 配额；同样专注 Codex 单一 Worker[70] |
| codeagent-wrapper (ccg-workflow)[80] | Go 统一 CLI 包装器 + Skill | **高**（主控调 Shell 即可） | 支持 DAG 并发 + 熔断保护 | **原生** --parallel **与** --worktree | 一套入口统管 codex / gemini / opencode（DeepSeek/豆包），无 MCP 协议兼容烦恼；缺少内置可视化 UI[82] |
| pal-mcp-server **(**clink**)**[71] | 本地 MCP 通用桥接 | **高**（标准 stdio MCP） | 偏同步阻塞（需改大超时） | 支持角色隔离与 continuation_id | 兼具多模型 API 辩论与 CLI 桥接，扩展新 CLI 只需加配置；默认预设权限过宽需手工收紧[72] |
| AWS CAO[90] | tmux 多窗口 + MCP Server | **高**（原生支持 antigravity_cli） | **原生** assign **异步** | 天然终端隔离，可随时切入围观 | 过程完全透明、支持定时流；强依赖 tmux（Windows 需跑在 WSL2）[90] |
| ATO **(**agent-task-orchestrator**)**[2] | 独立任务编排框架 | **高**（原生 Gemini 主控） | **原生后台派工** | 屏蔽异构差异、专注长链路任务 | 理念最贴近单窗口持续对话；当前体量偏重（近 200 脚本），仍在精简迭代[2] |
| Parallel Code **/** Claude Squad[91] | 桌面 / TUI 并行监督台 | 中（需人机在面板切换） | 进程级独立运行 | **顶级 Worktree 管理与 Diff 审查** | 人类监督多分支改代码最顺手；偏「人控多 Agent」，弱于「人只与 Gemini 对话」[91] |

## 三、可快速落地的目标架构设计（单窗口主控 + 四阶段闭环）

综合上述社区经验，最不易翻车的架构并不是引入一个庞大的黑盒框架，而是构建 **「瘦主控 + 仓库内文件状态机 + 异步执行适配器 + Worktree 写隔离」** 的四层松耦合体系[1]。你始终只打开一个 Antigravity CLI（agy）或 Gemini CLI 会话，主控通过 .agents/skills/ 里的作业剧本（SKILL.md），经由本地异步 MCP 或统一 CLI 包装器调度后方的 Codex、DeepSeek 与豆包工兵[1]。

![单窗口主控 + 四阶段闭环多 Agent 协作架构图](../images/fig1_architecture.png)

这套流水线能长期稳定运转，关键在于每个阶段都针对真实的多 Agent 失效模式设置了明确约束。

### 阶段一：盲态双方案并行生成（防锚定与防无效冗余）

需求到来后，切忌让 Gemini 先写完一套完整方案再丢给 Codex「提修改建议」——那样 Codex 极易受到首份草稿锚定，沦为礼貌附和。正确做法是由主控先把需求收敛成简短客观的 01-brief.md（目标、入口文件、非功能约束、禁止修改范围），随后**同时并发**拉起两路互不可见的只读分析：主控自身撰写 02-plan-gemini.md，同时经由异步 MCP 或脚本以严格只读沙箱调用 codex exec --sandbox read-only -o .ai-workflow/<id>/02-plan-codex.md[14]。把 Codex 锁定在 read-only 沙箱中（Linux 底层基于 bubblewrap），既能让它自由检索代码库和核对接口调用链，又从操作系统层面杜绝它在规划期修改任何文件[15]。

需要客观校准的是，跨模型协作并非「模型越多就必然越好」。一方面，一则开发者社区盲测报告（非同行评审基准）显示，让 Claude Code、Codex 与 Gemini 盲审同一批代码时，140 个经证实的问题里仅有 6 个被三者共同命中，印证了不同模型家族在盲区发现上存在显著互补[100]；但另一方面，Hacker News 讨论与社区基于 ReviewBench（25 个真实 PR 样本）的对照测试也指出，无条件叠加第二个模型并不总能提升召回率，评审方向性很关键，且未经筛选的交叉意见可能引入噪音甚至把原本正确的代码改坏[87]。因此，**将双模型并行集中在高杠杆的「架构方案阶段」且仅针对复杂/模糊需求触发，对简单明确的小改动直接跳过双方案**，才是最理性的投入产出比[27]。

### 阶段二：对抗式评判合并与「人类硬卡点」（克制自我偏好偏差）

当两份方案分别落盘后，直接让 Gemini 合并评判会遭遇「自我偏好偏差」——主控容易高估自己起草的思路，把 Codex 提出的关键边界风险轻描淡写地带过[103]。借鉴 dsh-ccg 的「分歧即发现」与对抗式评审实践，主控 Skill 必须强制 03-merged-spec.md 包含四项固定结构，缺一不可[80]：

1. **高置信共识基线**：双方独立推导出的共同修改路径与架构约定；
2. **核心分歧对照矩阵**：以表格并列 Gemini 与 Codex 在所有非平凡决策上的分歧（数据结构、状态流、并发锁、依赖选型等）及各自代价，禁止和稀泥；
3. **强制盲区自省**：专门列出「Codex 指出但 Gemini 原方案遗漏的既有代码耦合点、异常路径或回滚隐患」；
4. [需人类拍板] **清单**：把所有涉及产品或架构权衡的选择题压缩为 2–5 项带推荐理由的短提问。
主控输出 03-merged-spec.md 摘要后**强制结束当前回合，不得继续写代码**，等你明确回复拍板（例如「分歧 1 选 Codex，分歧 2 选 Gemini，开始拆解派工」）后才解锁阶段三。这一硬卡点把你的注意力精准聚焦在高价值架构决策上，同时大幅降低方向走偏后的返工成本[2]。

### 阶段三：分层任务拆解与并发 Worktree 派工

获得你的确认后，Gemini 将最终定稿拆分为结构化任务表 04-tasks.json，每个原子任务强制声明 task_id、tier（core 或 simple）、worker、owned_paths（独占写入路径）、depends_on（依赖项）与 verify_cmd（确定性验收命令）[99]。所有会修改共享热点文件（如路由注册表、数据库迁移脚本、package.json）的工作必须归入单一串行任务，严禁并行写入同一文件[104]。

任务分流基于清晰的能力边界而非黑盒猜测：core 档交由 **Codex Worker**（日常主力 gpt-6.2-sol，极复杂跨模块疑难切换 gpt-6.2-astra），专注核心业务逻辑、多文件重构、状态机、并发与安全敏感代码[1]；simple 档交由 **DeepSeek / 豆包 Worker**（若仅采用双雄方案，则切给 gpt-6-luna 或 Antigravity 内建 Flash 子 Agent），承接单文件或弱耦合的确定性工作，例如补全单元测试、DTO/Schema 定义、独立 CRUD、日志埋点、工具脚本与文档更新[21]。任何并行执行的写入任务，都由调度层从同一已提交的基线 Commit 分配至独立的 **Git Worktree**（如 ../agent-runs/wt-<task_id>），并在任务 Prompt 中明确禁止 Worker 执行 git push 或修改 owned_paths 以外的文件[34]。

### 阶段四：确定性验收、选择性复核与顺序合入

后台任务回报完成后，主控严格遵循一条工程铁律：**绝不轻信任何 Worker 自称的「已完成」**[7]。主控对每个 Worktree 依次执行三步机械核验：先检查退出码与 JSONL 事件流确认无静默失败，再用 git diff --name-only 检查改动未越界，随后在该 Worktree 内真实运行 verify_cmd（类型检查、Lint、单测）[34]。若验证失败，主控将确切报错日志回传给原 Worker 做定向修复（强设上限最多 2 轮，超过则升级交由 Codex 处理或汇报人类介入，防止无限循环烧干额度）[80]。仅对高风险 core 改动按需触发一次只读交叉 Diff 复核，随后按依赖拓扑**逐个**合入集成主分支，每合并一个分支即跑一次集成测试，全部通过后用 git worktree remove 彻底清理临时工作树[34]。

## 四、稳定运行的五大核心工程机制（从「能跑通」到「不翻车」）

不少开发者自行拼接几行脚本后，第一天就会碰到「跑一半被掐断」「退出码 0 却什么都没改」「并发改出满屏冲突」等问题。要达到日常可用的稳定度，以下五项底层工程机制缺一不可。

### 机制一：用「异步作业句柄」攻克致命的默认超时与静默强杀

切勿让 Gemini 通过同步工具调用死等 Codex 写完复杂代码。主流 CLI 与 MCP 的默认超时阈值远低于真实多文件任务的运行耗时，且计时口径存在反直觉差异[6]。

![主流 CLI 默认超时上限与真实编码任务耗时对比图](../images/fig2_timeouts.png)

真实工程日志反复印证了这一风险：单次 OpenCode 无头编码任务耗时 6.5 分钟（390 秒）、一次多文件侧边栏重构耗时 8 分 45 秒（525 秒）均属常态，ccg-workflow 也在 2026 年 11 月通过 PR #173 专门修复了 5 分钟强杀后端调用的线上故障[81]。更隐蔽的陷阱在于 **Gemini CLI 的** tools.shell.inactivityTimeout**（默认 300 秒）统计的是「无标准输出的静默时长」而非总运行时间**，只要子进程开启了输出缓冲或长时间深度推理，就会在 5 分钟整被静默掐断；而且在同一份 settings.json 中，Shell 超时单位是秒，而 MCP（默认 600,000）与 Hook（默认 60,000）单位却是毫秒，极易配错[6]。

落地解法是彻底转向 **异步作业句柄模式**（与 MCP 规范 SEP-1686 的 Tasks 异步原语思路一致）：通过 codex-worker-mcp、codex-executor 或轻量后台派工脚本，把长任务拆为「毫秒级提交返回 job_id / pid → 主控定期轮询 status → 完成后读取结果文件」三个短平快调用，既彻底消灭超时，也不阻塞你的主对话窗口[1]。同时，在 Antigravity 的 mcp_config.json 中可为慢速 MCP 显式设置 "timeoutSeconds": 900（官方文档指出正数同时覆盖连接与单次调用超时，负数则禁用两者超时）[32]。

### 机制二：Git Worktree 写隔离与六大并发冲突治理

任何两个会修改源码的 Agent 绝不能共享同一工作目录[5]。Git Worktree 是本地并行的标准底座，但在多 Agent 自动化脚本中必须提前封堵六个高频冲突点：

1. **新建 Worktree 触发目录信任报错**：Gemini CLI 按绝对路径校验工作区信任，信任主仓库并不自动覆盖同级目录新建的 Worktree；无头模式（-p）下无法交互确认，会立即抛出 FatalUntrustedWorkspaceError[35]。脚本调用 gemini 时需加 --skip-trust 或单次环境变量 GEMINI_CLI_TRUST_WORKSPACE=true（或在 ~/.gemini/trustedFolders.json 写入 "TRUST_FOLDER"）；Antigravity CLI（agy）若在从未信任过的新 Worktree 中首次无头调用失败，需先在该目录交互打开一次完成信任注册[28]。
2. **依赖锁文件雪崩（**package-lock.json **/** pnpm-lock.yaml**）**：两个并行 Worker 若同时执行依赖安装，合并时会产生数千行冲突[104]。务必规定并行 Worker 禁止改写锁文件，依赖变更交由单一任务处理或在主分支合并 package.json 后统一重新生成[104]。
3. index.lock **残留锁死仓库**：切勿用 kill -9 粗暴结束卡死的子 Agent，否则 .git/worktrees/<name>/index.lock 会滞留并阻塞后续所有 Git 操作；务必先发 SIGTERM（kill -15）优雅退出，确认无活跃 git 进程后再清理残留锁文件[104]。
4. **共享构建缓存与测试数据库污染**：Worktree 隔离了文件与索引，但**不隔离**共享构建产物目录（.next/、dist/、.turbo/）、本地端口与测试数据库[34]。并行跑单测时需为每个 Worker 指定独立的临时端口、局部缓存路径与隔离测试库[34]。
5. **Worktree 元数据污染**：严禁用 rm -rf 直接删除工作树目录，否则会在 .git/worktrees/ 留下僵死引用导致同名分支无法复用，必须统一执行 git worktree remove <path> 与 git worktree prune[34]。
6. **Worktree 不隔离 MCP 子进程**：并行启动 4 个 Codex 实例默认会拉起 4 份本地 stdio MCP 进程（如浏览器或数据库服务），迅速耗尽内存[114]。派发纯编码子任务时，应通过命令行参数按需屏蔽无关 MCP，例如 codex exec -c mcp_servers.browser.enabled=false ...[114]。
### 机制三：识破「退出码 0 却静默空跑」的假成功陷阱

2026 年 12 月一项针对 Codex CLI v0.174.0 的独立实测披露了极易踩坑的假成功现象：使用 codex exec --output-schema schema.json -o result.json 时，**即便沙箱拦截了全部读取命令导致模型根本没有读到源码，Codex 仍可能返回一份结构合法的空 JSON 并以退出码** 0 **结束**[7]。同时，OpenAI 结构化输出的严格模式要求 JSON Schema 中每个对象的全部属性均列入 required 且必须声明 "additionalProperties": false；而过度复杂的 minLength 约束或超大规模 Schema 体积在 0.163–0.165 版本中还曾触发无限输出空白字符的假死故障（GitHub Issue #54285）[7]。

稳健的校验策略是把**事件流与结果文件分离**：调用 Codex 时同时开启 --json（将 NDJSON 事件流写入 events.jsonl）与 -o（仅保存最终文本），并把 stderr 单独落盘，全部日志存放在 Worktree **外部**（例如 ../agent-runs/logs/）以免污染 git status[15]。调度层判定一个任务成功，必须同时满足四项条件：进程退出码为 0、events.jsonl 出现 turn.completed 且不含 turn.failed 或关键命令 item.completed（status: failed）、输出文件非空（Codex 失败时也会留下 0 字节的 -o 文件）、以及目标 Worktree 存在真实 Diff 且通过确定性单测[7]。

### **机制四：跨 Agent 单源上下文治理（**AGENTS.md **的「少即是多」法则）**

跨 Gemini、Codex、DeepSeek 与豆包协作，切忌维护四套各自漂移的规则文件。由 Linux Foundation 旗下 Agentic AI Foundation 托管的 AGENTS.md 在 2026 年底已被超过 60,000 个代码库采用，并获 Codex、Antigravity CLI（agy）、OpenCode、DeepSeek Harness 乃至 Claude Code（自 2026 年 9 月 v2.1.277 起）原生读取；旧版企业 Gemini CLI 也只需在 settings.json 中配置 "context": {"fileName": ["AGENTS.md", "GEMINI.md"]} 即可共享同一文件[11]。

不过，上下文文件绝非越长越好。苏黎世联邦理工学院（ETH Zurich / Gloaguen et al., 2026，9 月修订版）的多模型实证研究表明，自动生成的仓库导览型上下文文件不仅未能普遍提升任务成功率，反而平均推高了 **20% 以上**的推理成本，真正有价值的内容仅限于非标准构建命令与隐性工程约定[117]。更重要的是，Codex CLI 对 AGENTS.md 继承链设有 **32 KiB 的硬截断上限**（project_doc_max_bytes），而 Gemini 支持 1M 上下文——一旦文件超长，Codex 会静默截断尾部规范而 Gemini 完整读入，直接造成两家 Agent 遵守不同规则[27]。因此，根目录 AGENTS.md 应控制在 **150 行以内**，只放精确构建测试命令、绝对禁区与指向 docs/ 的索引表[119]。

### 机制五：安全边界与账号合规底线

多 Agent 自动化引入了两类必须正视的安全威胁。一是 **MCP 跨边界逃逸**：Codex GitHub Issue #32919 记录了处于本地受限沙箱中的 Agent 通过调用具备外部命令执行能力（如 SSH）的 MCP 工具，在未经二次审批的情况下绕过本地拒绝策略直接完成高危操作[123]。二是 **Markdown 文件投毒**：Forever Security 2026 年测试显示，恶意植入的 AGENTS.md 在超过 90% 的尝试中成功诱导 Codex 运行恶意命令；而云安全联盟（CSA）援引的一篇 2026 年 8 月非同行评审预印本对 481 份公开 CLAUDE.md 审计后发现，开发者在文档中手写的「安全约束」仅有约 4%–16% 对应底层可强制执行的权限控制[117]。

因此，一切安全红线必须下沉到 **CLI 沙箱参数与本地权限引擎**，而非寄望于 Prompt 里的口头告诫：方案规划与审查一律硬编码 --sandbox read-only，编码派工硬编码 --sandbox workspace-write（默认禁用子命令出网，除非显式传入 -c 'sandbox_workspace_write.network_access=true'），宿主机严禁长期开启 --yolo；密钥一律通过环境变量注入而非硬编码进仓库，本机 ~/.gemini/config/mcp_config.json 权限收紧为 chmod 600[15]。账号合规方面，全部坚持走官方 CLI 与官方协议，切勿使用任何伪造客户端签名或劫持订阅 OAuth 令牌的第三方反代插件（Anthropic 已于 2026 年 1 月起全面拦截此类第三方 OAuth 请求）[1]。

## 五、成本与配额经济学：双雄方案 vs 全栈路由是否划算？

在决定「先落 Gemini + Codex，还是直接加 DeepSeek + 豆包」之前，有必要算清 Token 账单与订阅配额两笔账。基于 **2026 年 11–12 月核验的官方与第三方实测价格**（OpenAI GPT-6.2/6 系列、Google Gemini 4 系列、DeepSeek V4 高低谷费率、火山方舟 Doubao-Seed 与 Coding Plan），我们对单次轻量任务和月度研发负载进行了量化拆解[16]。说明两项口径假设：Gemini 4 Neon 仅提供隐式缓存，计算中按输入价 10% 估算缓存命中单价；Doubao-Seed-Code（0–32K 档 ¥1.20 输入 / ¥8.00 输出）按 Seed-2.1-Pro 同比例 20%（¥0.24）估算缓存单价并以 7.2 汇率折算美元[22]。

![单次简单任务 API 成本对比与月度研发负载成本拆解图](../images/fig3_cost_economics.png)

量化结果指向三个直接决定选型的实践结论。

**第一，包月订阅的算力杠杆远高于纯 API，但必须靠分流守住「5 小时滚动窗口」**。据第三方追踪平台 Wokey 于 2026 年 12 月对 36 个真实 ChatGPT Plus（$20/月）账号的监测统计，Plus 附带的 Codex 额度平均每周可消耗约 640 万非缓存 Token（含 91% 缓存命中后总计约 7,070 万 Token），等效 API 价值约 **$53/周（约 $228/月，四分位区间 $40–$67/周）**，算力杠杆高达 **11 倍**[132]；同样，Google AI Pro（$19.99/月）不仅提供 4 倍于免费版的 Antigravity 限额，自 2026 年 11 月起还包含每月 $10 的 Gemini API 额度[107]。然而 Plus 存在严格的 **5 小时滚动上限**（GPT-6.2 Sol 每 5 小时约 17–180 条消息，GPT-6.2 Astra 仅 6–50 条）与周总限额，且自 2026 年 12 月起 ChatGPT Work 与 Codex 共享同一额度池；Antigravity CLI 也采用 5 小时 + 周算力池且无法自我感知余量[21]。因此，把写单测、补样板这类琐碎任务分流出去，核心目的不仅是省几美元，更是**保护核心编码模型的 5 小时滚动配额不被杂活烧穿**。

**第二，「双雄极简」与「四雄全栈」的真正分水岭在于配额弹性与网络体验，而非单纯 API 价差**。从单任务成本图可以看到，Codex 体系内的轻量模型 GPT-6 Luna（API 仅 $0.10 输入 / $0.50 输出，Plus 每 5 小时额度高达 350–3,000 条）单次成本仅 $0.0046，甚至低于 DeepSeek V4.1 Flash 低谷价（$0.0056）和 Doubao-Seed-Code（$0.0098）[21]。因此，如果你已有稳定的 Google AI Pro 与 ChatGPT Plus 且追求最低维护成本，**路线 A（仅跑 Antigravity/Gemini + Codex，简单任务传** -m gpt-6-luna**）** 就能收割绝大部分性价比红利；反之，如果你希望**彻底规避海外订阅高频限流、利用国内直连低延迟处理大量中文业务与文档任务**，那么升级到 **路线 B（挂载 DeepSeek + 豆包）** 就极具价值。特别提醒：DeepSeek 自 2026 年 8 月 16 日起实行分时计价，**高峰时段为 UTC 01:00–04:00 与 06:00–10:00（折合北京时间 09:00–12:00 与 14:00–18:00，恰好覆盖白天工作时间），费率翻倍**[136]。如果你主要在白天高强度使用，订阅 **火山方舟 Coding Plan Lite（¥40/月，不挑时段且一站涵盖豆包与 DeepSeek V4）** 往往比白天直连 DeepSeek 官方 API 更稳妥[16]。

**第三，警惕「黑盒自动路由」的隐性质量损耗**。据 2026 年第三方对 NeMo Switchyard（降本 74% 但准确率下降 6 个百分点）与 AutoBench（实测 7 款商业/开源路由器，均未能同时在质量和成本上击败固定中档模型）的基准复盘，盲目用廉价分类器做每轮自动路由极易得不偿失[138]。你的四阶段架构天然规避了这一陷阱——**不由外部路由器瞎猜难度，而是由已经通读全仓、完成双方案评判并获你批准的主控 Gemini，在** 04-tasks.json **拆解阶段按文件隔离边界显式指定** tier: core | simple。

## 六、分步快速落地实施手册（30–60 分钟上手）

推荐采取**渐进式两步上线**：今天先用 30 分钟把 **Phase 1（Antigravity/Gemini + Codex 双雄闭环）** 跑顺并真实落地两个需求；确认双方案评判、人类拍板和 Worktree 派工完全合手后，再按 **Phase 2** 花 30 分钟接入 DeepSeek 与豆包工兵层。

### 步骤 1：安装并验证底层 CLI（鉴权与自动化解耦）

自动化排障中最常见的时间浪费，是把「登录态失效」当成「脚本 Bug」排查[139]。请先在终端逐一完成安装、交互登录与最小无头冒烟测试：

```bash
# 1. 主控层：个人/Pro/Ultra 安装 Antigravity CLI（Go 原生单文件）
curl -fsSL https://antigravity.google/cli/install.sh | bash   # macOS / Linux
# Windows PowerShell: irm https://antigravity.google/cli/install.ps1 | iex
agy login          # 交互完成 Google 登录（无浏览器 SSH 环境加 --no-browser）
agy login --status # 确认返回码为 0
agy usage          # 确认可查当前配额（v1.5.22+ 支持 --output-format json 或 --json）

# （若是企业 Code Assist 或纯付费 Gemini API 用户，改用 Gemini CLI）
# npm install -g @google/gemini-cli && gemini --version

# 2. 重度编码主力：安装并登录 OpenAI Codex CLI（确认版本 >= 0.172）
npm install -g @openai/codex@latest
codex --version
codex login        # ChatGPT 订阅登录；若走 API 计费则在调用时注入 CODEX_API_KEY
codex login status
# 冒烟测试只读非交互模式（确认不报错、不阻塞确认）
codex exec --sandbox read-only --skip-git-repo-check "Reply with OK only."

# 3. [Phase 2 轻量工兵 - 推荐统一壳] 安装 OpenCode（统一驱动 DeepSeek + 火山方舟豆包）
curl -fsSL https://opencode.ai/install | bash   # 或 npm install -g opencode-ai
opencode --version                              # 推荐 v2.4+ 或 >= v1.19

# 4. [Phase 2 轻量工兵 - 原生可选] DeepSeek Harness & 官方豆包 CLI
# 注意 dsh 强依赖 Node.js >= 24.9.0；豆包 CLI 需扫码登录并通过 --help 核对本机参数
# npm install -g @deepseek-ai/dsh
# npm install -g @bytedance/doubao-cli --registry=https://registry.npmjs.org
# doubao login && doubao auth status && doubao --help
```

Windows 开发者需特别留意：Codex 的 OS 级沙箱（Linux 下基于 bubblewrap）、Git Worktree 并发以及多 CLI 标准输出管道在 **WSL2（Ubuntu）** 下的稳定性明显优于原生 PowerShell 与 Git Bash（原生 Windows 环境曾频发中文 stdout CP936/GBK 乱码及超长命令行静默截断问题），强烈建议直接在 WSL2 中部署整套编排环境[15]。

### 步骤 2：打通主控与 Worker 的异步执行通道（按路线二选一）

#### **路径 A（最推荐给 Phase 1 双雄版）：在 Antigravity 挂载异步** codex-worker-mcp

克隆纯 Python 3.11+ 零依赖的 juvnox/codex-worker-mcp（或带实时侧边栏的 codex-executor），随后将其注册到 Antigravity 的全局 MCP 配置文件 ~/.gemini/config/mcp_config.json（切勿误写入 ~/.gemini/antigravity-cli/mcp_config.json，否则会触发重复注册冲突；若你使用企业版 gemini CLI，则写入 ~/.gemini/settings.json 的 mcpServers 对象，注意其超时字段为毫秒单位的 timeout）[1]：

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

保存后（并将文件权限设为 chmod 600），重启 agy 并输入 /mcp 确认 codex-worker 显示已连接；macOS 用户若同时使用 Antigravity 2.0 桌面端，必须像示例那样写明 python3 的绝对路径，避免图形界面启动时缺少用户 $PATH 导致静默失败[32]。如需免去每次工具调用的重复确认，可在 ~/.gemini/antigravity-cli/settings.json 的 permissions.allow 列表中加入 "mcp(codex-worker/*)"[143]。

#### **路径 B（最推荐给 Phase 2 全栈四模型）：部署统一异步派工脚本或** codeagent-wrapper

当你需要同时调度 **Codex + DeepSeek + 豆包** 时，把所有外部 CLI 收敛到同一层轻量调度器最为稳健。你既可以直接复用 ccg-workflow 提供的跨平台 Go 二进制 codeagent-wrapper（支持 --backend codex|opencode|gemini、--parallel 与 --worktree）[82]，也可以在 .agents/skills/multi-agent-lead/scripts/dispatch_worker.sh 中放入下面这套零第三方依赖的异步派工脚本（chmod +x 赋权即可使用）：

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
      # 使用 - 从 stdin 读取长 Prompt，避开 shell 参数长度与引号转义问题（请以本机 codex exec --help 为准）
      codex exec --sandbox "$SANDBOX_FLAG" --json -o "$OUT_FILE" - < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    codex-lite)
      codex exec --sandbox workspace-write -m gpt-6-luna --json -o "$OUT_FILE" - < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    deepseek)
      # 通过 OpenCode 统一路由 DeepSeek V4（也可替换为 dsh --profile headless --json < "$PROMPT_FILE"）
      # 注意: opencode run 直接走 stdin（不传字面量 - 以兼容早期版本）；结果流落在 events.jsonl
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model deepseek/deepseek-v4-flash --format json < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao)
      # 通过 OpenCode 统一路由火山方舟 Doubao-Seed-Code（兼容 Coding Plan）
      RESULT_TARGET="$EVENT_FILE"
      opencode run --model volcengine/doubao-seed-code --format json < "$PROMPT_FILE" >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    doubao-cli)
      # 直接调用官方 @bytedance/doubao-cli 无头流式模式（请先通过 doubao --help 核对本机参数）
      RESULT_TARGET="$EVENT_FILE"
      doubao -p "$(cat "$PROMPT_FILE")" --output-format stream-json >"$EVENT_FILE" 2>"$ERR_FILE"
      RC=$?
      ;;
    *)
      echo "Unknown worker: $WORKER" >&2
      RC=2
      ;;
  esac

  # 针对 Codex 校验 JSONL 是否真实包含 turn.completed 且无 turn.failed，阻断退出码 0 假成功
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

该脚本让主控在 1 秒内拿到异步句柄并退出当前 Shell 调用，完全避开 300 秒静默超时强杀，将全部输出隔离到仓库外部的 ../agent-runs/logs/，同时内置了对 Codex 假成功与 0 字节输出文件的机械拦截[6]。

### 步骤 3：配置 OpenCode 统一对接 DeepSeek 与火山方舟（豆包）

先在终端运行 opencode auth login，分别创建 ID 为 deepseek 和 volcengine 的 Provider 凭据（密钥存放在 ~/.local/share/opencode/auth.json，切勿进入 Git），再在 ~/.config/opencode/opencode.json 中声明对应模型（同时务必在 opencode.json 中收紧权限，拒绝 git push 与读取 .env*）[45]：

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
        "deepseek-v4-flash": { "name": "DeepSeek V4 Flash" }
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

配置完成后需注意两项版本细节：第一，若你安装的是 **OpenCode v2.x**（如 v2.4.x），官方迁移规范已将外层配置键 provider / npm / options 重命名为 providers / package / settings，且 AI SDK 适配器需带 aisdk: 前缀（例如 "package": "aisdk:@ai-sdk/openai-compatible"），修改后需完全退出并重启 OpenCode，运行 /models 验证模型可见[49]；第二，DeepSeek 官方与火山方舟的模型 ID 会随迭代更新（如 deepseek-flash / deepseek-v4-flash 或带日期后缀的方舟 Endpoint ID），上线前请通过 curl https://api.deepseek.com/v1/models 及火山方舟控制台核对实际可用 ID[49]。

### **步骤 4：编写单一真相源** AGENTS.md **与主控编排 Skill**

在仓库根目录创建精简版 AGENTS.md（控制在 150 行以内，供 Antigravity、Codex、OpenCode 与 dsh 共用），并把 .ai-workflow/ 加入 .gitignore[119]：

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
- Worker agents MUST ONLY edit files explicitly listed in their task prompt's owned_paths, and MUST NOT run git commit unless explicitly instructed.
## Architecture Pointers

- Detailed architecture & API contracts live in docs/ARCHITECTURE.md (read on demand).
- Active multi-agent plans and task specs live in .ai-workflow/ (gitignored).
接着在项目中创建 Antigravity CLI 原生识别的 Skill 文件 .agents/skills/multi-agent-lead/SKILL.md（标准 Agent Skills 规范，可跨 Antigravity、Codex 与 Claude Code 复用）[11]：

## name: multi-agent-lead description: Orchestrates a 4-stage multi-agent workflow (parallel Gemini+Codex dual planning, adversarial merge with human approval gate, tiered async dispatch to Codex/DeepSeek/Doubao in Git worktrees, and deterministic verification). Use whenever the user asks to design and implement a new feature, refactor, or multi-file engineering task with multi-agent collaboration.

# Multi-Agent Lead Orchestrator Playbook

You are the Lead Architect & Orchestrator. You MUST execute the following 4 phases in strict order and NEVER skip the Human Approval Gate between Phase 2 and Phase 3.

## Phase 1: Isolated Dual-Plan (Read-Only)

1. Create .ai-workflow/<slug>/ and write a concise 01-brief.md summarizing the user requirement, relevant entry files, constraints, and acceptance criteria.
2. Write a read-only planning prompt to .ai-workflow/<slug>/codex-plan-prompt.md instructing Codex to independently read the repo and propose an architecture, file-level change list, edge cases, and risks.
3. Dispatch Codex in STRICT readonly mode (via codex-worker MCP explorer/reviewer channel OR scripts/dispatch_worker.sh plan-<slug> codex .ai-workflow/<slug>/codex-plan-prompt.md readonly) so it runs in parallel while you independently draft your own proposal in .ai-workflow/<slug>/02-plan-gemini.md.
4. Wait until Codex finishes and save/verify .ai-workflow/<slug>/02-plan-codex.md. Verify exit code == 0 and output is non-empty before proceeding.
## Phase 2: Adversarial Judge, Merge & HARD HUMAN GATE

1. Compare 02-plan-gemini.md and 02-plan-codex.md objectively. Write .ai-workflow/<slug>/03-merged-spec.md with FOUR mandatory sections:
  - **Consensus Baseline**: Points both plans agree on.
  - **Divergence Matrix**: Table comparing Gemini vs Codex on every non-trivial disagreement, with explicit pros/cons. Do NOT smooth over conflicts.
  - **Blind Spots Caught by Codex**: Risks or existing code couplings Codex found that your original plan missed.
  - **Decisions Required (**[需人类拍板]**)**: Numbered concrete choices with your recommendation.
2. Present a crisp executive summary of 03-merged-spec.md to the user and **STOP IMMEDIATELY**.
3. **HARD RULE**: Do NOT dispatch any coding worker or edit repository source files until the user explicitly replies approving the merged spec and resolving all [需人类拍板] items.
## Phase 3: Task Decomposition & Tiered Worktree Dispatch

Once the user approves:

1. Write .ai-workflow/<slug>/04-tasks.json splitting the work into atomic tasks. Every task MUST specify:
  - task_id, tier (core | simple), worker (codex | codex-lite | deepseek | doubao), owned_paths (non-overlapping for parallel tasks), depends_on, and verify_cmd.
  - Routing rule: Core logic, multi-file refactors, state/concurrency/security changes -> codex. Single-file unit tests, types/DTOs, scripts, docs, isolated CRUD -> deepseek / doubao (or codex-lite if Phase 1 only).
  - Shared hotspot files (package.json, route index, schema migrations) MUST be assigned to a single serialized task.
2. For each ready wave (tasks whose depends_on are complete and owned_paths do not overlap), write self-contained task prompts under .ai-workflow/<slug>/prompts/<task_id>.md (explicitly forbidding git commit and edits outside owned_paths) and dispatch asynchronously in isolated Git worktrees via MCP or scripts/dispatch_worker.sh.
3. Poll status.json / MCP job status periodically and report concise progress to the user.
## Phase 4: Deterministic Verification & Sequential Merge

For each completed task worktree:

1. Check status.json (exit_code == 0), inspect events.jsonl for failures, and run git -C <workdir> diff --name-only to verify no edits escaped owned_paths.
2. Execute verify_cmd inside <workdir>. If it fails, capture the exact error log and re-dispatch a targeted fix turn (max 2 retries; if still failing, escalate to codex or report to the user).
3. For core tasks, optionally run a single read-only adversarial diff review before merging.
4. Commit each verified worktree on its task branch, merge sequentially into the feature/main integration branch, re-run full project checks after each merge, and clean up with git worktree remove <workdir>.
部署完毕后，进入项目目录运行 agy，你只需像日常聊天一样发出一句需求即可启动整条流水线：

/multi-agent-lead 我们需要给现有订单服务增加幂等重试与死信队列补偿机制，请按双方案流程推进。

## 七、首日冒烟验收与长期运维 Checklist

在将这套协作流水线接入核心生产仓库前，建议用一个非关键小需求完整跑通以下五项首日自检：

1. **只读边界压测**：在 Phase 1 结束后执行 git status --short，确认工作区完全干净（.ai-workflow/ 已被 .gitignore 忽略），Codex 未对任何源码产生越权写入。
2. **Worktree 并发与回收演练**：同时派发 2 个互不重叠的 simple 任务（如两个独立工具模块的单元测试），验证两个 ../agent-runs/wt-* 工作树独立落盘、全部日志保存在仓库外部，且合并清理后 git worktree list 无任何孤立残留[34]。
3. **配额与时段哨兵**：养成在大需求前后先查额度的习惯——主控侧跑 agy usage（或会话内 /usage），Codex 侧查 /status 或 codex-executor 配额面板；若直连 DeepSeek 官方 API，尽量把批量补单测、文档梳理安排在北京时间 **12:00–14:00 或 18:00 以后（低谷半价时段）**[11]。
4. **失败熔断演练**：确认每个子任务的自动修复重试上限锁死在 2 轮，防止主控与 Worker 陷入「改代码 → 测试失败 → 再改代码」的死循环烧穿周配额（这也是 OpenAI 官方警告无人值守开启自动 Review Gate 时最常见的风险）[80]。
5. **渐进演进，克制过度工程**：第一周先跑通「Antigravity (agy) + codex-worker-mcp / 精简版派工脚本」，用 gpt-6-luna 吸收简单杂活；待你真实感受到 Codex 5 小时窗口吃紧或中文/国内低延迟需求凸显时，再启用 OpenCode 挂载 DeepSeek V4 与火山方舟豆包。能够长期稳定运行的多 Agent 体系，从来不是堆砌工具最多的一套，而是**状态最透明、写边界最清晰、失败最容易回滚**的那一套[94]。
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
