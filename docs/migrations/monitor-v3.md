# Monitor V3 · Workspace 运行监控

> 设计与实施计划，基线 `dev@27025a975`。以下图示是验收依据，数值为示例。现行行为见 [Diagnostics](../infra/diagnostics/README.md)，权限、检测和快照基础见 [V2](observer-passport-v2.md) 与 [本地验收记录](evidence/observer-passport-v2/local.md)。

> 配套[实施合同与验收](monitor-v3-contracts.md)定义数据归属、指标、检测状态、证据和迁移检查。Monitor V3 已通过 PR #659 合入 dev；Workspace 继承现有运行监控业务及独立权限。示意图保留原设计语义，真实页面及部署验收见实施记录。

## 1. 入口与使用路径

管理员想知道“哪里有问题”时打开 Overview，已知来源或编号时从侧栏直达。确认采用 Workspace 独立一级分组，独立于 CMS。Overview 按来源摘要展示，各自读取和失败。保留来源自己的排序、计数和游标，不做跨来源问题流。

```text
社区 Workspace                            平台管理员（独立入口）
├─ Home                                   /mcp-insights
├─ CMS                                    ├─ MCP 概览 / 工具 / 反馈
├─ Analytics                              ├─ MCP Findings / Traces
├─ Monitoring                             │    └─ 处置 / 发布复查 / 产品关联
│  ├─ Overview                            ├─ 平台 Logs
│  ├─ Logs     → Findings | Events        └─ 平台 API
│  ├─ MCP      → Findings | Traces
│  └─ API      → Findings | Requests
└─ Settings

从 Overview 点问题 → 对应来源 Findings + 详情 → 证据 → 单条记录
从侧栏直接排查      → 对应来源的记录页签 → 精确 ID → 同一记录详情
从问题看更多记录    → 带上可表达的时间与条件 → 返回原问题和证据位置
```

本轮改社区入口，平台沿用独立权限和现有入口，复用改动需回归平台。Webhook 等待真实投递源。保留 MCP 专属操作，社区不增加人工处置。Active 表示问题尚未确认恢复。人工处置、最近检测有效性分别展示，样本不足时保留问题并标注上次确认时间。

**建议路由**（实施前对照宿主路由约定）。社区前缀为 `/$community/monitoring`，根页显示 Overview，子页 `/logs`、`/mcp`、`/api` 默认 Findings。示例使用可读参数，实际复用已有校验与序列化。

```text
/home/monitoring
  └─ /home/monitoring/mcp?view=findings&findingId=…
       └─ 同一问题 + 选中证据 → 关闭回到问题
/home/monitoring/api?view=requests&requestId=…
  └─ 同一筛选 + 选中记录 → 关闭回到请求列表
```

更新 [菜单配置](../../frontend/core/unit/DsbThread/constant.ts)、[菜单权限](../../frontend/core/unit/DsbThread/SideMenu/Group.tsx)、路由常量、[监控入口](../../frontend/workspace/src/routes/$community/monitoring/logs.tsx)、站内链接、双语文案与生成路由。同步切换，不留旧 Tab 或兼容分支。至少一个来源获准才显示分组。无权直达明确拒绝，不悄悄切换来源。

## 2. 页面原型与状态

### Overview

```text
Monitoring / Overview
运行情况                                                [最近 7 天 ▾]
────────────────────────────────────────────────────────────────────
 Logs                   MCP                     API
 1,286 个事件   ↗       3,529 次调用    ↗       12,860 个请求    ↗

当前活跃问题
 Logs · 2 个活跃问题 · 最近检测 5 分钟前                  查看全部 →
 ● 工单状态未及时同步                8 张工单             5 分钟前  ›
 ● 发布操作长时间未确认              3 次操作             2 小时前  ›

 MCP · 1 个活跃问题 · 最近检测 2 分钟前                     查看全部 →
 ● 工具参数错误率升高               36 次调用            18 分钟前  ›

 API                                                     查看请求 →
 已采集请求，当前样本不足以判断异常。
```

- “运行情况”的时间仅作用于原始记录及其统计，点击数量进入相同时间窗的记录页。下方明确标“当前活跃问题”，各来源不传分组边界，按最近出现取前 3 条，点标题直接开详情，查看全部进入该来源 Findings。计数取完整授权结果，不能取预览长度。
- 无权来源完全隐藏并回收空间。局部超时保留另外两组，原位重试。无数据时不占图表高度。趋势线需要同口径时间桶，首版没有可比桶就省略，不从当前页推算。
- 概览不提供第二套筛选、分页或详情。只查可见摘要，点击后再取详情与证据。

### 三个来源共用页面骨架

```text
Monitoring / Logs
Findings  13    Events
━━━━━━━━━━
[组件 ▾] [严重程度 ▾] [+ 筛选]               [创建时间 ▾] [最近出现 ▾]

问题名称                         影响          分类         最近出现
──────────────────────────────────────────────────────────────────
▾ 今天  2
! 工单状态未及时同步             8 张工单       数据同步       5m ago  ›
! 发布操作长时间未确认           3 次操作       操作异常       2h ago  ›
▸ 昨天  3
▸ 过去 7 天  5
▸ 过去 30 天  2
▸ 更早  1

Monitoring / MCP                        Monitoring / API
Findings  1     Traces                  Findings     Requests
━━━━━━━━━━                                           ━━━━━━━━
[工具 ▾] [+ 筛选]                       [HTTP 请求 ▾] [状态 ▾] [+ 筛选]
```

