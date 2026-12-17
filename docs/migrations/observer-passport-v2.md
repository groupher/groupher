# Observer 与 Passport V2

> 架构规范和 Skill 引导已更新，运行时代码尚未实施。2026-12-17 对照 `origin/dev` 的 `19415ab7f`。现行行为见 [Passport Scope](../architecture/passport-request-scope.md)、[社区日志](../infra/diagnostics/README.md)和 [MCP Insights](../mcp/README.md#平台-mcp-insights)。

管理员打开日志或 MCP Insights，先看到近期值得处理的问题，再判断影响、检查证据、采取行动。已知事件编号时仍可直接检索原始记录。

[首版计划](observer-passport.md)和 [H 批复审](evidence/observer-passport/h-review.md)保留原有迁移和本地验收记录。首版已有社区日志、平台 MCP、四个 Detector、共享 Findings 与证据下钻。MCP 另有反馈、处置、版本复查和产品关联。生产启用与真实流量验收继续按 [MCP 发布计划](../mcp/roadmap/remaining-work.md)执行。

## A · 项目架构与 Passport

### 字段内默认保留 Scope

现行 [Middleware](../../backend/api/lib/groupher_server_web/middleware/passport.ex) 仅在 Community 分支按需写入内部 arguments。[八处调用](../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex)分别由 [Logs](../../backend/api/lib/groupher_server_web/resolvers/cms/logs.ex) 和 [Activity](../../backend/api/lib/groupher_server_web/resolvers/cms/activity.ex) 消费。

- `logger.read` 覆盖 pagedCommunityLogs、communityLogStats、communityLog、pagedCommunityFindings、communityFinding、communityFindingEvidence。
- `audit.read` 覆盖 communityActivity、communityActivityStats。

目标声明只保留权限要求，例如 `middleware(M.Passport, action: Action.logger_read())`。删除 `pass_scope` 和旧的 arguments 通道，不引入 `scope_to`。Article 接入仍由原专项负责。

1. Community 和 Global 都在当前字段授权成功后，默认保留本次已加载的 typed Passport Scope。使用 Absinthe 字段的 `resolution.private`，按中间件及范围区分，参考 [CredentialFieldAudit](../../backend/api/lib/groupher_server_web/middleware/credential_field_audit.ex)。禁止写入业务参数或请求共享的用户上下文。
2. Web 层提供统一读取函数。需要复用的 Resolver 显式将权限事实交给领域入口。校验当前 actor、范围类型和目标社区，继续执行 action、凭据上限与资源检查。依赖该事实的入口遇到缺失或错配应拒绝，不回查放行。其他 Resolver 保持原参数和行为。
3. 字段被拒绝时不得留下可复用的授权事实。兄弟字段、别名和不同社区互相隔离。后台任务和其他非 GraphQL 入口继续独立授权。

验收从 [Passport 中间件测试](../../backend/api/test/groupher_server_web/middleware/passport_test.exs) 开始。覆盖两种范围允许与拒绝、同请求两个社区和全局字段、actor 错配、参数原样传递、无需 Scope 的读写字段。回归八个消费者，比较权限查询次数，确认复用没有重复加载或绕过检查。

### Context 的职责约定

共同规则见[后端 Context 规范](../rules/be-context-module-structure.md#跨-context-职责一致性)，由 [GrStack](../../.agents/skills/grstack/SKILL.md) 和 [gate-lifecycle](../../.agents/skills/gate-lifecycle/SKILL.md) 引导执行。沿用 `mix lint.context` 检查可静态判定的边界，状态和权限语义交给测试。相同职责采用相同命名，无需补齐空模块。

| 归属               | 职责                                                                                                                                 |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------ |
| Passport           | 提供绑定 actor 的权限事实。Passport Scope 不能直接当作查询范围                                                                       |
| Observer.Gate      | 遵循[项目 Gate 约定](../feature/gate/README.md)，读取用 `scope/4` 限制查询，写入用 `access_check/3` 校验目标。保持 Observer 自有规则 |
| Findings.Lifecycle | 管理状态转换、版本冲突、重开条件。检测命中 active 与人工 status 各自独立                                                             |
| Workflow           | 编排事务、按范围锁定目标、授权、转换及保存                                                                                           |
| Query / Persist    | 分别负责查询与持久化。按职责拆开混合读写的 Store                                                                                     |
| Detector           | 计算候选、统计口径、恢复条件和证据匹配                                                                                               |

跨 Context 只走公开 Facade。涉及发帖或关联 Ticket 时由 CMS 校验目标写权限。Observer 不调用 CMS.Gate 内部模块。将 [Disposition](../../backend/api/lib/groupher_server/observer/findings/disposition.ex) 的转换规则、事务、证据选择与写入归回对应职责，保留处置记录模型和现有 MCP 复发约束。

## B · 范围与来源

Community 和 Global 是观察范围，来源独立选择。沿用 [Window](../../backend/api/lib/groupher_server/observer/findings/window.ex) 的 `{:community, id}` 和 `:global`。授权入口决定可用范围，客户端筛选只能缩小结果。先核对 Passport Catalog 的 action 与范围绑定，逐项确定新增授权，已有管理员身份不自动获得另一范围的权限。

| 来源    | 原始证据                                                       | 交付顺序                               |
| ------- | -------------------------------------------------------------- | -------------------------------------- |
| Logs    | Command、Ticket 投影等业务事件。Publisher 作为发布组件归入此处 | 保留社区入口，补平台范围               |
| MCP     | 工具调用及其关联反馈                                           | 保留平台入口，补社区范围               |
| API     | 请求与准入结果，分别统计                                       | 下一批核对采集与授权，覆盖两个范围     |
| Webhook | 逻辑投递、重试和最终结果，区分投递数和尝试数                   | 下一批核对投递标识和留存，覆盖两个范围 |

`Observer.Diagnostics` 改为 `Observer.Logs`，`Observer.CredentialAccess` 改为 `Observer.Access`。Access 只记录准入事实。模块调整不要求改表名。四个来源保留各自的原始数据、查询和脱敏规则。

- 原始记录先限制环境、来源和可信范围，再统计、筛选和分页。详情、证据、Raw、导出或复制均沿用该范围。未确认社区的 MCP 调用只参与允许的平台统计。
- 各范围从获准的原始记录独立检测。阈值为 10 时，三个社区各有 6、7、5 次异常，平台应发现 18 次，三个社区均不命中。全局发现不能通过汇总社区 Findings 得到。
- 保留 [分组身份](../../backend/api/lib/groupher_server/observer/findings/store.ex) 中的环境、范围、Detector、来源、组件和原因。标题、分类、严重程度变化不创建新问题。处置、复发、证据和游标不得跨范围复用。

验收使用两个社区、仅社区权限、仅平台权限和无权限账号，覆盖直接按 ID 查询、切换社区、越权处置、过期快照和未知归属。对照原始记录核验分子、分母和去重单位。

## C · 问题列表与证据

先用工单同步失败和 MCP 参数错误做两套原型，再确定共享字段。参考 [Braintrust Patterns](https://www.braintrust.dev/blog/patterns) 的问题列表和证据浏览，沿用 Groupher 的业务规则与权限体系。

1. 默认打开 Findings。每行展示可读标题、严重程度、影响数量与单位、分类、首次和最近出现。详情并排展示摘要、触发依据、建议和可切换的证据。明确区分事实和推测。
2. 按创建时间倒序分成今天、昨天、过去 7 天、过去 30 天、更早。各组按用户时区的自然日互斥，查询边界转 UTC。支持折叠、组计数和组内排序。时间筛选独立保留。Events 和 Traces 按发生时间分组。
3. 组计数覆盖授权及筛选后的全部结果。排序用稳定 ID 收尾，游标绑定范围、筛选、分组和时间边界。验证跨页、跨午夜、返回列表恢复及空结果。
4. Events 和 Traces 可直接搜索。Overview 用业务语言解释事件，Raw 展示允许留存及读取的字段。Related 只显示有可信关联且当前可读的记录。保留证据窗口、入库截止点和过期提示。

### 字段合同

[现有模型](../../backend/api/lib/groupher_server/observer/findings/model/finding.ex)和两端查询使用一致语义。数据库与 Elixir 用 snake_case，GraphQL 与前端用 camelCase。

| 字段                                           | 约定                                                                         |
| ---------------------------------------------- | ---------------------------------------------------------------------------- |
| findingId、source、component、detector、reason | 问题身份和来源。技术原因与面向用户的分类分开                                 |
| title、category、severity                      | 可读标题、分类、严重程度。按现有四条规则确定枚举和阈值                       |
| occurrences、ratioPpm、impact                  | 命中数、百万分比和带单位的影响数量。由已有 metrics 投影，未知人数与零区分    |
| createdAt、firstSeenAt、lastSeenAt、computedAt | 首次建档、最早证据、最近证据、最近计算。历史缺失的建档时间不能从首次出现推定 |
| active、status                                 | 是否仍命中、人工处置状态。只在支持处置的入口开放操作                         |

落库前确定 createdAt、category、severity 的迁移方案。旧记录无可靠建档时间时单独标明时间未知。检测更新不得覆盖首次建档时间。比较 [社区查询](../../frontend/core/schemas/pages/logger.ts) 与 [MCP 查询](../../frontend/dash/src/features/mcp-insights/queries.ts)，统一共享字段与筛选参数，保留来源特有证据。

## D · 后续扩展与交付边界

- 首轮先完成 A，再分来源验证 B 和 C。保留现有 MCP 反馈、发布复查及 CMS 关联。社区处置需单独确认恢复条件，不能直接套用工具发布版本。
- API、Webhook 接入前明确事件身份、重试去重、可信社区和原始记录留存期。趋势先查可用原始数据。需要跨留存期的指标必须在清理前开始聚合，日去重人数和分位数不能直接相加。
- 后续按真实样本评估异常增长、重复调用、能力缺失和改进效果。只有可信任务关联才能判断多次调用属于同一任务。调用成功无法证明任务完成。
- AI 归纳和未知问题发现留待数据充分后评估。当前不引入通用事件表、动态规则平台、跨来源关联图或 AI 服务。

每批按[验证指南](../infra/tooling/validation.md)记录基线、相关测试、SQL 次数与耗时、权限边界和未验项。实现后回写现行指南，生产验收另记。
