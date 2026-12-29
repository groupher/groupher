# Logger Context · 跨模块排障日志设计

> 状态：首版已实施。当前合同与验收见 [Diagnostics README](../README.md)。本文保留设计记录。首版选用 PostgreSQL 作为 Dash 社区日志的查询源，先覆盖点赞请求到 Ticket 汇总完成的排障链路。

本文保留首版实施时的设计与验收目标，不是已交付能力清单。运行时接口和支持范围以 [Diagnostics README](../README.md) 为准；首次本地验证见[验收记录](logger-acceptance-20261208.md)。

用户反馈「点赞成功，Ticket 的人数过了一会儿才变」。值班人员应能从请求 ID 找到这次写入，再找到处理它的后台任务，看清时间花在排队、等锁、更新来源、更新 Ticket 还是更新看板。反过来，只知道社区、Ticket 和大概时间，也应能找到负责这次更新的任务。

## 职责与现有接口

| 问题                                   | 负责模块与读取入口                                                                                                                                                                                                                                                     |
| -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 用户执行了什么可展示的操作？           | Activity 提供按权限读取的社区活动流。[Activity](../../../feature/activity/README.md)                                                                                                                                                                                   |
| 产品图表中的互动指标是多少？           | Analysis 定义指标、聚合与查询。产品统计从业务事实或指标数据读取。[Article Insights](../../../feature/analysis/article-insights.md)                                                                                                                                     |
| 一次写入有没有提交、重试应返回什么？   | CMS Command 与 Receipt 提供业务结果和恢复依据。Outbox 负责投递其持久化效果。[操作身份](../../../architecture/command-operation-identity.md) · [Outbox](../../../architecture/cms-outbox.md)                                                                            |
| 哪个执行阶段慢或失败，如何查到上下游？ | 建议由 Diagnostics 统一结构化日志字段、关联方式和受限的查询入口。错误沿用领域的 ErrorCat 编码。Outbox 投递失败的最终判定仍调用已有诊断接口。[ErrorCat](../error-catalog.md) · [Outbox 故障诊断](../../../../backend/api/lib/groupher_server/cms/outbox/diagnostics.ex) |

Logger Context 指各执行边界写日志时可使用的字段。业务函数继续传递已有的操作身份。HTTP、数据库事务和后台任务分别补充自己的执行信息，无需让每个业务函数接收一个通用上下文对象。

## 用一次合批说明如何关联

下面的 A、B 表示两位用户各自的一次操作。数字仅为示例。

```text
request R1 --+
             +--> operation A --> change 301 --+
retry   R2 --+                                  |
                                                +--> job 80 / attempt 1
request R3 -----> operation B --> change 302 --+              |
                                                              +--> source
                                                              +--> ticket T7
                                                              +--> board
```

- **HTTP 入口。** 本工作树的 Endpoint 原先在 `Plug.Logger` 前后各执行一次 `Plug.RequestId`，请求缺少有效入站 ID 时，访问日志的请求行和完成行可能带不同的 ID。首版改为在 Endpoint 的第一个请求 ID 处理步骤用 `Plug.Conn.delete_req_header(conn, "x-request-id")` 清除入站值，紧接着执行唯一的 `Plug.RequestId`，设置 `assign_as: :http_request_id` 和 `logger_metadata_key: :http_request_id`，再执行 `Plug.Logger`。该 Plug 生成的同一值写入 conn assigns、Logger metadata 和响应头 `x-request-id`；GraphQL 请求上下文从 assigns 取得它，再传到命令边界。[Endpoint](../../../../backend/api/lib/groupher_server_web/endpoint.ex)
- **命令首次执行与回放。** 在 Receipt 确认本次调用属于首次执行或回放时，将当前 HTTP 请求、发起人作用域内的 `command_id`、Receipt 的 `operation_ref`、目标社区和执行结果关联到一条请求事件。R1 和 R2 有各自的请求事件，均能查到 A，只有 R1 产生 change 301。首次执行回滚时，新建的 Receipt 和事务内的请求事件一起撤销。事务结束后另记失败事件，保留 HTTP 请求 ID 和错误码，`operation_ref` 留空。[Receipt 执行与回放](../../../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex) · [操作身份合同](../../../architecture/command-operation-identity.md)
- **Ticket 意图。** 当前意图已有社区、Post 和受影响的 Ticket。同一来源的多个意图可共用一次唤醒。首版把写入口已有的 `operation_ref` 随意图持久化；定时对账等独立工作记录实际来源。[变更写入](../../../../backend/api/lib/groupher_server/cms/tickets/interaction_intents.ex) · [变更模型](../../../../backend/api/lib/groupher_server/cms/tickets/model/interaction_intent.ex)
- **尝试与完成。** 一次常规 worker 尝试用 `job_id + attempt` 标识。worker 在社区锁内读取同一社区、同一 Post 的至多 128 条 change，确认后为余项重新唤醒。Job 参数中的 change ID 只标识唤醒来源。确认事务在删除 change 前，按每条已领取 change 自己的 `ticket_ids` 保存操作身份和输入目标。若 301 登记 T7、302 登记 T8，即使同批执行，按 T7 反查输入也只能命中 301。实施前 rebuild 的确认路径只取 change ID；首版接入后，在删除前读取操作身份与各自的 Ticket 集合，并记录 `rebuilt` 来源。[Ticket worker](../../../../backend/api/lib/groupher_server/jobs/ticket_feedback.ex) · [rebuild 确认](../../../../backend/api/lib/groupher_server/cms/tickets/feedback_rebuild.ex)

