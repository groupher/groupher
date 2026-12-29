# Observer 与 Passport 重构计划

后续规划见 [Observer 与 Passport V2](observer-passport-v2.md)，涵盖范围授权、问题分组和证据浏览。

> 2026-12-14。首版让管理员从一类问题下钻到具体调用或事件，查看发生阶段、影响范围和证据。实施、验收及生产启用的状态见[实施基线](observer-passport-baseline.md)。

[并行执行计划](observer-passport-execution.md)列出 A 批分工、前置依赖、B2 到 C2 的中间库结构与逐批验收。

本文维护跨 Context 决策、数据库归属与实施顺序。[MCP Insights](../mcp/roadmap/insights.md)维护工具采集、反馈实验与页面验收。执行前记录目标提交。本文基线为 dev 的 `46a15b47c` 和 MCP 专项分支 `dude/mcp-sdk-phase1` 的 `39e7c00b2`，两者的 MCP 进度不同。可用 `git show 39e7c00b2:backend/api/lib/groupher_server/accounts/credentials.ex` 查专项实现。合入时保留专项分支已有的托管、授权及交付记录。

## 为什么拆分

当前社区日志由 CMS.Logs 持有，既写 Command 与 Ticket 的诊断事件，又处理检索、权限、读取审计和清理。新接入的 MCP、开放 API、Webhook 和 Publisher 都需要发现重复问题、确定影响范围、检查证据。共享这部分能力能让管理员先看到值得排查的问题，仍可直接查看原始记录。

当前 CMS.Passport 同时依赖用户、全局权限、社区管理员和文章共同编辑者。Observer 查询全站数据时只需要全局权限。把通用权限判断独立出来，让各业务域继续解释自己的资源关系。

## 谁负责什么

| Context  | 持有的事实与行为                                                   | 典型问题                         |
| -------- | ------------------------------------------------------------------ | -------------------------------- |
| Accounts | 账户、Credential、Grant、凭据管理审计                              | 谁给这份凭据增加了什么权限？     |
| Auth     | 认证、可信 actor、调用方身份与委托上下文                           | 本次请求代表谁？                 |
| Passport | Catalog、action 依赖、Scope、全局权限、权限集合与凭据上限判定      | 此身份在指定范围内拥有该权限吗？ |
| CMS      | 社区、文章、成员关系、Gate、Lifecycle、Command 与回执、Ticket 投影 | 这篇文章此刻可以编辑吗？         |
| Activity | 面向业务用户的活动记录                                             | 谁恢复了文档？                   |
| Analysis | 产品表现、贡献、流量与互动指标                                     | 社区有多少访客？                 |
| Observer | 诊断事件、凭据访问、工具调用、检测、发现、证据和清理               | 为什么大量访问量查询失败？       |

HTTP 运行日志继续提供进程和请求线索，Status Worker 负责站点可用性。业务活动、凭据管理记录和运行诊断分别遵守所属模块的写入与留存合同。

## Passport 与领域准入

遵循[现有 Scope 约定](../architecture/passport-request-scope.md)和 [Gate 合同](../feature/gate/README.md)。目标入口为 GroupherServer.Passport。简单操作直接使用 Passport，复杂资源由所属 Context 的 Gate 或 Policy 汇总判断。按业务需求选择封装。

以编辑已发布文章为例：

1. CMS Command 在原事务内锁定权威资源。CMS 加载文章作者、共同编辑、社区管理员及 Lord 事实，组合 Passport 提供的全局事实。Scope 绑定 actor 和目标资源，同一阶段复用批量读取结果。
2. CMS.Gate 选择该操作对应的 action，调用 Passport。Passport 校验范围、权限依赖、当前身份与凭据上限。受限调用必须命中目标社区的 Grant，高权限用户也受上限约束。公开 login、slug 仅作定位。
3. CMS.Gate 根据资源 Lifecycle、上级社区可写性、回收站状态和已发布文章编辑策略决定最终准入。CMS 执行写入和回执确认。GraphQL 字段预检通过后仍须执行资源准入。

Passport 持有 Scope 结构与一致性校验，领域入口提供已验证的事实。统一采用 global_scope、community_scope、article_scope、access_scopes，遵循[门面命名](../rules/naming.md)。

将现有 CMS.Passport.Store 按数据所有权拆分。GlobalPassport 的读取和版本化更新归 Passport，社区和文章成员写入、锁、版本冲突及事务仍由 CMS 管理。保留联合加载或等价批量查询能力，Passport 判定使用已准备的事实，避免反向进入 CMS 加载资源。比较拆分前后单次编辑、列表和连续多 action 的 SQL 次数与耗时。验证错误 actor、跨社区、撤权、空 Grant、并发修改及受限身份。

## 数据库归属与命名

