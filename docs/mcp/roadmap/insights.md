# MCP Insights 设计与实施计划

> 2026-12-14 · 首版已在实施工作区实现。隔离环境验证托管采集、平台 Traces、两个 Detector 及证据查询。主 Dev Hub 浏览器已验证实际下钻、刷新与权限隔离。生产采集默认关闭，真实 Codex 隔离实验已完成，五个场景均未触发自发反馈。 [当前用法](../README.md#平台-mcp-insights) · [验收](../../migrations/evidence/observer-passport/mcp-insights.md) · [Phase 0 取证](../../migrations/evidence/observer-passport/mcp-phase-0.md)

**首版验收目标**是让管理员从一类真实问题下钻到具体调用，理解问题发生的原因。

本文是[Observer 与 Passport 重构计划](../../migrations/observer-passport.md)的 MCP 子任务。共享 Findings、凭据字段和权限归属以主计划为准。下文 Phase 编号仅用于 MCP，Phase 0 可以提前执行。

## 背景与目标

网站管理员要知道 Agent 用 Groupher 时卡在哪里、影响了多少人、哪个工具值得先改，以及发布后问题是否减少。HTTP 成功只能说明请求得到响应。GraphQL 可能返回错误，工具也可能正确返回了用户完成任务所需的一部分数据。

[最初的讨论](https://x.com/ankrgyl/status/2131785894063690031)提出让 Agent 描述调用目的和主动反馈。[Braintrust 的案例](https://www.braintrust.dev/blog/patterns)展示了如何把重复问题、影响范围、改进建议和证据放在同一页。Groupher 自建采集、存储、分析和管理界面，全程无需 Braintrust 服务、SDK 或账号。产品、代码和数据实体统一用 Finding 表示一项发现，集合叫 Findings，避免与 Elixir 模式匹配术语混淆。

### 包含后续反馈能力的使用场景

1. 用户让 Agent 比较最近七天与前七天的访问量。Agent 调用 `community_analysis_overview`，可附上一句目的。工具正常返回本期浏览量。
2. Agent 发现缺少对比值，调用 `send_feedback`，关联原调用并选择「能力缺失」。系统保留原调用成功的事实，单独记录 Agent 的报告。
3. 管理员在 Findings 看到「流量概览缺少上一周期数据」，打开后检查来自不同用户的样例，确认是固定查询字段不足，还是工具说明让 Agent 选错了工具。
4. [网页分析查询](../../../frontend/core/unit/DsbThread/Analysis/WebOverview/server.ts)已有 previousValue 和 changeRate。若决定补字段，同批更新 MCP Manifest、Phoenix 固定投影和两端测试。通过页面上的「复制给 Codex」生成脱敏任务说明。
5. 发布后按工具版本比较同类反馈涉及的调用占比，检查新样例。没有调用时显示「样本不足」。Agent 可能漏报，缺少反馈不能证明任务已完成。

这是设计示例。实际代码差异见下节，用户需求量和故障频率尚待采集。

## 实现基线与接入点

[接入记录](sdk-and-mcp.md)与[模块目录](../README.md#目录与职责)说明五个只读工具。实施工作区沿用专项 `39e7c00b2` 的固定查询实现，并接入 Observer 与独立 Passport。专项发布证据保留在[交付清单](remaining-work.md)，Insights 的隔离证据见文首。

| 已有实现        | 接入位置与约束                                                                                                                                                                                                                                                                                                                                                                    |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| TS 共享工具注册 | `backend/mcp/src/manifest.ts` 定义 schema、文档和变量映射。五个只读工具为 current_user、community_analysis_overview、community_analysis_pages、community_analysis_sources、community_analysis_traffic。overview 投影只取两项指标的 value。                                                                                                                                        |
| stdio 和 HTTP   | `server.ts` 注册工具，`tools.ts` 调用 `client.ts` 发固定查询至 Phoenix /mcp/graphql。HTTP 的 `http.ts` 每次请求创建和关闭 server，不能靠实例内存跨请求保存上下文。                                                                                                                                                                                                                |
| 身份与授权      | 手动凭据和 OAuth 共用 Credential/Grant、Passport 和固定操作校验。凭据可覆盖多个社区，按本次已验证目标归属。current_user 可以没有社区。                                                                                                                                                                                                                                            |
| 请求与审计      | Worker 每次工具调用生成 call_id。[RequestLogger](../../../backend/api/lib/groupher_server_web/request_logger.ex) 生成独立 Phoenix 请求 ID，经可信上游响应关联。凭据访问拒绝由 `mcp_graphql_context.ex` 记录。                                                                                                                                                                     |
| 管理能力        | [平台 Dash 路由](../../../frontend/workspace/src/routes/mcp-insights.tsx)和 [GraphQL 查询](../../../backend/api/lib/groupher_server_web/schema/monitor/mcp.ex)共用全局 `mcp.insights.read`。社区日志和凭据管理各自独立鉴权。 [Passport 与 Gate](../../architecture/frontend-account-passport-gate.md) · [权限合同](../../../packages/contracts/permissions/actions.contract.json) |

## 产品和权限决策

Dash 平台入口 **MCP Insights**（`/mcp-insights`）默认打开 **Findings**，可切换到 **Traces**。全站查询独立于当前选中社区，切换社区不会改变平台权限。

| 角色或能力                   | 访问范围                                                                                                                                            |
| ---------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| 网站管理员，具备全局读取权限 | 查看首版 Findings、Traces 和脱敏证据                                                                                                                |
| 具备全局管理权限             | 后续阶段可处理发现、修改状态和维护关联。转为内容时还需目标社区的写权限                                                                              |
| 社区管理员                   | 在社区凭据页查看授权使用情况，在社区日志按 MCP 来源查看本社区允许的操作记录。后续写工具接入时重点记录操作者、操作、对象和结果。平台仅展示脱敏证据。 |

Catalog 和共享合同已登记全局 `mcp.insights.read`。前端通过 currentGlobalPassport 和 useGate 控制菜单与直达页，后端对列表、详情和证据逐次校验。社区 logger.read、audit.read、Lord 身份以及 MCP/API 凭据均不能单独取得平台权限。后续增加 `mcp.insights.manage` 时依赖 read，管理操作通过网页 GraphQL 记录操作者、目标、时间和结果。

## 页面与交互

### 首版

默认 Findings 仅展示当前命中的发现，按调用次数、占比和最近出现排序。可筛选工具、类别及历史。点击后查看触发依据，选一条样例进入 Traces，展示执行阶段和诊断摘要。低于阈值退出默认列表，历史证据在留存期内可查。首版只授予全局读取能力。

### 完整目标

| Tab                   | 管理员要做的事       | 首屏与下钻                                                                                                               |
| --------------------- | -------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| Findings · 问题发现   | 决定优先处理什么     | 默认展示待处理项。按严重程度、受影响人数、最近出现时间排序。按状态、工具、类别、时间、客户端筛选，可按首次发现日期分组。 |
| Overview · 概览       | 看整体使用和异常变化 | 调用量、成功率、拒绝率、P95、活跃用户与社区、工具分布、采集缺口。点指标带同一时间窗和筛选进入 Traces。                   |
| Traces · 调用记录     | 还原一次工具执行     | 按调用 ID、后端请求 ID、工具、来源、阶段、结果码和版本查找。详情显示有证据的步骤、耗时、输入输出摘要和关联反馈。         |
| Feedback · Agent 反馈 | 阅读和归类未处理反馈 | 原调用、意图、类别、说明、时间和客户端。可关联已有发现，或人工创建发现。                                                 |
| Tools · 工具分析      | 判断单个工具是否改善 | 按 Manifest 分组，查看版本、调用趋势、错误分布、P95、使用人数、常见目的、关联反馈和发现。下线工具仍可查历史。            |

首版开放 Findings 和 Traces，F 批在本地加入 Overview、Tools、Feedback、处置和发布版本对照。表中的进一步趋势、人工反馈归类与列表增强随实际使用需求评估。 [F 批验收](../../migrations/evidence/observer-passport/mcp-insights-followup.md)

### 详情设计与后续增强

- 每行是一项发现。展示严重程度、可读标题、工具、分类、去重用户数、涉及调用数、首次和最近出现时间。区分问题建立时间和证据发生时间。支持显示已解决及复发项。
- 详情左侧展示状态、严重程度、影响用户与社区数、趋势、摘要、建议和关联记录。趋势切换次数与占比，标出发布版本。右侧逐条翻阅证据，突出命中规则的字段，链接对应 Trace。窄屏按摘要、证据顺序呈现。
- 右侧示例为「参数检查通过 → Phoenix 已授权 → 返回本期指标 → Agent 报告缺少对比值」。工具未发往后端时，时间线停在实际失败步骤。展示事实来源，推测的原因标记为待确认。
- 「复制给 Codex」生成标题、时间窗、版本、影响规模、脱敏样例、相关工具及待核查项。预览后复制，反馈文本作为引用数据。关联 CMS、状态变更各自独立操作。
- 列表筛选、排序和分页保存在 URL。返回列表恢复上下文。区分无权限、尚未采集、筛选为空、证据已过期和加载失败。

## 首版从一个问题走到一条证据

Agent 把来源维度 REFERRER 传给 community_analysis_pages。SDK 在执行工具前就拒绝了参数。管理员打开 Findings，看到「页面分析的维度参数无效」，点击后查看同一时间窗内的调用次数、占比和几条样例。打开 Trace 能确认失败字段是 dimension，调用止于参数校验。此时还没有经过 Phoenix 社区校验，社区显示未知。管理员据此检查两个工具的说明和参数定义。将 failure_field 单独保存为 dimension，error_code 为 invalid_enum。summary 中只允许记录已知安全枚举 received=REFERRER 和当次 Manifest 允许的 PATH、ENTRY、EXIT、TITLE、QUERY。任意自由文本省略。

### 身份与公开标识

沿用 Web、API 和 [账户身份约定](../../architecture/account-identity.md)。现有 Manifest 的 community 参数接收社区 slug，current_user 返回 login。

- MCP 调用、Insights 调用记录、GraphQL 公开字段、页面筛选、链接、反馈和复制内容均省略用户、社区、凭据及授权记录的数据库主键。用户使用公开 login，社区使用 slug。已有后端关系与授权审计在服务端内部处理。
- 只记录服务端已确认的公开身份快照。用户和社区分别判断，无法确认就留空。客户端传入的 community 只是请求目标。禁止根据参数、自报客户端名或调用引用推断权限。
- 按已确认的 login 和 slug 分别去重，未知身份按调用次数单列。社区更名时历史按当时的 slug 展示，同一社区可能按两个 slug 计数。任何授权判断均重新走 Credential、Grant 和 Passport。

### 在哪里记录

| 观察位置                     | 能确认的事实                                                           | 统计口径                                                                                                    |
| ---------------------------- | ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| 托管 HTTP 的 tools/call 边界 | 已知工具的参数校验、委托、执行和响应构造结果                           | HTTP 逐条识别工具调用，包含 SDK 进入回调前的校验拒绝。同一 HTTP 批次内每条调用单独计数。                    |
| Phoenix /mcp/graphql         | 已验证身份、实际操作、拒绝原因、GraphQL 执行结果                       | 复用现有审计和请求日志。仅看见后端请求时单独展示请求量，来源标为后端可见，不凭请求头区分 stdio 和直接请求。 |
| 本地 stdio                   | 参数拒绝通过 SDK 协议返回。到达 Phoenix 后可查询相关请求日志和准入审计 | 平台 Calls 计入托管 Worker 的摘要。stdio 的日志使用 stderr，stdout 传输协议消息。                           |

首版以托管调用为工具指标分母。后端请求用于下钻排查，不与调用量相加。握手、工具发现、连接认证失败和未知工具留在协议日志。复用现有日志查看上游重试，缺少可靠会话标识时只展示单次调用。

1. 在受控入口为每次调用新建随机 call_id。client.ts 的 mcpRequestId() 接受合法的外部 x-request-id，该值只供诊断。Phoenix 独立生成 request_id。Worker 从可信响应补充后端事实，缺少关联时留空。
2. 托管端结束时以 `mcp:observe` 提交一次白名单摘要，Phoenix 按 call_id 唯一写入。采集失败记运行日志并保留工具原结果。已在隔离环境验证投递与查询，生产采集默认关闭。 [生产配置](../../../backend/mcp/README.md#生产配置准备)
3. 用 result、failure_stage、error_code 表达结果。区分参数、认证、授权、限流、执行和交付失败。HTTP 200 携带 GraphQL errors 计执行失败；分析数据不可用单独标注。超时只说明等待失败，upstream_result 有可信证据才填写。固定操作缺少目标根字段或返回形状无效时记为未知，省略上游结果和反馈引用。后续写工具通过业务回执确认变更。
4. 新增工具随 Manifest 自动纳入基本统计。按工具显式允许摘要字段，例如查询天数、枚举维度、失败字段。默认省略完整输入输出、令牌、原始异常和对话。客户端名称与版本限长并按自报信息展示。

## 存储与发现

沿用 Phoenix、Ecto、PostgreSQL 和现有任务机制。下表是逐步需要的逻辑数据，先检查已有记录可以承载哪些字段。时间使用 UTC，按仓库约定实现 schema 和迁移。

| 数据                   | 首次需要 | 内容                                                                                                                                                                                                                                                            |
| ---------------------- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| observer.mcp_calls     | Phase 1  | call_id、可选 request_id、工具、occurred_at、inserted_at、duration_ms、result、failure_stage、failure_field、error_code、upstream_result、可选 login 和 community_slug、client、client_version、transport、白名单 summary、mcp_release 和可取得的 api_release。 |
| observer.findings      | Phase 1  | 复用 Observer 共享发现。以 finding_id 下钻，detector 和 detector_version 标识检测逻辑。                                                                                                                                                                         |
| observer.mcp_feedbacks | Phase 2  | 原调用引用、类别、脱敏说明、接收时间。通过原调用取得上下文。                                                                                                                                                                                                    |

首版由独立数据库隔离环境，Calls 仅接收托管 Worker 的可信投递，来源由采集入口确定。后端请求和本地诊断另查。

明细与准确统计窗口统一为最近 30 天。过期后清理明细和反馈，发现可保留摘要并标明证据过期。按同一时间窗、环境、来源、工具筛选后直接计算去重数、占比和 P95。P95 只取耗时完整的样本。成功率分母为有明确终态的调用，包含校验失败和拒绝。未知终态单列。

### MCP Detector

检测、详情与证据共用过滤条件、固定 UTC 时间范围及入库截止时间。详情和证据通过 `snapshotToken` 校验快照，Trace 使用证据查询实际返回的范围和版本。Traces 从 PostgreSQL 读取最近入库时间，从任务记录读取最近分析结果，投递失败取 Worker 日志或平台计数。缺少来源时展示未知，禁止从 Calls 推断丢失量。

- **参数错误**按工具、字段和稳定错误码聚合。先用隔离样本验证次数和占比，例如最近 24 小时同一错误至少 5 次、占该工具调用至少 10%。未知身份也能触发。上线阈值依据实际流量调整。
- **授权异常**比较同工具、同来源在可比窗口内的拒绝率。有足够样本和历史基线才提示异常。正常拒绝保留在 Traces。缺少基线时只显示计数。
- **能力缺失**在反馈上线后按工具和类别筛选，人工核对样例再确认。反馈率按有该类反馈的不同调用数除以同范围可反馈调用数。

Phase 2 管理功能使用 Open、Resolved、Ignored 三态。解决时记录版本和时间。旧版本样例与修复前迟到数据只更新历史。新版本再次达到阈值时人工复核后重开。证据不足时明确标注。

## 分批执行与验收

### Phase 0 · 验证边界和反馈意愿

协议边界和反馈协议原型已在隔离环境验证。真实 Codex 完成五个合成场景，两个预设能力缺口均未触发自发反馈。周期对比时发生三次额外调用，并用未验证的结束时间假设推算数值。目前样本不足以估计反馈率或误报率。 [Phase 0 取证](../../migrations/evidence/observer-passport/mcp-phase-0.md)

- 核对目标提交、站点菜单与 Dash 外层准入。验证无社区管理身份的全局读取者能进入站点管理区域。核对真实 HTTP、stdio、Phoenix 请求的可见字段与关联方式。
- 在隔离环境只对 overview 和 pages 试用可选 intent 与 send_feedback。工具描述提示 Agent 在数据不足时可报告一次，省略对话和个人信息。intent 在 MCP 层提取，固定 GraphQL 变量与投影沿用既有合同。
- 用真实客户端分别尝试正常查询、周期对比、缺少指标、维度错误、无权限。记录是否自发反馈、能否关联原调用、误报及额外调用。实验只需脱敏观察记录。根据结果决定正式反馈工具的范围，基础监控可独立交付。

### Phase 1 · 内部首版

实施工作区已接入采集、Traces 和 Findings。隔离测试的 100 条固定样本中实际命中 15 条参数错误。当前 Dev Hub 的真实 OAuth 调用经过采集和定时检测生成 Finding，Dash 已从 Finding 下钻到对应 Trace。生产验收待发布阶段执行。 [首版验收记录](../../migrations/evidence/observer-passport/mcp-insights.md)

1. 打通五个工具的基础采集、清理和查询。先做 Global Passport 读取与 Traces，再做参数错误和授权异常聚合、Findings 列表与证据下钻。默认打开 Findings。
2. 从专项分支 backend/mcp/src/tools.test.ts 和 http.test.ts 扩展验证。覆盖成功、回调前拒绝、撤权、HTTP 200 带错误、委托超时、上游结果未知。相同外部请求 ID 的两次调用分别统计，同一摘要重投只入库一次。断开采集验证工具仍可调用。
3. 用两个社区、同一用户多凭据及未知身份检查去重。伪造社区参数无法产生可信归属。检查工具结果、错误、采集记录、管理查询和复制样例均无内部主键或密钥。重复跑规则后数字一致，详情可定位真实 Trace。
4. 经 [Dev Hub](../../architecture/dev-hub-local-environment.md) 验证平台直达、刷新与撤权，通过 /home/xx 验证仅社区管理员看不到入口且直接查询被拒。隔离库记录迁移结果、实际 SQL、耗时和采集前后延迟，遵循[验证指南](../../infra/tooling/validation.md)。

按采集、Traces、Findings、完整验收依次交付。固定回归集包含 80 次 Pages 成功、15 次维度错误、5 次授权拒绝。预期共 100 次，成功率 80%，维度错误占 15%，该发现可下钻到全部 15 条匹配调用。另测 15 条错误均无已验证身份、窗口移出后自然消退、重复执行和检测失败。历史基线不足时授权拒绝只展示事实。

### Phase 2 · 解释使用困难

F 批在本地实现了限制类别的托管反馈、全局读写门禁、工具合同、Overview 和 Finding 处置。G 批补齐固定窗口的反馈率、工具统计合同生成，以及处置原始证据、补充历史和新版复发的独立查询。Feedback 可以下钻到原 Trace，自报意图使用有限枚举。 [F 批运行合同](../../migrations/evidence/observer-passport/mcp-insights-followup.md) · [G 批验收](../../migrations/evidence/observer-passport/g-review.md)

补 Overview、Tools、Feedback 与管理权限。Tools 从 Manifest 展示描述和输入约束，结合固定投影及授权合同展示返回字段和权限。新增工具验证自动进入统计。

根据实验结果开放可选意图与反馈。返回不透明调用引用，反馈入口校验有效期、当前主体和原调用归属，限频并去重。跨主体或过期引用拒绝，原记录尚未可用时明确提示可重试。反馈工具排除在业务统计之外。自由文本无法可靠脱敏时只存类别。复制给 Codex 时把自报内容标为引用，区分已验证事实和待核查假设。验证只读用户无法变更状态。

### Phase 3 · 验证改进与产品关联

F 批以相同规则和窗口对照两个 MCP 版本，区分有效样本、样本不足和证据过期。管理员可以复制回归说明、预览公开反馈稿，或将发现内部关联到现有 Roadmap Ticket、Changelog。签名预览在提交时复核目标写权限。 [本地验收](../../migrations/evidence/observer-passport/mcp-insights-followup.md)

按发布版本和同口径样本复查发现。先将脱敏样例整理成现有测试可用的回归说明。后续允许管理员预览后通过现有 CMS 写入口转成反馈帖或关联 Roadmap、Changelog，校验目标社区写权限，复用业务回执处理重试。内部证据受全局权限保护。

按真实用量决定是否需要长期统计、自动归类或多请求详情。每批回写[模块指南](../README.md)，记录实现提交、验证环境、采集缺口和生产待验项。合入时保留专项分支已有的授权与托管记录。