详情分别标注「已处理的输入」和「批次投影结果」。前者取自产生意图时保存的 Ticket 集合；后者反映该批对当前事实的汇总。比如同一用户先点赞再取消，两条输入都可能完成，而人数净变化为 0。当前 `refresh/3` 在内部累计各 scope 的变化，调用 `publish/2` 后返回 `{:ok, :pass}`。如需显示某个 Ticket 在该批的实际人数变化，须在发布边界保存对应的批次结果。首版只将操作关联到其输入和处理尝试，不据批次净变化推断某个用户或某条 change 的贡献。[投影汇总与发布](../../../../backend/api/lib/groupher_server/cms/tickets/feedback_projection.ex)

## 最小字段与扩展方式

| 何时写         | 字段及意义                                                                                                                    |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| 每条记录       | UTC 时间 `occurred_at`、服务、环境、模块、稳定的事件名、级别、结果、唯一日志记录 ID。查询按时间及记录 ID 稳定分页。           |
| 请求或业务操作 | 按实际可用性填写 `http_request_id`、`command_id`、`operation_ref`。社区业务附 `community_id`，操作目标用成对的资源类型和 ID。 |
| 异步处理       | 队列、`job_id`、`attempt`、输入类型与 ID。合批时附输入数和受影响的资源数。输入关联逐条记录，批次摘要只写一次。                |
| 阶段或失败     | 阶段名、结果、`duration_ms`，有领域错误时附 ErrorCat code。运行时异常记录异常类型与经过清理的堆栈，不直接导出任意异常消息。   |

字段由产生它的边界填写。新模块复用公共字段，登记自己的事件名、阶段及少量类型明确的附加字段。对缺失的操作身份保留空值。跨进程显式传递持久 ID，worker 为每次执行绑定日志元数据，结束后清理，避免复用进程时串到下一项工作。

## PostgreSQL 查询源与保留策略

在本仓库固定的 Elixir 1.20.5 上，独立 Logger 进程使用基础 `:console` 格式时能输出显式绑定的 `request_id` 和 `community_id`；使用生产配置的格式时只输出级别和消息。formatter 的字段清单仅控制显示。实施时将基础、生产及 runtime 覆盖统一到 `config :logger, :default_formatter`，格式包含 `$metadata`，保留既有可输出字段并加入 `:http_request_id`。HTTP 入口绑定请求 ID；解析出可信目标社区后在对应事件附上 `:community_id`，异步任务从持久化输入恢复字段。以最终生效的生产格式捕获日志检查输出。[运行时配置](../../../../backend/api/config/runtime.exs) · [工具版本](../../../../backend/api/.tool-versions)

普通 HTTP 访问继续写现有 Logger。首版新增社区诊断事件表和定期清理任务，仅将能归属到社区、用于 Ticket 排障的请求、回放、worker 尝试、失败和完成事件纳入 Dash。统计和列表读取同一份事件数据。详情可补充 Receipt、Oban 等来源仍可读取的信息。[Logger 配置](../../../../backend/api/config/config.exs) · [生产输出格式](../../../../backend/api/config/prod.exs)