目标前缀默认采用 Context 的 snake_case，经 [DBPrefix](../../backend/api/lib/helper/constant/db_prefix.ex) 统一引用。仅持久化业务事实的 Context 需要 schema。下表是目标清单，包含专项分支现状。按新合同直接切换，历史数据回填、双写和旧接口兼容均排除在范围外。

| 当前                                                          | 目标                                  | 说明                                                                                        |
| ------------------------------------------------------------- | ------------------------------------- | ------------------------------------------------------------------------------------------- |
| account 下的账户、credentials、credential_grants 等           | accounts 下同名表                     | 统一 Accounts 前缀，切换前清点所有引用                                                      |
| account.mcp_quota_buckets                                     | accounts.mcp_quota_buckets            | Phoenix 跨节点实时额度，Observer 仅消费拒绝结果。同步核对 mcp_graphql/quota.ex 硬编码前缀。 |
| account.credential_audit_events                               | accounts.credential_management_audits | 管理人、签发、轮换、撤销、授权前后值及操作结果                                              |
| account.credential_request_events                             | observer.credential_access_events     | API/MCP 的入口或字段准入结果与原因                                                          |
| cms.global_passports                                          | passport.global_passports             | 全局权限及版本事实                                                                          |
| cms.communities_admins、cms.article_co_authors                | 继续由 cms 持有                       | 领域成员关系                                                                                |
| statistics.community_contributes、statistics.user_contributes | analysis 下同名表                     | 产品贡献统计                                                                                |
| statistics.publish_throttles                                  | cms.publish_throttles                 | 发布限流运行状态                                                                            |
| cms.logger_events                                             | observer.diagnostic_events            | Command、Ticket 投影的执行阶段、结果、耗时和关联线索                                        |
| cms.logger_inputs                                             | observer.ticket_projection_inputs     | 一次批次事件实际领取的变更、Ticket、发起者和操作关联                                        |
| cms.logger_read_audits                                        | observer.diagnostic_read_audits       | 谁在何时以何种筛选查看日志、统计或详情，是否获准                                            |
| 新建                                                          | observer.findings                     | 各来源共享的问题记录                                                                        |
| MCP 接入时新建                                                | observer.mcp_calls                    | 一次工具调用的脱敏摘要                                                                      |
| 反馈验证后再建                                                | observer.mcp_feedbacks                | 关联公开调用引用的 Agent 反馈                                                               |

保留历史迁移的可重放性，新增迁移按目标结构切换。A 批同时搜索 DBPrefix 调用、字面量前缀和限定表名。旧审计缺少 mode 或 type 时按约定跳过历史导入，禁止从自报字段推断。同步专项提交的 `docs/auth/credential-grant-model.md`。

前缀调整涉及 Ecto schema、migration、原生 SQL、外键、索引、约束、权限、测试清理和部署脚本。按对象归属逐批核对，尤其先移出 publish_throttles，再处理 statistics。检查空库完整建库和目标版本升级。若当前环境有需保留的业务数据，先确认切换条件。历史兼容范围与实际环境的数据删除授权分别处理。

### 凭据字段合同

专项分支当前用 type 表示 api/mcp，source 表示 manual/oauth。实现时一次切换 Credential、管理审计、访问记录及其消费方。生成的 GraphQL 类型、枚举、Dash 表单、OAuth、授权匹配、seed 和测试同步更新，防止同名 type 仍按旧含义判断。

| 字段                   | 含义与来源                                                                                                |
| ---------------------- | --------------------------------------------------------------------------------------------------------- |
| mode                   | api 或 mcp。Credential 和管理审计取凭据用途，访问事件取服务端实际入口。工具专表已有固定用途时省略常量列。 |
| type                   | manual 或 oauth。服务端从可信凭据取得，未识别时留空。                                                     |
| client、client_version | 客户端自报名称和版本，可缺省，限长后仅供诊断。与 OAuth client_id 分开。                                   |
| transport              | http 或 stdio，仅在能可靠观察时填写。                                                                     |
| action                 | 实际检查的权限项，由服务端确定。                                                                          |

后续新增访问方式时扩展统一枚举。Webhook 出站投递等场景按自身协议建模。凭据管理成功审计与变更同事务，失败审计沿用回滚后的记录路径。访问事件写入失败记录运行日志，原请求结果照常返回。一个 HTTP 请求可能检查多个根字段，按授权决策计数。拒绝发生在凭据识别前也应能按 mode 排查。

## 诊断写入与读取

### Command