默认活跃，历史问题通过筛选查看。页签数字只在有可靠总数时展示，标清是活跃总数还是筛选结果。上图 13 包含折叠组，展开今天只显示 2 条。创建时间决定自然日分组，组内默认最近出现，首次出现放详情。展开任意组直接查询该组，组内独立翻页，见[查询与分页](monitor-v3-contracts.md#查询与分页)。组内排序只提供服务端支持的选项。按用户时区计算互斥边界再转 UTC，跨午夜刷新边界并重置失效游标。

```text
Events     [搜索事件 ID…                ]  [级别 ▾] [组件 ▾] [+ 筛选]  ↻
           时间       级别      组件          摘要
           14:32:08   Error     Ticket        工单状态同步失败        ›

Traces     [搜索调用 ID…                ]  [工具 ▾] [结果 ▾] [时间 ▾]  ↻
           时间       工具                       结果           耗时
           14:32:08   community_analysis_pages   参数错误       32 ms ›

Requests   [搜索 Request ID…            ]  [HTTP 请求 ▾] [时间 ▾]      ↻
           时间       HTTP 状态       耗时        Request ID
           14:32:08   500             342 ms      GPI_bsl…ACAR     ⧉ ›

           [准入记录 ▾]  同页换列，不增加第三层页签
           时间       操作            结果        原因          请求 ID
           14:32:08   …               拒绝        …             …    ›
```

常用筛选直接放工具栏，低频 ID、用户和操作放“+ 筛选”，选后生成可移除条件。用户检索单独鉴权。社区来自路由，禁止让普通用户输入 slug。ID 精确匹配，显示可截断、复制完整值。时间显示统一且可查时区。禁止用当前页本地过滤代替全量查询。无下一页就收起加载入口。

### 详情、证据、返回

```text
列表维持当前位置           │ 工单状态未及时同步               复制链接  ×
                          │ 高 · 数据同步      首次出现 …   最近出现 …
▾ 今天                    │ 8 张工单受影响，窗口内发生 23 次失败
▌工单状态未及时同步       │ 触发依据 / 检测时间窗 / 有依据的建议
 发布操作长时间未确认     │ ──────────────────────────────────────────
                          │ 相关证据               [上一条] [下一条]
                          │ #128   5 次失败   14:32                 ›
                          │ #132   3 次失败   14:28                 ›
                          │                          查看相关事件 →
                          └──────────────────────────────────────────
选中证据，原面板内进入下一层，避免叠加抽屉
┌───────────────────────────────────────────────────────────────────┐
│ ← 返回问题              记录详情                       复制链接  × │
│ Overview     Raw     Related                                      │
│ 时间 / 业务摘要 / 允许复制的标识 / 结果 / 耗时（按来源）           │
└───────────────────────────────────────────────────────────────────┘
```

| 来源 | 影响与依据                               | 证据到记录                        |
| ---- | ---------------------------------------- | --------------------------------- |
| Logs | 未确认操作或受影响工单，区分次数和对象数 | 回执或投影尝试 → 对应事件         |
| MCP  | 错误调用数、分母、错误率和窗口           | 失败字段或授权结果 → Trace        |
| API  | 失败请求、慢请求或拒绝决定，标明分母     | 状态、耗时或准入原因 → 请求或决定 |

证据沿用该 Finding 的时间窗和入库截止点。普通日志检索无法重现快照时标明“查看同时间段记录”，不能称为全部证据。Raw 仅展示后端允许的脱敏字段，Related 仅展示经重新授权的真实关联。无能力则隐藏。窄屏切为单栏详情，返回恢复滚动、焦点、分组和筛选。

```text
检测有效且无活跃项 → 暂无活跃问题    [查看历史]
采集正常且无记录   → 暂无调用记录    [查看接入说明]
有记录但检测不足   → 样本不足或上次检测时间，保留记录入口
采集失败或检测过期 → 数据暂不可用，显示本来源最近成功时间
无法可靠归属       → 对应指标暂不支持，隐藏比率和正常标记
尚未确认恢复       → 保留问题，显示最近一次确认及当前判断依据
筛选无结果         → 没有匹配记录    [清除筛选]
查询失败 / 无权限  → 局部重试 / 明确拒绝，均不显示“正常”
```

## 3. Monitor 目标架构

**命名决议**：领域模块用 `Monitor`，数据库 schema 用 `monitor`，用户入口用 `Monitoring`。覆盖所有运行时和持久化引用，一次切换，不保留双写、别名、旧表视图或旧权限兜底。下文引用的 Observer 源码路径和字段只用于定位迁移基线。

### 3.1 职责和依赖方向

```text
GroupherServer.Monitor                     公开门面
├─ Gate                                    绑定身份、环境、范围、来源
├─ Periods                                 自然日边界、分组与计数
├─ Logs   / Model · Persist · Query · Stats
├─ MCP    / Model · Persist · Query · Stats · Product
├─ API    / Model · Persist · Query · Stats
├─ Access / Model · Persist · Query        准入事实，按 mode 隔离
└─ Findings
   ├─ Model · Detector · DetectorState · Window · Snapshot · Cursor
   ├─ Query · Persist · Lifecycle · Workflow · Presentation
   ├─ Logs / Query · CommandPending · TicketProjectionFailure
   ├─ MCP  / Query · ParameterError · AuthorizationRate · ReleaseReview
   └─ API  / Query · ServerErrorRate · ExecutionFailureRate
                  · AuthorizationRate · SlowRequest
```

DetectorState 优先扩展现有模型，分开记录尝试与成功发布进度。各分组单独表达有效性。采集故障通过独立于 Monitor 写入路径的 Telemetry 或应用日志报告，社区仅见自身数据可用性。

上图为目标职责，子模块按真实调用拆分。来源的 Query 读取原始事实，Stats 负责聚合。Findings 下的来源 Query 负责选取检测样本、聚合和还原证据，两条路径共用同一范围限制。Detector 只定义规则和证据，Workflow 编排事务，Lifecycle 决定状态变化，Persist 落库。MCP 产品关联和版本复查仅由 MCP 使用。保留已有检测器业务标识，模块搬迁不创建重复问题。

```text
Overview ─┬─ Logs Stats → 事件数、级别分布      + Logs 当前问题
          ├─ MCP Stats  → 调用数、结果、P95     + MCP 当前问题
          └─ API Stats  → 完成请求数、结果、P95 + API 当前问题
            每支独立鉴权、计数、重试，互不拼页
```

### 3.2 数据库与命名切换

```text
observer.*                 → monitor.*（保留表内数据与关联）
├─ Logs                    log_events / log_read_audits / ticket_projection_inputs
├─ MCP                     mcp_calls / mcp_feedbacks / mcp_feedback_quotas
│                          mcp_product_links
├─ API / Access            api_requests / credential_access_events
└─ Findings                findings / detector_states / finding_dispositions
```

以上是基线 12 个模型对应的表。新增迁移，按实际库目录补齐对象清单。优先原地改 schema 名，例如 `ALTER SCHEMA observer RENAME TO monitor`，所有表的完整限定名随之改变。逐项核查表、索引、约束、序列、视图、函数、授权、默认权限、search_path 与动态 SQL，残留旧前缀的对象显式改名。保留不含旧名且语义准确的短表名。历史迁移不改写。

| 边界            | 同批切换内容                                                                                                                                                                                                                                                                                    |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Phoenix / Ecto  | [DBPrefix](../../backend/api/lib/helper/constant/db_prefix.ex) 改为 `monitor()`，同步 schema prefix、门面、目录、alias、原生 SQL、Repo 配置、清理任务、测试夹具、种子和备份脚本                                                                                                                 |
| 环境身份        | `OBSERVER_ENVIRONMENT` → `MONITOR_ENVIRONMENT`，`:observer_environment` → `:monitor_environment`。API、Worker 和调度任务保留相同实际值，生产缺失时阻止启动。按[迁移验收矩阵](monitor-v3-contracts.md#迁移验收矩阵)核对部署和历史数据                                                            |
| Jobs / 运维     | 盘点队列中的 worker 模块名、定时任务、任务参数、缓存、遥测、看板与告警。暂停调度并排空旧任务，未执行及重试任务按稳定身份迁移或重新排程，防止漏跑或重复                                                                                                                                          |
| Passport / Gate | [permissions/actions.contract.json](../../packages/contracts/permissions/actions.contract.json) 中 `api.observer.read` → `api.monitor.read`、`api.observer.platform.read` → `api.monitor.platform.read`。迁移已存授权、角色模板和策略引用，重新生成两端常量，失效旧权限缓存。其余来源权限不合并 |
| GraphQL / 前端  | 替换 Observer 类型、枚举、模块、operation、fragment、生成类型、特性目录和组件名，如 ObserverGroups → MonitorGroups。同步翻译、路由、消费方、测试、部署配置及现行文档；保留浏览器原生 IntersectionObserver 等无关标识                                                                            |

```text
空库完整建库 + 现有库副本演练 → 校验备份可恢复 → 暂停入口与调度、排空旧进程
 → 迁移 schema / 权限值 / 持久化任务 → 部署同一合同的 API、Worker、Dash
 → 比对行数、关键 ID、外键、授权矩阵、计量和证据 → 恢复流量与调度
```

切换前核查目标 schema 冲突、锁等待和停机窗口。迁移失败时维持停写，按已演练的回退或备份恢复方案整体恢复匹配版本后再放量。放量后若已有新写入，先对账并保护增量。交付附旧名扫描结果，区分历史材料和实际残留。

### 3.3 字段合同先于 API 实现

沿用 [V2 字段合同](observer-passport-v2.md#字段合同)。先对齐 Logs、MCP 和 API 中同义的字段、枚举、单位、时间边界、空值与统计分母，再写实现。禁止给 API 复制一整套近义类型。

```text
跨运行时稳定协议 → packages/contracts → 生成常量与校验 → Phoenix / Worker / Dash
数据库 snake_case → Elixir 领域值 → 共享 Absinthe 类型 → GraphQL camelCase
                                                       ↓
                          共享 fragment / 类型 → 三个来源页 + Overview
```

[contracts](../../packages/contracts/README.md) 管理跨运行时稳定协议。Gate action 走已有生成链。需要由多个运行时共同解释的新枚举、传输字段或事件协议先查现有合同，确需新增时只设一个源并配置消费方及一致性测试。GraphQL 形状归共享 schema，避免 JSON 重抄一份。检测阈值、展示文案和 salon 留在各自模块。

共享字段、统计分母、分页与状态的逐项约束见[实施合同](monitor-v3-contracts.md#共享字段)。BE-01 先列出现状差异和不可用项，后续批次用同一批样本核对数据库、GraphQL 和浏览器。

验收用同一条业务样例从数据库追到浏览器。三来源共享字段以同一组选集和类型校验，新增枚举覆盖前端穷举映射与双语文案。例：100 个合格请求中 5 个失败，`occurrences=5`、`ratioPpm=50000`，显示 5%；若其中还有 12 个准入决定，不得将请求分母变成 112。

### 3.4 当前采集与读取基线

```text
命令 / 工单 → Observer.Logs + 业务回执与投影 → CommunityFindings ┐
托管 Worker → 可信响应元数据 → MCP 调用     → McpFindings       ├→ Detector
API 认证 → reserve → complete → HTTP 请求    → API 检测任务（新增）│     ↓
各准入阶段 → Access 决定 ──可信 requestId───→ 独立计算准入指标 ┘   Persist
                                                                     ↓
Dash → GraphQL 字段 → Passport → Gate（环境、范围、来源）→ Query → Finding
  ↑                                                        ├→ 分组 / 游标
  └── 页面 ← 来源字段映射 ← 列表 / 详情 / Evidence ←────────┴→ 授权原始记录
```

[Logs 任务](../../backend/api/lib/groupher_server/jobs/community_findings.ex) · [MCP 任务](../../backend/api/lib/groupher_server/jobs/mcp_findings.ex) · [检测器注册](../../backend/api/lib/groupher_server/monitor/findings.ex) · [Gate](../../backend/api/lib/groupher_server/monitor/gate.ex) · [列表查询](../../backend/api/lib/groupher_server/monitor/findings/query.ex)

沿用 V2 的单来源授权。社区由可信社区 ID 限定，平台从允许的原始事实独立检测，不能加总社区 Findings。所有详情、证据、复制和关联都继承读取边界。缓存键区分身份、社区、来源、时间与筛选，切换社区清空选择和游标。

#### 当前社区接口与本轮工作

| 来源与权限                                                                                    | 已有 GraphQL 字段                                                                                                                                       | V3 需要补齐或核对                                                                                                                        |
| --------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| [Logs](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) · `logger.read`   | `communityLogStats`、`pagedCommunityLogs`、`communityLog`、`pagedCommunityFindings`、`communityFinding`、`communityFindingEvidence`                     | 按日桶核对时间边界、留存与采样。复用 Command Pending、Ticket 投影失败。用户检索另需 `logger.user.read`                                   |
| [MCP](../../backend/api/lib/groupher_server_web/schema/monitor/mcp.ex) · `mcp.community.read` | `communityMcpOverview`、`pagedCommunityMcpCalls`、`communityMcpCall`、`pagedCommunityMcpFindings`、`communityMcpFinding`、`communityMcpFindingEvidence` | 概览可取 total，工具汇总不等于每日趋势。复用参数错误、授权异常两个检测器。核对工具筛选到具体字段的映射                                   |
| [API](../../backend/api/lib/groupher_server_web/schema/monitor/api.ex) · `api.observer.read`  | `pagedCommunityApiEvents`，当前有 total、请求 ID、记录类型、时间窗及游标                                                                                | HTTP 请求量只取 requests 的 total。补 Detector、Finding 列表、详情、证据与单条记录定位。按需补状态筛选，不能假定已有路径、方法或完整报文 |

- Overview 优先复用各来源现有统计和最小 Findings 选集。分组覆盖全部时间且与筛选一致时才可求和，否则补同范围总数。检测覆盖、最近完成时间与未采集状态分开返回。缺少依据时显示未知。检查请求数和 SQL 后再决定是否增加单来源轻量摘要。
- [Logs 筛选](../../backend/api/lib/groupher_server_web/schema/cms/logs.ex) 与 MCP 当前共享 recent、occurrences、ratio，MCP 另有 detector、status。增加严重程度筛选时同步校验枚举、查询条件、组计数、游标绑定、前端变量及测试。跨页后改条件回首页。
- 平台对应 `logger.platform.read`、`mcp.insights.read`、`api.observer.platform.read`。MCP 管理另查 `mcp.insights.manage`。平台 API 同步补独立检测和读取，禁止借平台结果填社区空态。

### 3.5 API 请求、计量与证据

```text
外部请求 → 验证来源与凭据 ─┬─ 未通过 → 可观测的拒绝结果，不推定社区
                           └─ 通过 → reserve（用量）
                                     ├─ 计量失败 → 拒绝，单独记录采集失败
                                     └─ 操作准入 → GraphQL 根字段执行
                                            ├─ 根字段授权：0..N 个决定
                                            ├─ 执行结果与可信归属
                                            └─ before_send → complete（首次完成）
未预留但允许观测的响应 → record ────────────────┘

API Request
├─ 身份      requestId / environment / credentialId
├─ 授权范围  communityIds（凭据授权集合，不能用来认定本次请求归属）
├─ 可信归属  communityId（由服务端执行事实确定）
├─ 传输      occurredAt / completedAt / durationMs / HTTP 状态
└─ 执行      操作类型、结果、错误数量、脱敏错误分类
             └─ 按 requestId 关联准入决定（action / result / reason）
```

来源验证、认证和操作准入也可能在执行前产生拒绝记录。各阶段分别计数。Usage 与 Monitoring 共用 `api_requests`，计量预留失败拒绝执行，完成补写或诊断失败保留业务结果。先核对[请求归属与采集](monitor-v3-contracts.md#请求归属与采集)，再决定各范围可以启用的指标。

这是内部数据职责图，不是对外选集。新增完成时间使用 UTC，沿用项目 Ecto 和迁移时间约定。执行结果优先复用已有 result 语义，部分失败需明确表示，新增枚举值先核对合同。禁止存储凭据明文、原始变量、完整报文和未脱敏错误。请求、执行与决定分层读取，不能由 HTTP 200 推断业务成功。

```text
已认证并 reserve → 可计量（即使未完成）
已完成且范围可见 → 可计入请求统计（缺失耗时不进入 P95）
可验证单社区     → 可进入该社区视图（凭据可访问多个社区不代表此次访问了它们）

14:00:00 请求开始     14:00:02 检测截止     14:00:05 首次完成
     └───────────────────┼───────────────────────┘
                         └→ 旧快照不可见，下一轮符合窗口时才纳入
```

确保统计与证据用同一发生窗口和完成可见边界。若仅有完成时间无法解决迟提交，需保存稳定证据引用或等价快照。验证重复回调、未完成、零行更新和补写失败，不能把用量行直接当成已完成请求。

```text
API（Community / Global 各自授权）
├─ Overview   → 窗口、请求量、趋势、P95、失败率、检测覆盖
├─ Requests   → 分页、状态、执行结果、耗时、操作、时间、请求 ID → 详情
├─ Decisions  → 分页、操作、结果、原因、时间、请求 ID → 详情
└─ Findings   → 问题列表 → 问题详情 → Evidence → 对应请求或决定
```

Requests 和 Decisions 共用一个页面的类型选择器。详情按已授权范围查询，先查可见性再关联。凭据筛选需独立确认授权。评估现有每次翻页 count 的开销，先测真实窗口、执行计划和索引，再决定预聚合。

[请求写入](../../backend/api/lib/groupher_server/monitor/api.ex) · [归属判定](../../backend/api/lib/groupher_server_web/api_token_context.ex) · [现有查询](../../backend/api/lib/groupher_server/monitor/api/query.ex)

```text
一个 HTTP 请求 ──┬─ 传输结果 1 条    → status / durationMs
                 └─ 各阶段决定 0..N 条 → action / result / reason
                         ↓ 各自按可信范围裁剪
                 固定窗口 + 入库截止点 + 最低样本量
                         ↓
           聚合 → 命中 / 未命中 / 数据不足 → 原始证据可复查
```

**先验证归属再定义指标。** 目前只有无 GraphQL 错误、全部返回根字段可信且同社区的请求才有社区归属。混合、失败或未知归属可能只在平台可见。HTTP 200 也可能有业务错误。两类记录保留 30 天。不能借请求参数、其他字段或平台数据推断归属。

| 候选检测         | 分子 / 分母                               | 上线前的验证                                                                                   |
| ---------------- | ----------------------------------------- | ---------------------------------------------------------------------------------------------- |
| HTTP 服务端错误  | 5xx 请求 / 已完成的可见请求               | 用真实失败路径验证 reserve、complete、归属及漏采。社区无法覆盖时只在可验证范围启用，并说明限制 |
| GraphQL 执行失败 | 含执行错误的请求 / 可判断执行结果的请求   | 覆盖 HTTP 200 部分失败和全部失败；每请求最多计一次，分子和分母同时排除 5xx                     |
| 准入拒绝         | 同阶段拒绝决定 / 完整采集的允许与拒绝决定 | 覆盖一请求多字段、部分拒绝、无可信归属。按决定计数                                             |
| 请求缓慢         | 超过耗时阈值的请求 / 耗时有效的已完成请求 | 排除缺失耗时，按代表性窗口校准阈值并展示样本量                                                 |

1. 先取样各范围的覆盖率、样本数、延迟入库与保留边界。阈值、窗口、最小样本和恢复条件记录在规则测试中，示例数字不作为默认值。
2. 复用现有 Detector、Window、Persist、Presentation 和快照流程。补调度、幂等、重跑、显式恢复与样本不足分支。沿用环境、范围、来源、检测器、组件和原因的分组身份。验证延迟完成不会改写已发布的证据。
3. 复用已有 API 读取 Gate，补齐 Findings 的来源限制、GraphQL 字段授权、Query、详情和证据分页，社区与平台分别测试。相同 requestId 可有多个决定，定位单条决定需稳定标识。缺少可复现快照字段时先补持久化和迁移演练，不以实时重查冒充历史快照。
4. 只有已获授权的请求和决定才能相互关联。证据过期显示留存提示。不得公开令牌、原始参数或未脱敏错误。API 不复用 MCP 发布版本处置逻辑。

### 3.6 检测、恢复与统计验收

```text
本轮样本分组 ∪ 同范围历史未恢复分组
                 ↓
      按规则逐组检查数据有效性
      ├─ 命中          → 创建或更新，保存当前证据
      ├─ 确认恢复      → 结束活跃状态
      └─ 无法判断      → 保持状态，标注原因
                 ↓
      事务提交分组结果、快照和成功窗口
任务失败 → 单独记录尝试，不推进成功窗口
```

[现行 Workflow](../../backend/api/lib/groupher_server/monitor/findings/workflow.ex#L23) 先停用已有开放问题再写入候选，空候选无法区分恢复和样本不足。BE-06A 让开放问题与[已处置 MCP 问题](../../backend/api/lib/groupher_server/monitor/findings/workflow.ex#L96)共用 Lifecycle 的分组结论，保留人工处置和发布复查。同一窗口重算只修订结论，连续次数只计一次。发布与失败回写分别校验尝试身份，旧任务不能覆盖新结果。按[检测运行与恢复](monitor-v3-contracts.md#检测运行与恢复)验证两个进度、分组消失和乱序重跑。

```text
100 次请求
├── 90 次成功 → 可信归属社区 A → 可见请求 90
└── 10 次失败 → 无法确定归属   → 仅平台可见
                                     ↓
社区 A 的执行失败率                  暂不支持
```

社区不得以 90 次为分母宣称失败率为零，也不得获知平台未归属数量。每个指标独立核对[统计资格](monitor-v3-contracts.md#统计指标字典)与[检测规则](monitor-v3-contracts.md#检测规则)。

Overview 每个来源独立返回窗口、总量、可用时间桶、活跃总数、最近问题和检测有效性。

```text
Monitoring Overview
├── Logs → 事件量、级别分布       + Logs 活跃问题
├── MCP  → 调用量、成功率、P95    + MCP 活跃问题
└── API  → 完成量、执行失败率、P95 + API 活跃问题
```

```text
原始数据直接聚合 → 真实数据量下测 SQL 和执行计划
                 → 优化索引后复测 → 仍超预算才评估增量统计或汇总表
```

## 4. 前端实施约束

遵循[前端规则](../rules/fe.md)、[命名约定](../rules/naming.md)和 [GraphQL 开发维护](../architecture/graphql-execution.md)。先在同宿主核对相邻成熟页面的真实用法和视觉，再写组件。图中线框仅表达层级，不能照着画额外边框、卡片或自定义控件。

```text
Dash routes                      URL、授权、社区切换、返回位置
  └─ 来源容器                    请求、数据映射、加载与错误
       ├─ Overview               数量 + 近期问题链接
       ├─ Tabs + Toolbar         来源专属条件
       ├─ Findings / Records     共享分组，独立行内容
       └─ Drawer                 问题 → 证据 → 记录，共用一层面板
Core                             已有 UI 与确有多个宿主使用的能力
```

| 需求                         | 实施前先看的现有实现                                                                                                                                                                                                                                                                                                                      |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Dashboard 间距、标题、工具栏 | [useDsbSalon](../../frontend/core/unit/DsbThread/useDsbSalon.ts)、[AssetsHub Toolbar](../../frontend/core/unit/DsbThread/AssetsHub/Toolbar) 的 ThreadTabs、SearchBar、FilterButton 和对应 salon。复用样式模式，避免引入资产业务依赖                                                                                                       |
| 页签、搜索、筛选             | [Switcher/Tabs](../../frontend/core/ui/Switcher/Tabs)、[Input](../../frontend/core/ui/Input)、[Select](../../frontend/core/ui/Select)。日期条件先核对项目既有控件，统一触发器、焦点和清除行为                                                                                                                                             |
| 操作、复制与详情             | [Buttons](../../frontend/core/ui/Buttons) 的 Button、IconButton、CopyButton，[Drawer](../../frontend/core/ui/Drawer)、Tooltip、项目图标。先核对受控打开、关闭和焦点恢复                                                                                                                                                                   |
| 现有业务逻辑                 | [Logger](../../frontend/core/unit/DsbThread/Logger)、[ObserverGroups](../../frontend/core/unit/MonitorGroups) 的分组、时间、FindingImpact 与翻译映射；[Dash Observer](../../frontend/workspace/src/features/monitor) 的来源查询、快照恢复和 RecordDetails；[平台 Insights](../../frontend/workspace/src/features/mcp-insights) 的管理能力 |

- 一个组件一个文件，组件自行引用对应 `useSalon()`，不下传 `s`。样式收进对应 salon，禁止 JSX 散写 class、在 constant 中放样式或复制另一套主题。现有 Observer 的裸按钮、原生筛选和内联 class 是本次要纠正的地方。
- 先查公共 salon、主题 token 与 [utils.css](../../frontend/core/tailwind/common/utils.css)。普通组合用 cn，需要覆盖冲突类时用 cnMerge。没有合适工具类才考虑任意值。复用项目字号、色彩、圆角、图标和行高，禁止直接套通用模板。
- 切换来源不带入上一来源的 ID 和游标。筛选写入可恢复 URL，面板打开支持浏览器返回，检测快照变化时提示并自动回到最新证据首页一次，保留当前问题，再失败提供手动重试。留存过期单独提示。中英文、长 ID、暗色、键盘操作和窄屏都需验收。状态同时有文字，不能只靠颜色。

### 共享边界和 API 原型

共享页面布局、页签、工具栏、分组分页、面板导航、时间、空态、复制和影响展示。各来源保留自己的 GraphQL 选集、变量、业务行、证据、结果解释、关联与权限。由来源容器组合，公共组件不逐个判断来源。

```text
← API 请求详情                                     复制链接   ×
GPI_xxxxxxxxxxxx   ⧉
Overview      Raw      Related
━━━━━━━━
HTTP          200              执行结果     部分失败
耗时          342 ms           错误数       2

准入记录  3
article.read                                         允许  ›
ticket.read                                          允许  ›
ticket.update                                        拒绝  ›
```

以上操作名为示意。FE-01 用项目组件呈现三条可见决定，逐条进入详情再返回。另测部分关联无权时只显示授权记录与计数，不从拒绝数推算执行错误数。

### FE-01 设计评审

相关字段合同确定后即可制作三个原型。评审时在实际浏览器里用有数据的 home 社区展示工单投影失败、MCP 参数错误和 API 部分失败。每个原型都要演示列表、打开详情、查看证据或关联、返回原位置。API 还要能读出 HTTP 200、部分失败及多条决定的区别。若使用示例数据调试，标明来源，最终评审补齐真实数据效果。

- 同一视口并排展示 AssetsHub 和原型，核对信息密度、对齐、Tabs、工具栏、按钮及现有组件与 Salon 的复用。
- 展示空态、错误与重试、明暗主题、长 ID 和窄屏，检查 Drawer 的层级、键盘焦点及返回位置。
- 向用户展示三个原型的浏览器效果，逐项记录差异、修正和评审结论。截图只放本地 `.playwright/`。自动化结果可作为补充证据。

**用户确认三个原型的设计效果后，才能进入 FE-02 批量接入。** 尚有待调整项时先在原型上修正并展示受影响的路径。此节点不阻塞独立的后端验证。

## 5. 分批交付与验收

下列批次按依赖实施，统一切换。每批随改动验证权限、SQL 次数、耗时和执行计划，BE-08 汇总证据。未通过的指标保留明确的不可用原因。逐项追踪见[审查验收索引](monitor-v3-contracts.md#审查验收索引)。

```text
BE-01 ─┬─ BE-02 → BE-03 → BE-04 → BE-05 → BE-06A → BE-06B → BE-07 → BE-08 ─┐
       └─ 相关合同确定 → FE-01 三个原型 → 用户确认设计效果 ─────────────────┤
                                                                        ↓
                                                  FE-02 → FE-03 → 整体切换
```

| 批次   | 交付与通过条件                                                                                                                                                                                                       |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| BE-01  | 固定版本、测试身份和样本，完成字段及指标对照，按[请求操作分类](monitor-v3-contracts.md#请求操作分类)验证多根字段请求只计一次。回放真实失败、混合根字段、各阶段允许与拒绝，复现空候选发布行为，记录社区与平台统计资格 |
| BE-02  | 全量改名与身份迁移。按[两阶段演练](monitor-v3-contracts.md#两阶段演练)完成空库、现有库副本与回退检查，保留独立记录                                                                                                   |
| BE-03  | 请求计量、执行结果、完成时间、可信归属和采集健康。验证重复完成、零行更新、写入故障及社区隔离                                                                                                                         |
| BE-04  | 请求和决定分页、筛选、单条定位与双向关联。验证同一请求多条决定、越权访问及[分页快照](monitor-v3-contracts.md#分页快照策略)的迟提交场景                                                                               |
| BE-05  | API 统计、趋势和历史数据资格。逐项对账分母、时间桶、迟到数据和缺失值                                                                                                                                                 |
| BE-06A | 共享检测生命周期与运行状态重构。先通过 Logs、MCP、分组消失、窗口修订、并发失败回写及已处置问题复发回归                                                                                                               |
| BE-06B | 接入四类 API Detector、调度、证据和恢复。逐规则验证边界、去重和可复现性                                                                                                                                              |
| BE-07  | 三来源摘要、筛选和分组。验证健康信息隔离、独立失败、最近三条、跨午夜分页及排序改变后的快照失效                                                                                                                       |
| BE-08  | 从升级前基线演练最终版本完整升级及回退，覆盖 BE-02 至 BE-07。汇总权限、迁移、快照和性能证据                                                                                                                          |
| FE-01  | 相关合同确定后即可并行制作工单投影失败、MCP 参数错误、API 部分失败三个可交互原型，按[设计评审](#fe-01-设计评审)展示实际浏览器效果并取得用户确认                                                                      |
| FE-02  | BE-08 通过且 FE-01 设计已确认后，接入共享组件、菜单、四页路由、真实选集、生成产物和双语文案。回归[来源浏览](../../frontend/workspace/src/features/monitor/SourceObservations.test.tsx)及平台 MCP 管理操作            |
| FE-03  | 联合验证下表路径、视觉和交互，通过后更新现行指南，整体切换                                                                                                                                                           |

后端以[范围测试](../../backend/api/test/groupher_server/monitor/scopes_test.exs)、[Findings](../../backend/api/test/groupher_server/monitor/findings_test.exs)、[MCP](../../backend/api/test/groupher_server/monitor/mcp_findings_test.exs)为起点，覆盖两个社区、仅平台、单来源、无权限和混合根字段。按[验证指南](../infra/tooling/validation.md)记录授权前后 SQL。前端按 [Dev Hub](../architecture/dev-hub-local-environment.md) 在 home 社区从侧栏进入，按[场景指南](../infra/tooling/acceptance/scenarios.md)登记路径。运行相关 workspace 类型检查、单测、真实请求回放和浏览器检查。截图只放本地 `.playwright/`。

| 必验路径                             | 通过依据                                                                             |
| ------------------------------------ | ------------------------------------------------------------------------------------ |
| 只有 MCP 权限 → Overview → MCP       | 只有获准模块发请求。直达 API 被拒绝，切社区不闪现旧数据                              |
| Overview → 工单 → 证据 → 返回        | 数量与同口径列表相符，组计数含未加载页，返回保留位置                                 |
| MCP → 参数错误 → Trace → 刷新        | 触发依据和分母可读，同一证据窗口，过期有恢复路径                                     |
| API → 请求 ID → 多条准入决定         | 请求只计一次，决定独立计数，无跨社区关联；命中规则后从 Findings 可回到对应证据       |
| 空数据、无匹配、样本不足、单来源失败 | 提示和可用下一步各自明确，不留空图，不显示无效分页                                   |
| 桌面 / 窄屏，明暗色，中英文          | 拿有数据与空态分别对照原型；页签、筛选、按钮可辨识，时间和状态对齐，长 ID 不撑破布局 |

交付记录逐项附实际页面、截图文件名、差异与处理结果。功能测试、视觉核对、生产登录态验收分别报告。只通过接口和路由测试不能标为界面完成。

## 附录 · 讨论确认的界面原图

以下原图仅供视觉对照。时间选择器、问题计数和状态冲突时以第 2 节为准。以下保留讨论时的示例文案、数值和布局，供逐页视觉核对。第 2 节补充了时间、样本不足和空态规则。趋势需有真实时间桶，零问题需检测有效且无未恢复项。末图表示可从问题进入证据，侧栏也可以直接查记录。

### 侧栏

```text
 ▸ Workspace

 ▸ Contents

 ▸ Analytics

 ▾ Monitoring
     Overview
     Logs
     MCP
     API

 ▸ Integrations

 ▸ Settings
```

### 来源与页签

```text
 Monitoring
 │
 ├── Overview         整体运行概况
 │
 ├── Logs             社区运行
 │    ├── Findings
 │    └── Events
 │
 ├── MCP              MCP 服务
 │    ├── Findings
 │    └── Traces
 │
 └── API              API 服务
      ├── Findings
      └── Requests
```

### 概览

```text
 Monitoring Overview
 运行情况                                          最近 7 天 ▾

 ┌───────────────────┐ ┌───────────────────┐ ┌───────────────────┐
 │ Logs            ↗ │ │ MCP             ↗ │ │ API             ↗ │
 │                   │ │                   │ │                   │
 │ 1,286             │ │ 3,529             │ │ 12,860            │
 │ Events            │ │ Calls             │ │ Requests          │
 │                   │ │                   │ │                   │
 │ ▁▂▃▂▄▆▃▅▂▃▅▇▃▂▅  │ │ ▁▃▂▅▃▇▂▅▃▆▂▃▄▅▃  │ │ ▂▃▅▂▇▃▅▂▄▃▅▆▃▂▅  │
 │                   │ │                   │ │                   │
 └───────────────────┘ └───────────────────┘ └───────────────────┘


 当前活跃问题
 ─────────────────────────────────────────────────────────────────

 Logs                                             View all →

 ● 部分工单状态未及时同步           8 张工单          5 分钟前   ›
 ● 发布操作长时间未确认             3 次操作          2 小时前   ›


 MCP                                              View all →

 ● 工具参数错误率升高              36 次调用         18 分钟前   ›


 API                                              View all →

 ✓ 暂未发现异常
```

### 社区事件与问题

```text
 Logs

 Findings  2       Events
 ━━━━━━━━━━━

 [全部组件 ▾]  [严重程度 ▾]  + 筛选             最近 7 天 ▾

 问题名称                     影响范围       分类        最近出现
 ──────────────────────────────────────────────────────────────

 ▾ 今天  2

 ● 部分工单状态未及时同步       8 张工单       数据同步     5m ago
 ● 发布操作长时间未确认         3 次操作       操作异常     2h ago

 ▸ 昨天  3
 ▸ 过去 7 天  8
```

### MCP 问题

```text
 MCP

 Findings  1       Traces
 ━━━━━━━━━━━

 [全部工具 ▾]  [严重程度 ▾]  + 筛选             最近 7 天 ▾

 问题名称                     影响范围       分类        最近出现
 ──────────────────────────────────────────────────────────────

 ▾ 今天  1

 ● 工具参数错误率升高          36 次调用       参数错误     18m ago

 ▸ 昨天  2
 ▸ 过去 7 天  5
```

### API 请求

```text
 API

 Findings          Requests
                   ━━━━━━━━

 ⌕ 搜索 Request ID...                         最近 24 小时 ▾

 [HTTP 请求 ▾]  [全部状态 ▾]  + 筛选

 时间          状态         耗时          Request ID
 ──────────────────────────────────────────────────────────────

 14:32:08     ● 500        342 ms        GPI_bsloZRz...ACAR   ›
 14:31:52     ● 200         86 ms        GPI_aCfglIn...ABLv   ›
 14:28:11     ● 403         18 ms        GPI_NLPEPi...AHsB    ›
```

### 两条路径共用记录详情

```text
                 Monitoring
                      │
                   Overview
                      │
          ┌───────────┼───────────┐
          ▼           ▼           ▼
         Logs        MCP         API
          │           │           │
      Findings    Findings    Findings
          │           │           │
        Events      Traces     Requests
          │           │           │
          └───────────┼───────────┘
                      ▼
                  记录详情
             Overview / Raw / Related
```