| 写入内容           | 持久化与失败处理                                                                                                                               |
| ------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| 投影完成及必要关联 | 与投影确认在同一事务提交。关联写入失败时回滚，允许 worker 重试。完成关联使用独立的 PostgreSQL 明细表，按每条已消费输入的 Ticket 集合批量写入。 |
| 失败与重试         | 在失败事务回滚后记录尝试和错误码，保留随后成功之前的失败历史。阶段失败和投影完成使用不同事件。                                                 |
| 诊断事件与采样     | 约定可按 ID 追查的请求与回放、失败、重试、慢批次和必要关联均免采样。普通成功阶段可采样并注明。普通诊断输出失败时记录丢弃量，互动可继续。       |

**事件身份与去重。** 首次形成可持久化或重投的事件时分配 `event_id`，事件表以它为主键；重复投递和导出沿用同一值。一条新的真实尝试或阶段发生取得新 ID。Receipt 用发起人和 `command_id` 识别命令，回放另有自己的 HTTP 请求事件。一次 HTTP 请求可涉及多个命令，同一 worker 阶段也可能处理多个输入，因此 `http_request_id`、`job_id + attempt` 和阶段名用于关联与过滤。完成明细中，同一完成事件、change 和 Ticket 的关系只存一次。

### 表与查询索引草案

下列索引对应首版查询路径，列顺序在热点样本上核对查询计划后确定。

| 数据与主要列                                                                                                                                 | 查询路径与候选索引                                                                                                                                                                                                                                                                               |
| -------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 诊断事件。主键 `event_id`，必填目标社区、UTC 事件时间、逻辑组件、事件名、级别和结果，按事件类型补请求、命令、操作、Job、阶段、耗时和错误码。 | 社区时间窗、稳定翻页和日桶共用 `(community_id, occurred_at, event_id)`。按请求、操作、Job 查时间线时，分别考虑 `(community_id, http_request_id, occurred_at, event_id)`、`(community_id, operation_ref, occurred_at, event_id)` 和 `(community_id, job_id, attempt)`，仅索引对应标识非空的记录。 |
| 完成明细。保存 `community_id`、`completion_event_id`、`change_id`、`ticket_id` 以及可用的 `operation_ref`。完成事件与明细须属于同一社区。    | 唯一约束 `(completion_event_id, change_id, ticket_id)`。按 Ticket 反查使用 `(community_id, ticket_id, completion_event_id)`，经事件取得时间与阶段；按操作正查使用 `(community_id, operation_ref, completion_event_id)`。同一事件命中多条明细只计一次。                                           |

首次执行已取得有效命令身份但事务回滚时，失败事件保存 `initiator_key` 和 `command_id`，`operation_ref` 为空。服务端先按目标社区和 `http_request_id` 定位本次失败，再按同一社区内的 `(initiator_key, command_id)` 查找该命令的其他尝试，逐次展示各自结果。发起人标识沿用 Receipt 的作用域，仅在服务端用于关联；首版 GraphQL 日志类型不返回该标识。

诊断事件和完成关联分别声明保留窗口。按窗口分批清理，详情逐段报告可用性。例如 Oban 当前清理超过七天的终态 Job；只要诊断事件和完成关联仍在，就继续显示它们。确知某个来源超出保留窗口时标明原因，仅凭一次 ID 未命中只能报告未找到。[Oban 配置](../../../../backend/api/config/config.exs)

## 管理员从 Dash 查日志

Dash 在当前社区的管理导航提供「日志」入口。管理员可以从 Ticket 和大致日期开始，找到一次延迟，再沿记录查看请求、操作和后台任务。首版页面、查询和 `logger.read` 已实施；以下保留页面合同的设计依据，当前支持范围见模块 README。[Dash 宿主](../../../../frontend/workspace/README.md)

### 图表、筛选与明细

页面从上到下依次展示每日堆叠柱状图、筛选栏和日志列表。统计和列表绑定同一个 `community_id`，共用用户 login、Ticket、逻辑组件、级别和 ID 等维度筛选。图表使用概览时间窗；列表使用选区，未选时使用整个概览窗口。同一事件经多条关联命中时，按记录 ID 只计一次。每条日志按 `occurred_at` 计入一个 UTC 自然日，时间轴、日期输入和提示均标明 UTC。图例和柱子提示同时标明级别与条数，例如「错误 3、警告 5、信息 12」。

模块筛选使用登记的逻辑组件，首版为 Command 和 Ticket 投影，公开值独立于 Elixir 模块路径；HTTP 访问日志仍由 Elixir Logger 输出，只以 HTTP ID 参与命令事件筛选。社区视图将 `info`、`notice` 归入信息，`warning` 归入警告，`error`、`critical`、`alert`、`emergency` 归入错误；社区统计、列表和详情均排除 `debug`，技术排障另行读取。