[Receipt Runner](../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex) 解释 committed、recovered、unknown、rolled_back 等结果，提供稳定操作引用和请求线索。Observer 通过公开 Facade 尽力记录，事务内沿用 savepoint 隔离可恢复的诊断写入失败。保留失败或异常路径的原始错误。unknown 路径的 operation_ref 可以为空。采集时补齐内部 initiator_type，按[回执唯一键](../architecture/cms-command-confirmation.md) initiator_type、initiator_key、command_id 批量核对当前终态。按[两段留存](../architecture/cms-command-confirmation.md#6-两段-retention)区分结果过期与身份过期。前 24 小时可恢复原确认；24 小时至 30 天保留操作身份，单独标记原结果不可恢复；30 天后身份可被删除。缺键或已无权威身份记录时标为无法确认，排除在已证实的持续异常数之外。批量查询失败时整轮检测失败，保留上次结果，禁止据此消退。

### Ticket 投影

一次任务可以领取多条变更，一条变更又可能涉及多个 Ticket。假设同一批次包含 Alice 对 A、B 的变更和 Bob 对 B 的变更。按 Bob 和 A 联合筛选应返回空。必须在同一条输入上匹配两个条件，避免把批次内任意人和任意 Ticket 拼在一起。

1. [InteractionIntents](../../backend/api/lib/groupher_server/cms/tickets/interaction_intents.ex) 持有业务事务、锁和领取逻辑。记录 lock_wait，刷新投影及缓存，记录 published，再 acknowledge。成功时待处理输入会被消费，诊断关联需在确认前落库。
2. CMS 构造事件和输入快照，Observer 在调用方同一 Repo 事务内原子保存，关联失败时让确认事务回滚。失败分支在原事务回滚后另开事务记录 failed 和输入。失败诊断写入异常仍保留原业务错误。
3. [FeedbackRebuild](../../backend/api/lib/groupher_server/cms/tickets/feedback_rebuild.ex) 的 rebuilt 路径同样核对输入和确认顺序。按稳定事件标识去重，真实重试保留独立尝试。两次失败后成功应显示两次失败尝试，已恢复变更从待处理影响数中剔除。

### 读取、清理与隔离

社区页面沿用 logger.read，按用户查询另需 logger.user.read。校验 actor、社区和 Scope 的一致性。保留现有 GraphQL 列表、统计、详情、时间窗、游标和读取审计。社区 Findings 只在单社区内计算，详情和证据再次鉴权。平台 MCP Insights 使用 global 的 mcp.insights.read，后续管理操作增加依赖 read 的 mcp.insights.manage。验证仅有全局权限、没有社区管理身份的用户可进入平台页面。

鉴权先于聚合，同时约束标题、分组、指标、筛选和证据。只有 logger.read 时，禁止通过修改 URL、按人分组、直接访问证据或标题推断用户级结果。验收覆盖仅社区读、附加用户读、跨社区、仅全局读四组。

各类明细按自身留存配置分批清理，诊断事件删除时清除关联输入，读取审计按自身期限处理。MCP 明细和准确统计均限最近 30 天。公开接口、MCP 摘要与复制内容只用已验证的 login、社区 slug 及公开引用。内部业务关联遵守[账户身份约定](../architecture/account-identity.md)。

## Observer → Detector → Finding → Evidence

Detector 是一种具体问题的检测逻辑。Finding 表示同类问题的一条稳定记录。Evidence 是支持判断的可查询事件、请求或调用。首版用普通 Elixir 模块和一个小型 behaviour，无需动态配置平台。

| Detector 回调草案 | 职责                                                                                                                     |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `key/0`           | 稳定的检测器标识                                                                                                         |
| `detect/1`        | 接收可信范围与时间窗，返回 `{:ok, candidates}` 或 `{:error, reason}`。候选包含分组维度、标题、类别、命中依据和影响指标。 |
| `evidence/3`      | 接收有权限的查询上下文、发现与分页筛选，返回带证据的分页结果或错误。与 detect 共用匹配查询。                             |

检测上下文固定环境、范围、目标社区、UTC 起止、入库截止和检测版本。候选包含稳定分组、命中时间、依据和带单位的指标。证据区分检测时的异常事实与当前恢复状态，标注复查时间。

每个检测范围（含具体社区或固定全局标识）与 Detector 独立保存最近成功截止点、成功时间和检测版本。D1 先核对现有任务机制能否与 Findings 共用数据库事务；需要单独持久化时使用 observer.detector_states。按范围与 Detector 唯一定位状态行，首次并发写入也要原子判定。提交时核对当前版本并拒绝过时或重复窗口。发现更新、消退和推进截止点在同一事务内完成；零命中且从未创建过 Finding 时也推进。失败不推进。验收覆盖首次运行时 10:05 窗口先成功零命中，10:00 窗口后返回异常，最终仍无发现。

共享工作流负责调度、分组去重、状态、权限、分页约定和展示。各 Detector 负责具体查询、阈值、去重单位和恢复语义。优先消费已有诊断事实。需要回执终态时通过 CMS 的批量公开查询取得，避免逐条读取。由上层任务协调跨域查询，保持 Observer 写入路径独立于 CMS 回调。

- 发现用稳定公开 finding_id。分组键包含范围、来源、组件、detector 和归一化原因。detector_version 记录判定版本。环境共库时显式隔离环境。记录首次及最近命中、最近计算时间和 active。
- 定时重查窗口，按分组键幂等更新。只有对应范围的完整检测成功后，才将低于阈值的旧发现设为非活跃。任务失败保留上次结果。默认页展示活跃项，历史可查，证据到期明确提示。人工 Open、Resolved、Ignored 后续单独维护。
- 列表、详情、样例共用匹配逻辑、UTC 半开时间窗和入库截止时间。下钻沿用同一组条件。刷新时再更新窗口。影响单位分别显示操作、变更、Ticket、调用或凭据，缺失身份单列。
- 共享界面先展示标题、出现次数、影响范围、最近出现及触发依据，再下钻到来源证据。社区日志默认 Findings，可切换 Events。MCP Insights 默认 Findings，可切换 Traces。首版按次数、比例和最近出现排序。

| 检测场景                     | 判定与证据                                                                                                 |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------- |
| Command 结果长时间未确认     | 按逻辑操作去重，超过观察期后批量查回执，剔除已确认项。证据给出请求、操作和后续结果。                       |
| Ticket 投影持续失败          | 按变更关联 failed、published、rebuilt，分别统计失败尝试、受影响 Ticket 和未恢复变更。可下钻至 Job 和输入。 |
| MCP 参数错误集中             | 按工具、失败字段和错误码聚合。以工具调用为分母。只展示安全枚举摘要。                                       |
| MCP 授权拒绝率异常           | 对比同口径历史基线，样本不足时只展示拒绝事实。授权事件量与工具调用量分开。                                 |
| 后续 API、Webhook、Publisher | 分别处理凭据拒绝、投递重试与业务执行结果，沿用发现和证据界面。                                             |

## 分批执行

遵循 [Context 结构规则](../rules/be-context-module-structure.md)。新增 observer.ex 与 observer/、passport.ex 与 passport/ 并登记 strict Context。所有文件及目录使用小写 snake_case。Detector 合同使用 detector.ex，具体实现按 Owner 规范安放。跨 Context 只调用公开 Facade。

| 批次           | 执行范围                                                                                                                             | 交付检查                                                                                                                      |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------- |
| A · 基线       | 选定包含专项实现的目标提交，列出数据库引用、权限调用方、事务入口、消费者及现有 SQL 基线                                              | 形成每个旧对象到目标对象的清单，记录空库和升级路径。                                                                          |
| B · 权限与前缀 | B1 提取 Passport，B2 单独切换 Accounts 与共享额度，B3 单独调整 Analysis 和发布限流。各项独立验收。先验证调用合同，再按依赖更新消费者 | 全局、社区、文章权限矩阵和 SQL 对照通过。Observer 可先复用现有 Passport Facade，独立提取单独验收。                            |
| C · Observer   | 建立 observer 前缀，移动诊断存储、读取、清理和读取审计。凭据字段切换与访问事件迁入作为独立提交                                       | 验证 Command 诊断失败、Ticket 事务回滚与恢复、API/MCP 各自授权、管理审计和读取隔离。                                          |
| D · 共享发现   | 以 Command、Ticket 两个 Detector 验证共享工作流和社区 Findings → Events                                                              | 重跑无重复、恢复后消退、任务失败保留结果、跨社区和按用户过滤受控。                                                            |
| E · MCP        | 复用 D 的 Findings，按 [Insights 执行计划](../mcp/roadmap/insights.md) 交付 Traces、检测器与平台入口                                 | 采集验证可提前做。首版依赖共享发现和全局读取，反馈实验独立。                                                                  |
| F · 反馈与复查 | 托管反馈、人工处置、版本对照、脱敏回归说明与 CMS 产品关联                                                                            | 在本地用实际 Worker、Phoenix 和 Dash 验证，发布另行验收。 [F 批实施证据](evidence/observer-passport/mcp-insights-followup.md) |

其他渠道有具体使用场景时沿用同一发现与证据合同，按各渠道的请求边界独立验收。

每批按[验证指南](../infra/tooling/validation.md)记录提交、实际 SQL 与耗时、测试库和测试结果。用隔离数据库验证失败、重试及并发，按 [Dev Hub](../architecture/dev-hub-local-environment.md) 验证页面。代码和数据库合同配套发布，先在隔离环境演练恢复。共享任务异常时暂停检测并保留已有结果。合入后分别更新 Passport、Diagnostics、Analysis 和 MCP 的现行指南，写明生产待验项。