| 管理员的操作                                                           | 柱状图                                                                             | 日志列表                                                                                                                     |
| ---------------------------------------------------------------------- | ---------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| 输入社区 slug（默认当前社区）                                          | 切换到该社区的日志路由，按目标社区重新验权后加载日桶                               | 同时清除旧社区结果、选中详情和分页游标，加载目标社区的第一页                                                                 |
| 输入、替换或清除用户 login                                             | 在当前概览窗口按新条件重新分桶                                                     | 保留日期选区和其他筛选，按相同条件从第一页取数                                                                               |
| 将概览从近 30 天改为近 7 天                                            | 按新窗口返回每日各级别条数                                                         | 回到新窗口的第一页                                                                                                           |
| 选择 Ticket、模块、级别，或按请求 ID、`operation_ref`、Job ID 精确查询 | 按相同条件重新统计。例如选中 Ticket #42 和「错误」后，每天只计该 Ticket 的错误日志 | 返回当前时间范围内满足全部条件的记录，重置游标                                                                               |
| 点选一天、框选连续几天，或用日期输入选取同一区间                       | 保留完整概览并高亮选区                                                             | 筛选栏显示选区，列表按日桶的起止时间取数（含起点、不含终点）。清除选区后恢复整个概览窗口，保留其他筛选                       |
| 翻页、折叠操作或展开详情                                               | 每日条数保持稳定                                                                   | 按时间和记录 ID 稳定分页。列表可逐条展示，也可按请求或操作折叠；同一操作命中 3 条日志时，折叠行标「3 条日志」，图中仍计 3 条 |

### 按社区和用户定位日志

三条查询都以目标社区的 slug 定位唯一社区，服务端按解析出的稳定 `community_id` 限制读取。统计和列表接收可选的 `login`；从筛选结果展开详情时也携带该条件。服务端按 Account 的登录名规则精确解析当前 login，以稳定用户 ID 查询历史事件。登录名不存在与该用户在目标社区没有匹配事件时都返回同样的空结果。

「与用户相关」包括该用户作为发起人的请求、命令、回放和失败事件，以及有逐条输入关联可证明处理过该用户操作的 worker 尝试及其阶段日志。Receipt 首次执行回滚时，仍可由失败事件保存的发起人身份命中。写入请求事件时保留已验证的发起人 ID；跨进程按同社区的操作身份和实际领取的 change 关联尝试。失败回滚的尝试只有在独立保存了输入关联时才能按用户命中。仅时间接近、同一 Post、同一 Ticket 或同一队列均不足以建立关联。

例如 Alice 的两个 change 登记 T7，Bob 的一个 change 登记 T8，三条输入由同一尝试完成。筛 Alice 时展示她自己的记录及共享尝试的日志，各事件按 `event_id` 计一次。详情可见共享尝试的耗时、状态和 Alice 的两个输入，其他人的身份、请求与输入明细均被裁剪。叠加 Ticket 条件时，用户与 Ticket 必须由同一条输入关联满足：筛 Alice + T7 可命中该完成事件，筛 Alice + T8 不会因 Bob 的输入而命中。批次耗时和结果标注为整批数据。

| GraphQL operation    | 根字段               | 查询结果                                                                      |
| -------------------- | -------------------- | ----------------------------------------------------------------------------- |
| `CommunityLogStats`  | `communityLogStats`  | UTC 日桶边界、各级别条数、可查窗口及已知覆盖限制。                            |
| `PagedCommunityLogs` | `pagedCommunityLogs` | 记录摘要及下一页游标。每条展示时间、级别、模块、资源、阶段、结果和耗时。      |
| `CommunityLog`       | `communityLog`       | 按当前社区和记录 ID 展开请求、worker 尝试与提交时间线，标出错误码及缺失片段。 |

采集尚未启用、已知故障或超出保留期的时段标明原因。保留期内的 0 表示当前可查记录中没有匹配项；采样与采集缺口仍需提示。查询服务暂不可用时显示错误状态。首版按次查询，主动刷新可见新提交或迟到的事件。固定数据集上精确核对图表与列表；实时浏览期间，后续分页还会受到新提交和清理任务的影响。

### 社区授权与 CMS 全局作用域

共享权限合同已增加可授予的 Community action `logger.read`。`PermissionChecklist` 为日志权限提供本地化标签「查看社区日志」。有权管理权限的操作者可将它授予指定社区的管理员。Dash 客户端从 AccountStore 取得登录身份，通过 `useGate` 判断当前社区的有效权限，控制导航入口和直接访问路由。切换社区时按目标社区重新判断。直接打开日志路由时，由该路由的页面组件显示等待、获准或「无权查看此社区日志」。首版 `useGate` 返回 `can`、`isLogin`、`loading` 与 `error`，区分权限事实仍在加载、查询失败和已经拒绝。服务端取数若返回 Passport 拒绝码 4353，页面同样显示无权状态。loader 负责带凭证取数，React hook 只在组件内使用。沿用现有 Community action 规则，平台 root 和本社区 lord 自动通过，其他管理员需要该社区的显式 grant。[权限合同](../../../../packages/contracts/permissions/actions.contract.json) · [PassportEditor](../../../../frontend/core/unit/PassportEditor/useLogic.ts) · [前端 useGate](../../../../frontend/core/hooks/useGate/index.ts) · [权限清单](../../../../frontend/core/unit/DsbThread/Admin/PermissionChecklist.tsx)

Dash 服务端取数时从当前请求的 cookie 读取 Phoenix token 并转发给 Phoenix。统计、列表和详情三个字段均按顺序执行 `M.Authorize, :login`、`M.Passport`（`logger.read`）、`M.FrontDesk, :community`，然后进入 resolver。resolver 转交已加载的 scope，领域读取层核对 actor、已解析的 `community_id` 和 action。聚合、列表和详情的关联展开均限定在该社区，并按社区级字段允许列表输出。现有 Activity 列表与统计可参考其 scope 传递、筛选规范化和 UTC 日桶实现。[Dash 服务端 GraphQL](../../../../frontend/workspace/src/server/graphql.ts) · [Activity 字段声明](../../../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) · [Activity 读取层](../../../../backend/api/lib/groupher_server/activity/community_log.ex)

日志读取审计写入独立的 PostgreSQL 审计表，记录 actor、目标社区、读取动作、时间、结果和允许列表内的筛选摘要。社区日志的统计、列表和详情只读诊断数据，刷新产生的审计记录不会出现在这些结果中。首版审计采用与诊断事件相同的保留时长，由清理任务按审计时间独立分批删除；具体天数随容量验收确定。社区视图仅输出获准字段；正文、评论、凭据、请求头和完整参数不入日志。按用户筛选本身会暴露账号活动。首版新增依赖 `logger.read` 的社区级授权 `logger.user.read`，控制 login 输入和按账号检索。该 grant 不代表已经提供身份字段展示；当前 GraphQL 日志类型不返回 actor、`initiator_key` 或账号身份字段。统计、列表和详情只要携带 login，Phoenix 均须先验证目标社区的两项权限，再解析账号；缺少授权返回 4353。仅有基础读取权时可按社区查日志；无论是否持有 `logger.user.read`，首版均使用不含账号身份字段的返回形状。身份字段展示属于尚未实现的后续计划，实施前须另行定义输出字段与授权规则。

权限合同中的 `scope: "global"` 指 **CMS 全局作用域**。这类授权按用户存于 `cms.global_passports`，由 `CMS.Passport.Store` 管理，适用于不绑定单个社区的 CMS 动作，例如社区申请审核。AccountStore 在前端统一登录身份；CMS 全局权限的效力限于 CMS 授权合同。社区日志始终按目标社区查询。跨社区运维检索留待独立字段和 CMS 全局授权设计，`platform.logger.read` 为候选名称。[GlobalPassport 模型](../../../../backend/api/lib/groupher_server/passport/model/global_passport.ex) · [Passport Store](../../../../backend/api/lib/groupher_server/cms/gate/passport_access/store.ex)

### 页面验收

1. 在固定数据集上，获准管理员从 Dash 真实会话进入「日志」，选择 Ticket #42、框选连续几天并筛选「警告」。选区内警告分段之和应等于所有分页中匹配的原始事件数。例如一行折叠 3 条、另有两条独立记录，总数为 5；展开折叠行时每个记录 ID 只计一次。翻页和展开详情时柱高保持稳定；清除选区后，列表恢复概览时间窗并保留 Ticket 和级别筛选。
2. 展开一次延迟记录，能读出请求、排队与执行的各段耗时；也能用该请求 ID 重新查到它。
3. 让仅获 A 社区授权的普通管理员切到 B，入口应隐藏，直接打开路由应显示无权访问。该管理员直查 B 的统计、列表或详情，以及无 grant 的普通成员直查 A 的相同字段，均应被服务端拒绝。在获准的 A 社区提交 B 的记录 ID，应与提交不存在的 ID 得到相同的不可见结果。

4. 输入获准社区的 slug 和 Alice 的 login，使用上述 Alice、Bob 合批夹具，核对日桶与所有分页的原始事件数、详情中的输入归属及 Alice + T8 的空结果。清除 login 后恢复该社区全体匹配事件，另一社区的同用户事件始终不计入。再用仅有 `logger.read` 的管理员直接调用带 login 的三条查询，均应获得 4353。

## 怎么查 Ticket 延迟

| 值班人员手里有什么      | 查询及预期结果                                                                                                                                                                                                    |
| ----------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 用户提供了请求 ID       | 先定位本次请求事件。已提交或回放的请求沿 `operation_ref` 和 change 查看处理批次；首次执行回滚则展示失败原因，用发起人和 `command_id` 查同一命令的其他尝试。请求尚未取得有效命令身份时，只展示该请求已记录的信息。 |
| 只有社区、Ticket 和时间 | 按环境、社区、Ticket 和 UTC 时间窗找受影响批次，展开其输入来源与阶段耗时。先定位异常批次，再按权限查看单次请求。                                                                                                  |
| 最老待办持续上升        | 查看意图写入到被读出的时间，再看处理它的 worker 何时启动、取得社区锁、读出 change、更新来源、Ticket 和看板并完成提交。待办年龄单独展示；处理中持续增长的年龄不能直接归给某个阶段。                                |
| 同一个 Job 多次失败     | 按 Job 和 attempt 查看每次错误及最后成功阶段。关联到 Outbox 的操作可再查其投递状态和诊断结果。                                                                                                                    |

“意图写入到被读出”包含意图事务提交前的时间，也可能覆盖 worker 等锁的时间，因为 worker 先取锁再读 change。“worker 启动到取得锁”按本次尝试单独展示。两个区间可以重叠，直接相加会重复计时。跨进程使用 UTC 时间标记边界，进程内阶段使用单调时钟计时。重试保留首次入队时间并记录本次启动时间，退避单列。用控制 worker 启动验证排队，用持有社区锁验证等锁。

## 首版实施顺序与验收目标（设计记录）

1. **独立 PR：HTTP 入口与 Logger。** 在 Endpoint 只执行一次 `Plug.RequestId`，统一 formatter 并在请求入口与社区解析处绑定字段。用最终生产格式分别捕获无入站 ID 和携带合法长度入站 ID 的请求，核对起始行、完成行、assigns、响应头使用同一服务端 ID；携带入站 ID 时，两者应不同。核对已解析社区的应用日志含正确的社区 ID。
2. **事件存储。** 建立 PostgreSQL 诊断事件表及清理任务，验证重复投递沿用事件 ID，清理只处理超出窗口的记录。
3. **Receipt 写入点。** 验证首次提交与回放各有一条请求事件，HTTP ID 各异、操作身份相同、业务只生效一次。另造首次执行回滚，确认新建 Receipt 随事务撤销，回滚后凭 HTTP ID 可查失败事件且 `operation_ref` 为空。同一发起人的同一命令可关联多次尝试，两个发起人复用相同 `command_id` 时结果互相隔离。
4. **change 与 worker 写入点。** 随 change 保存操作身份，接入合批关联和阶段计时。用两个操作进入同一批、同一来源分两次处理的样本验证正查与反查。加入同一用户的相反操作，验证零净变化时仍保留两个输入。覆盖投影回滚、失败后重试、rebuild 确认，以及重复投递的去重。
5. 实现社区 `logger.read`、三条查询及 Dash 日志页，执行页面验收。补验并列时间戳下的稳定分页、字段裁剪、读取审计、保留期边界和查询服务故障。Oban 明细过期后，仍可读取保留中的完成关联。
6. 开放入口前，在相同热点负载下比较接入前后的数据库写入量、请求 p95、worker 吞吐与积压，覆盖每批 128 条 change、不同 Ticket 扇出和同一 Ticket 重复命中，记录每批关联行数、数据库往返、事务持锁时间和重试成本。核对按操作身份、Job、社区加 Ticket 和时间窗分页的查询计划及耗时，并测量分批清理成本。结合容量与所需历史长度确定保留期和普通成功阶段的采样率。
