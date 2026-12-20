# Resolver 与 Context 后续修复

> 阶段记录。当前入口见[模块说明](../README.md)。

本文记录 [Resolver Context 接口命名审计](resolver-context-api-naming-audit.md) 的后续批次、实施边界和验收条件。首轮盘点描述迁移前行为，实施记录见文末。

## 1. 明确授权错误合同，再逐入口迁移

先按公开入口盘点未认证、已认证但无权限、目标不存在或属于其他社区、授权配置或上下文错误这四类情况。记录 CMS 直调和 GraphQL/HTTP 各自的返回值。首批核对 [ReviewBot 授权](../../../backend/api/lib/groupher_server/review_bot/authorization.ex)、[写命令](../../../backend/api/lib/groupher_server/review_bot/commands/update_config.ex)、[AlertWall 读](../../../backend/api/lib/groupher_server/alert_wall/query.ex)和[写](../../../backend/api/lib/groupher_server/alert_wall/commands/resolve.ex)，以及[回收站行为矩阵](resolver-context-api-naming-audit.md#社区回收站保持现有读写行为)。

- ReviewBot 已在读取链路的 Passport scope 加载处处理 `:invalid_scope`。写入口对空 actor 和 platform scope 当前返回 `invalid_config`，是否调整单独决定。
- AlertWall 两处从 Passport scope 开始核对错误如何透传，确认真实入口能产生哪些情况。只有能明确归因于身份或权限的错误才映射为拒绝，保留 action/scope 配置错误和其他故障的原始含义。
- 回收站沿用审计矩阵。普通详情在无权限或记录跨社区时返回 `binding_not_found`，Doc 详情两种情况都返回 `resource_not_found`；普通分页和 Doc members 在无权限时返回 `permission_denied`。写入口区分权限拒绝、缺本地 binding 和缺 lifecycle。任何对外错误变化都按入口单独确认。

验收时用同一资源和有、无权限的 actor 比对结果，再单测跨社区、合法但不存在的记录及配置异常。断言领域 reason 和公开入口约定的错误码；确认拒绝发生在写入前。

## 2. 补齐 Import 根接口输入合同

[CMS 根接口](../../../backend/api/lib/groupher_server/cms.ex) 的部分兜底会把 community 形状错误报成 actor 或 principal 错误。`fail_doc_import/5` 收到非字符串的 `code` 或 `message` 时，也可能落不到 [Jobs.fail/4](../../../backend/api/lib/groupher_server/cms/import/jobs.ex) 的有效子句。先定义支持的输入与 typed error，再处理参数校验优先级。

分别验证 community、用户 actor、服务 principal 和操作参数，每条负向用例只改一个输入，断言精确 reason 且无持久化变化。保留 adapter 验证 claims、根构造器校验形状、服务操作校验 principal 的分工，并回归合法 GraphQL 请求的现有错误码及成功路径。

## 3. 核实并删除无调用的根委托

扫描从 [CMS 根接口](../../../backend/api/lib/groupher_server/cms.ex) 的 `error_cat_custom/0,1`、`error_cat_invalid_requirement/0,1`、`error_cat_missing_passport/0,1` 和 `unsupported_community_trash_thread_error/0` 开始。这些名字是待复核候选。

结合 AST、编译引用和文本搜索核对别名、函数捕获、`apply/3`、宏、委托链、动态调用和导出断言。按模块与 arity 记证据，逐批删除确认无消费者的声明，再编译并运行相关合同检查。

## 4. 扩大 Resolver 边界检查的覆盖面

保留[现有门禁](../../../scripts/check-resolver-boundary.mjs)。新增报告范围，识别 schema 内联业务调用、通过别名访问内部模块、函数捕获和 batch 回调。检查样例应能发现 schema 直查 Repo 和 batch 直接调用内部模块，同时允许类型匹配、ErrorCat pattern 和分页转换。先输出带文件、行号及调用目标的清单，处理存量后再按规则启用阻断。

## 5. 迁移仍绕过根接口的调用

- [标签批量标题读取](../../../backend/api/lib/groupher_server_web/resolvers/cms/communities.ex)接到 CMS 根接口。验证多条记录仍合批，标题与缺失值行为保持一致。
- [Dashboard schema 字段](../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex)通过 CMS 根接口读取主题与第三方分析配置。回归默认主题、自定义主题和分析配置的现有返回形状。
- [OpenGraph resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/open_graph.ex)与 HTTP 链接预览共用元数据读取入口。迁移前确认两条路径的调用方与失败行为，保留各自的响应格式。

检查器报告可先于迁移交付。每类调用迁完后跑对应行为测试和边界检查，再评估是否开启新增门禁。

## 执行顺序与交付条件

1. 首先保留检查器的迁移前基线。下方已固定源提交和三个命中点，可从 Git 提取测试输入，无需冻结当前分支。
2. AlertWall 授权、Import 输入、委托动态复核、检查器报告可独立开工。AlertWall 先补根入口和 GraphQL 行为用例；Import 同批覆盖 Phoenix 与实际 Import Worker 调用；委托按签名复核通过后分批删除。共改 `cms.ex` 的批次限定各自改动范围，依次交付。
3. 标签、Dashboard 可以分别实施，不依赖新检查器落地。OpenGraph 先用现有适配器固定 GraphQL 和 HTTP 行为，再同批落地 Context 注册、根 facade、实现目录和两个调用点。迁移完成后，用检查器复查当前源码中对应旧调用已消失。
4. 报告模式先交付。只有对应规则通过全量检查和迁移后验收，才单独晋级门禁；任一规则的存量不阻止其他满足条件的规则晋级。

| 工作项                     | 开工后的首个产物                                       | 进入实现的条件                                                                     | 完成条件                                                                                   |
| -------------------------- | ------------------------------------------------------ | ---------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| 授权错误                   | 已完成下方现状与目标矩阵                               | 社区读可直接开工；写入口先加 actor 前置校验的根入口回归，再验证社区 scope 加载映射 | 目标矩阵逐条验收；写入口的无效 actor 在进入流水线前返回 4353，合法 actor 的既有结果保持    |
| Import 输入                | 已完成下方逐 API 输入合同、目标错误码与优先级          | 根校验可直接开工，交付范围包含 Phoenix GraphQL 与 Import 客户端的错误合同测试      | 根接口拒绝不产生写入；Phoenix 返回新数值码；Import Worker 保持原通用失败分类与两个冲突分支 |
| 无调用委托                 | 首轮七个签名静态零引用，逐签名删除条件见下方合同       | 复核当前 diff、名称生成、动态分发和已知外部契约；每个 arity 独立通过才排入删除批次 | 编译确认目标导出移除，底层构造器、错误码及公开行为保持                                     |
| Resolver 检查器            | 按下方合同交付报告模式、迁移前固定样例和当前树全量报告 | 可直接做报告模式；旧调用用固定基线验收，与迁移进度无关                             | 按规则核对覆盖、误报和存量，满足晋级条件的规则单独启用阻断                                 |
| 标签、Dashboard、OpenGraph | 已完成下方调用方、目标入口和验收合同                   | 按三条路径分别实施；OpenGraph 先用现有适配器固定两个入口的响应基线                 | 标签锁定批量查询次数；Dashboard 锁定六个字段的覆盖；OpenGraph 分别验收 GraphQL 与 HTTP     |

## 验收入口

- 授权改动从 `backend/api` 执行 `mix test test/groupher_server/review_bot/authorization_test.exs test/groupher_server_web/schema/review_bot_alert_wall_mutation_test.exs test/groupher_server/cms/articles/community_trash_command_test.exs test/groupher_server_web/query/cms/articles/community_trash_test.exs`。按实际改动补选该入口新增的行为测试。
- Import 输入改动从 `backend/api` 执行 `mix test test/groupher_server/cms/import_entry_test.exs test/groupher_server_web/query/cms/import_test.exs`。根接口与 HTTP 的断言分开，保留各层自己的错误码。
- 委托删除从 `backend/api` 执行 `mix compile --warnings-as-errors`，再跑受影响模块的合同测试。边界检查和路径迁移从根目录执行 `pnpm check:resolver-boundary` 和 `pnpm check:backend-context-v2`；报告模式的命令随实现登记。文档与架构检查参考[验证矩阵](../../infra/tooling/validation.md)。

## 首轮盘点结果

范围为审计点名的 ReviewBot、AlertWall 审核与社区回收站，四组委托候选，以及标签、Dashboard、OpenGraph 三条迁移路径。以下结果来自当前工作区的源码、现有测试和静态扫描，未重新执行 HTTP 或数据库测试。

### 授权错误现状

以下 GraphQL 数字指 `errors[].extensions.code`。外层登录中间件先于 resolver 执行。没有当前用户且无凭据错误时，下面的顶层审核与回收站字段返回 `account_login`（4301）；过期或无效凭据另走各自认证错误。表中“无 actor”指绕过 GraphQL 后的业务直调。除特别说明外，已登录调用返回领域错误对应的同一数值。[登录中间件](../../../backend/api/lib/groupher_server_web/middleware/authorize.ex) · [错误编码](../../../backend/api/lib/groupher_server_web/error_response.ex)

| 入口                                                             | 业务直调无 actor / 已登录无权限                                                                                                                       | 不存在、跨社区或配置错误                                                                                                                                                                                                   | 处理建议                                               |
| ---------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| `reviewBotConfig` / `ReviewBot.community_config/3`               | 两者均为 Passport `permission_denied`（4353）                                                                                                         | platform scope 在 resolver 为 `invalid_config`（7402），根入口为 4353；有权但无社区配置为 `config_not_found`（7401）；Passport scope 加载仅转换 `:invalid_scope`，其余错误透传                                             | 保留现行分层                                           |
| `updateReviewBotConfig` / `ReviewBot.update_config/6`            | 合法社区 scope 配空 actor 直调为 `invalid_config`（7402）；合法 actor 无 `review.configure` 为 4353                                                   | platform scope 在 resolver 和根入口均为 7402；命令先准备配置参数，再做授权                                                                                                                                                 | 冻结现状；若改空 actor 行为，单独确认                  |
| `alertItems`、`alertItem`、`alertItemReports` / AlertWall 审核读 | 社区分支无 actor 直调为裸 `:invalid_scope`，无 `review.read` 为 4353；平台分支走共享 Passport 检查，无 actor 或无 `review.platform.read` 为 4353      | item 不存在或 ID 无效为 `item_not_found`（7602）；item 存在但对应社区行缺失时读路径为 4353。详情和 reports 按 item 所属社区授权，无 A 社区入参；列表按 scope 过滤。社区 slug 解析失败由 FrontDesk 返回，发生在列表授权之前 | 优先明确社区分支裸错误的映射。保留缺项与拒绝的现有区别 |
| `resolveAlertItem` / `AlertWall.resolve_item/5`                  | 对有效、打开且版本匹配的 item，空 actor 直调先到仅接受 `%User{}` 的 Receipt，可抛 `FunctionClauseError`；社区和平台的有效 actor 缺各自权限时返回 4353 | item 或对应社区行缺失为 7602；item 已关闭、版本不符或命令参数无效为 `invalid_item`（7601），准备阶段可能先于授权失败；GraphQL 无效 ID 可由解析先返回 7602                                                                  | 修复命令入口与社区 scope 加载两个位置，分别验收        |
| `communityArticleTrash` 普通详情                                 | 两者均为 `binding_not_found`（6020）                                                                                                                  | A 有权限、读取 B 的记录，或 ID 无效，同为 6020                                                                                                                                                                             | 保留现行详情合同                                       |
| `communityArticleTrash` Doc 详情                                 | 两者均为 Gate `resource_not_found`（4601）                                                                                                            | A 有权限读取 B 的记录，或 ID 无效，同为 4601                                                                                                                                                                               | 保留现行详情合同                                       |
| `communityArticleTrashItems` 普通与 Doc 分页、Doc `pagedMembers` | 两者均为 Gate `permission_denied`（4616）。GraphQL `pagedMembers` 从已通过顶层详情的父对象进入，直接成员入口单独验收                                  | 分页限定当前社区；A 有权但向成员入口传 B 的记录为 4601；显式 revision 不匹配走 Doc 状态冲突                                                                                                                                | 保留 4616，区分成员入口前置条件                        |
| `hideCommunityArticle` / `restoreCommunityArticle`               | 有效社区、支持 thread 时，两者均为 4601                                                                                                               | thread 不匹配为 4601；不支持的写入 thread 在用例层为 6033；缺本地 binding 为 6020，缺实际 lifecycle 为 4604。社区引用解析失败先由 FrontDesk 返回                                                                           | 保留分支与优先级                                       |

社区 AlertWall 的读路径与写入授权阶段都原样透传 scope 或 Passport 查询错误。写入口无 actor 可能先在 Receipt 处失败。对能进入 GraphQL 格式化的裸错误，`GeneralError` 会输出 `unexpected_error`（4034）。无 actor 的真实 HTTP 请求先由登录中间件拦截。实施时分别验根入口和授权阶段，再用真实 GraphQL 登录、无权限与缺资源用例核对公开合同。[AlertWall 读写入口](../../../backend/api/lib/groupher_server_web/resolvers/alert_wall.ex) · [GraphQL 兜底](../../../backend/api/lib/groupher_server_web/middleware/general_error.ex)

### 授权错误目标与验收

AlertWall 社区审核读、写在**加载社区 Passport scope** 时，将 `{:error, :invalid_scope}` 转成 Passport `permission_denied`（4353）。匹配限定在加载这一步，`passport_allowed?` 返回的错误、其他加载错误和平台授权逻辑照旧。

**写入口采用前置 actor 校验。** 在 [Resolve.execute/5](../../../backend/api/lib/groupher_server/alert_wall/commands/resolve.ex) 通过现有命令参数 guard 后、进入 CommandPipeline 前，要求 actor 是带正整数 ID 的 `%User{}`。空 actor 或无效 actor 返回 4353，适用于社区和平台 item，且不读取 item 或创建 Receipt。命令参数 guard 仍优先返回 7601；非法 actor 在参数形状合法时优先于 item 查找、状态检查和 command ID 校验。合法 actor 沿用现有 prepare、Receipt、Gate 顺序。此处不改共享 Receipt 实现。下表的数字是目标 ErrorCat code，GraphQL 验收对应字段的 `errors[].extensions.code`。

**根入口集成测试与授权阶段单测分开。** 根入口直调用无效 actor 验证 4353，并确认未读 item、未写 Receipt。这条请求不会进入授权阶段。新增 AlertWall 内部模块 `GroupherServer.AlertWall.Authorization`，社区审核读、写共用 `check_community(actor, community, permission)`。该函数用默认 Passport 回调委托同一模块的 `check_community/5`，后两参为 `load_scope.(actor, community)` 和 `allowed?.(actor, scope, permission)`。测试直接调用这个内部函数，公开 AlertWall API、GraphQL 参数和平台授权路径保持现状。

授权阶段单测覆盖两组可控结果：加载返回 `{:error, :invalid_scope}` 时，断言返回 4353，且未调用权限检查；加载成功后若权限检查返回 `:permission_scope_mismatch`、`:invalid_scope` 或其他错误，断言原样透传。另用一种非 `:invalid_scope` 的加载错误锁定透传。公开入口的固定 permission 不用于构造这些人为错配。

| 入口                                                               | 保持或改变                                                  | 目标                                                                                                                                                                                                  | 验收用例                                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------------ | ----------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 审核与回收站顶层 GraphQL 字段                                      | 保持                                                        | 无当前用户且无凭据错误 → `account_login` 4301；无效或过期凭据保留各自认证错误                                                                                                                         | 无登录、合法字段参数，断言 4301。读写各跑代表入口；与根入口传 nil 的用例分开                                                                                                                                                                                                     |
| ReviewBot 读                                                       | 保持                                                        | 根入口空 actor、无 `review.read`、platform scope → 4353；已登录 GraphQL platform → `invalid_config` 7402；有权但缺社区配置 → 7401                                                                     | 根入口三个拒绝场景分别断言 reason/code。GraphQL 用有效 actor 分别请求 platform 和缺配置的社区；有社区配置时返回该行                                                                                                                                                              |
| ReviewBot 写                                                       | 保持                                                        | 根入口空 actor、根或已登录 GraphQL platform scope → 7402；合法社区配置输入、无 `review.configure` → 4353                                                                                              | 两个 7402 用例各只改 actor 或 scope；无权限用例提供合法参数和新 command ID，断言配置与版本没变                                                                                                                                                                                   |
| AlertWall 社区审核读 `alertItems`、`alertItem`、`alertItemReports` | **改变 scope 加载错误**，其他保持                           | scope 加载的裸 `:invalid_scope` → 4353；有效 actor 无 `review.read` 仍为 4353；缺 item 或无效 item ID → 7602；item 关联社区行缺失仍为 4353；社区列表无法解析 slug 仍走 FrontDesk（无匹配社区为 5504） | 对有效社区 scope、有效 item 分别传 nil 调三个根入口，断言 typed 4353；再用已登录无权限 actor 请求三字段。用有权 actor 验证成功、未知 item 和未知 slug；带 A 社区权限访问 B 的 item 仍按 B 授权                                                                                   |
| AlertWall 社区审核写 `resolveAlertItem`                            | **新增 Receipt 前的 actor 校验，并收窄 scope 加载错误转换** | 空或无效 actor → 4353；scope 加载的裸 `:invalid_scope` → 4353；无 `review.decide` 仍为 4353；合法 actor 查不到 item 或关联社区 → 7602；已关闭或版本不符 → 7601；GraphQL 无效 ID → 7602                | 用合法参数和有效 item 直调根入口，分别传 nil、错误类型和无有效 ID 的 User，断言 4353、无 item 查询或 Receipt 写入。再验无效命令参数优先 7601，以及合法参数、坏 actor 加未知 item 仍为 4353。独立验证授权阶段的窄映射。GraphQL 用有权/无权 actor 对照，拒绝不改变 item 状态和版本 |
| AlertWall 平台审核读写                                             | 保持平台授权；写入共用 actor 校验                           | 平台写入无效 actor 直调 → 4353；缺对应平台审核权限仍为 4353；合法 actor 查不到 item → 7602；写入状态或版本不符 → 7601                                                                                 | 使用 community_id 为空的平台 item 和平台权限 fixture。直调核对 actor 校验，GraphQL 核对有权允许、无权拒绝                                                                                                                                                                        |
| AlertWall 社区 Passport 检查异常                                   | 保持                                                        | 检查动作时的 `:permission_scope_mismatch` 及其他检查错误原样返回；已有 typed code 保留；进入通用 GraphQL 兜底的裸错误仍为 4034                                                                        | 在 Passport 合同或授权阶段测试中覆盖 scope/action 不匹配，断言未被转成 4353；无需用伪造的 GraphQL 参数触发固定 action                                                                                                                                                            |
| 普通回收站详情                                                     | 保持                                                        | 无权限、不存在或 A 有权但读取 B 的记录 → `binding_not_found` 6020                                                                                                                                     | 同一真实记录分别用无权 actor 和跨社区组合请求，另用有权 actor 从所属社区成功读取；三者独立断言                                                                                                                                                                                   |
| Doc 回收站详情                                                     | 保持                                                        | 无权限、不存在或 A 有权但读取 B 的记录 → `resource_not_found` 4601                                                                                                                                    | 分开构造无权限与跨社区，核对 GraphQL 4601；同社区有权读取成功                                                                                                                                                                                                                    |
| 普通与 Doc 回收站分页                                              | 保持                                                        | 无对应读取权限 → Gate `permission_denied` 4616；有权结果仅含请求社区的记录                                                                                                                            | 同一请求社区、普通与 Doc 分开测试。分别用有权和无权 actor，并准备 B 社区记录验证隔离                                                                                                                                                                                             |
| Doc 成员 `pagedMembers`                                            | 保持                                                        | 根入口有效社区但无权限 → 4616；A 有权但传 B 记录 → 4601；同社区记录 revision 冲突 → `docs_state_conflict` 4569                                                                                        | 根入口用已解析的社区验证拒绝与跨社区；GraphQL 从合法父记录进入，分别传正确和错误的显式 revision                                                                                                                                                                                  |
| 回收站 hide / restore                                              | 保持                                                        | 无权限或文章 thread 不匹配 → 4601；用例层不支持的 thread → 6033；有权且缺本地 binding → 6020；binding 存在但缺 lifecycle → 4604。普通恢复 revision 格式不符合合同 → 6032，记录/revision 不匹配 → 6031 | 各错误独立构造。跨社区写使用有权 actor、匹配 thread、有效文章状态及恢复 revision `"1"`。缺 lifecycle 用有本地 binding 的文章。写拒绝后检查无意外变更，同 command ID 的成功重试仍只生效一次                                                                                       |

社区引用解析发生在后续授权之前。ReviewBot、AlertWall 列表和回收站对无法解析的社区保持 FrontDesk 的现有错误，常规未找到是 `Community.not_exist`（5504）。业务用例不得把该错误全局改成权限拒绝。ReviewBot、回收站与平台审核的保持项是回归范围，已有覆盖可复用。

### 委托静态核查

使用 `git ls-files --cached --others --exclude-standard` 取受跟踪及未被忽略的文件，从当前工作区读取内容；对 **2,746 个 `.ex` / `.exs` 文件**执行 `Code.string_to_quoted/2` 和 AST 遍历，解析失败 0。扫描函数名和 literal atom，覆盖显式调用、别名、捕获、literal `apply/3`、导出断言、委托和测试。另用 `git grep` 对照受跟踪文件的文本命中，排除文档和锁文件。

| CMS 候选签名                                 | 定义命中 | 定义之外的源码命中 |
| -------------------------------------------- | -------: | -----------------: |
| `error_cat_custom/0`、`/1`                   |        2 |                  0 |
| `error_cat_invalid_requirement/0`、`/1`      |        2 |                  0 |
| `error_cat_missing_passport/0`、`/1`         |        2 |                  0 |
| `unsupported_community_trash_thread_error/0` |        1 |                  0 |

七个签名均为 **仓库内静态零引用**。编译期拼装函数名、跨仓库消费者和已发布版本的外部调用超出本次扫描范围。删除批次检查已知发布入口和动态分发后，只删除确认无消费者的根委托，保留下游仍在使用的 ErrorCat 构造器。删除后的编译与合同检查留给实施批次。

### 迁移调用方清单

| 路径              | 已核实的服务端入口和消费者                                                                                                                                                                                                                                                                                                                                                                                                                                           | 迁移时保留的行为                                                                                                                                                   |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 标签批量标题      | GraphQL `CommunityTag.group` → `community_tag_group_title/3` → batch `CMS.Communities.tag_group_titles/2` → Tags。当前查询消费者包括 Core [TagFields](../../../frontend/core/schemas/pages/article.fragments.ts) 的文章片段，以及 Dash [DashboardTagFields](../../../frontend/core/unit/DsbThread/schema/fragments.ts) 的标签组和写入返回。Dash [CMS loader](../../../frontend/workspace/src/server/cms.ts) 通过 `DashboardTagsSchema.communityTagGroups` 读取标签组 | batch callback 的 opts/ID 列表签名、已预加载标题和已有 group 字符串的快速路径、缺标题返回 nil。以多组 ID 触发真正的 batch fallback；已有标签组测试可作查询行为基线 |
| Dashboard 主题    | 顶层 `themePresets` → `ThemePreset.options/0`，由 Dash [主题路由](../../../frontend/workspace/src/routes/$community/appearance/theme.tsx)调用 `loadThemePresets`。布局的 `themePresetBase`、`themeTokens`、`themePresets` 分别调用 `custom_base_preset/1`、`resolve/2`、`options/1`，由 Core [社区查询](../../../frontend/core/schemas/pages/community.ts)、Dash 主题编辑及社区页面主题 CSS 消费                                                                     | 顶层注册表和带自定义项的布局结果分别验收；默认、自定义、未配置的字段值保持一致                                                                                     |
| Dashboard 分析    | 顶层 `thirdPartyAnalyticsProviders` → `ThirdPartyAnalytics.providers/0`，由 Dash [第三方集成](../../../frontend/core/unit/DsbThread/ThirdPart/index.tsx)消费。Dashboard `enabledThirdPartyAnalytics` → `enabled_valid_configs/1`，由 Core 社区查询选择并通过 [SSR parse](../../../frontend/core/lib/ssr/parse.ts)传递；本次确认到读取和传递层                                                                                                                        | 区分 provider 注册表与社区配置过滤。以启用且配置有效、停用、启用但配置无效作为对照                                                                                 |
| OpenGraph GraphQL | `openGraphInfo` 要求登录 → [resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/open_graph.ex) → `Helper.OgInfo.get/1`；已找到浏览器消费者 Dash [媒体报道编辑](../../../frontend/core/unit/DsbThread/logic/useBaseInfo/useMediaReports.ts)                                                                                                                                                                                                          | 保留 GraphQL 字段、错误形状和登录要求                                                                                                                              |
| OpenGraph HTTP    | `GET /api/og-info` → [OG controller](../../../backend/api/lib/groupher_server_web/controller/og_controller.ex)。成功主路径使用配置的 OpenGraph adapter；`OgInfo.get/1` 只在失败回退里参与取图标。仓库内确认 [controller 测试](../../../backend/api/test/groupher_server_web/controller/og_test.exs)命中该路由，未找到按此 URL 调用的前端源码；外部调用情况未知                                                                                                       | 先确认两条路径可以共用哪一层。保留 Editor.js 的 `success/meta/image.url` 形状、失败回退、URL 安全校验和适配器边界。分别跑 GraphQL 与 HTTP 回归                     |

授权目标与验收已列在上方。候选委托的删除前复核和边界扫描报告仍可独立推进。实施前按当前分支核对调用名和合同。

## Import 根接口目标合同

这是实施目标。当前 [CMS 根接口](../../../backend/api/lib/groupher_server/cms.ex) 的若干兜底会把坏 community 归为身份错误，坏 UUID 可能进入 Ecto 查询。`start` 的非 map 输入不匹配 `Jobs.create/3` 的 guard，会触发 `FunctionClauseError`。map 缺少被直接读取的必需 atom 键时，例如 `:preview_ref`，可触发 `KeyError`。非列表 `documents` 则有下游 4001 分支。非字符串 `fail` 参数也可能触发 `FunctionClauseError`。根接口应在调用下游前返回 typed error。业务内容与状态仍由 [Jobs](../../../backend/api/lib/groupher_server/cms/import/jobs.ex)、[Staging](../../../backend/api/lib/groupher_server/cms/import/staging.ex)、[DocValidator](../../../backend/api/lib/groupher_server/cms/import/doc_validator.ex) 和 [Apply 工作流](../../../backend/api/lib/groupher_server/cms/doc_tree/workflows/import.ex)校验。

### 错误码与先后顺序

| 目标 reason                                           |        code | 触发条件                                                                                                                                   |
| ----------------------------------------------------- | ----------: | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `import_actor_not_found`                              |        4525 | 用户入口没有带有效正整数 ID 的 `%User{}`；Apply 重查 Job 原 actor 缺失时保留同一码                                                         |
| `import_service_principal_invalid`                    |        4585 | 构造器的 claims 形状不对，或服务入口的 principal 类型、字段、audience、scope 不合约                                                        |
| `import_community_invalid`（新增）                    |        4586 | community 参数不是带正整数 ID 的 `%Community{}`；不接收 ID、slug、普通 map 或未持久化的空 struct                                           |
| `import_input_invalid`（新增）                        |        4587 | 根参数形状无效，包括 `job_ref` 格式、缺必填键、批大小、非 map 元素、错误类型。使用安全的字段路径指出失败位置，避免回显正文、凭据或原始输入 |
| `import_job_not_found`                                |        4524 | 合法 job_ref 通过入口校验后，当前社区找不到该 Job，包括引用属于别的社区                                                                    |
| `target_revision_conflict` / `import_intent_conflict` | 4579 / 4580 | 合法输入进入领域后目标过期，或同一 preview 重试的 actor/意图冲突，保留原映射                                                               |

4586/4587 是本计划指定的新 CMS 错误码，当前源码未占用；实现时在 CMS ErrorCat 注册并跑错误码唯一性检查。域错误继续以 `{:error, %ErrorCat.Error{}}` 返回，GraphQL 在走到这些分支时使用相同的 `extensions.code`。

1. 用户入口先校验 actor 形状，服务操作先校验 principal 形状及权限。两者失败分别返回 4525/4585，即使 community 和其他参数也坏。
2. 再校验 community 形状，随后校验 job_ref，最后校验该操作的负载。没有 job_ref 的入口跳过该步。UUID 只接受标准 36 字符带连字符的 UUID 字符串，大小写均可并归一。拒绝空值、整数、裸 16 字节和非标准字符串。当前 Ecto 能转换裸 16 字节 binary，拒绝它是有意收紧；本仓库的 Ecto 版本原本就不接受 32 字符无连字符 hex。合法 UUID 找不到 Job 才是 4524。
3. 入口形状校验不读写数据库。随后保留领域流程：start 在查 preview/Job 前通过 Gate，get 在查 Job 前通过 Gate，服务操作按社区与 UUID 查 Job。Apply 未完成时仍重查原 actor 并重新授权；完成态重放保留当前行为。已有业务校验和事务顺序不变。
4. 4586 只表示参数形状错误。有效 ID 对应的社区已不存在时，用户入口沿用 Gate 的资源不存在合同。删除 `Jobs.create/3` 里的 `Repo.one!(… FOR UPDATE)` 预锁，由 [Gate 工作流准入](../../../backend/api/lib/groupher_server/cms/gate/access/query.ex)在现有 `Transaction.run` 的同一事务里锁社区行，行缺失时返回 `resource_not_found`（4601），Jobs 原样回滚并返回该错误。锁顺序仍是先锁社区，再查同一 `community_id + preview_ref` 的 Job，随后重放或创建；锁持有到事务结束。服务操作以社区 ID 查不到 Job 返回 4524，不引入额外的社区存在性查询。预览规划沿用其下游读取结果。

同一层从左至右检查：创建负载按下表字段顺序，stage 先批大小、再按列表顺序检查元素，fail 先 `code` 后 `message`。根接口负责形状、边界大小和 UUID 归一。目录结构、内容合法性、选中页面、版本、状态和重放仍由领域校验。

例如，stage 空批或重复引用由现有通用错误 4001 改为 4587。形状正确但不支持的跳过原因、失败阶段或 Job 状态继续走原领域错误。非完成态 Job 收到形状正确但内容校验失败的 BodyBag，继续写入逐项失败结果，不统一转换为整个请求的 4587。

`start` 的空 `documents` 当前已在 `build_item_attrs/3` 被拒为 4001，事务不会创建零 item Job。本批改变的是错误码与拒绝时机：根入口在进入事务和 Gate 前返回 4587。

### 逐接口参数与边界

| 根接口                                                          | 接受的输入                                                                                                                                                                                                                                                                                         | 变更与保留                                                                                                                                                                                                                     |
| --------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `build_import_service_principal(claims)`                        | adapter 已验证、使用 atom 键的 claims map，或现有 `%ServicePrincipal{}`。顺序检查 `audience`、`subject`、`token_id` 为非空字符串，`scopes` 为 `MapSet`；允许额外 claims                                                                                                                            | 形状不符返回 4585，保持不验证 JWT、有效期及 Import audience/scope。形状正确但受众或 scope 不符的 claims 可以构造，随后由服务操作拒绝                                                                                           |
| `preview_doc_import(community, source_info, source_tree)`       | 合法 community；`source_info` map；`source_tree` map，采用现行 SourceTree v2，包含 `schemaVersion`、`source`、`navigation`                                                                                                                                                                         | 根上按 community、source_info、source_tree 顺序只处理形状。SourceTree v2 版本、节点限制和 source 匹配沿用 DocValidator。HTTP/GraphQL 的 ServiceScope 仍由 adapter 执行，根预览函数是已受信调用方的只读入口                     |
| `start_doc_import(community, actor, input)`                     | 合法 actor / community；使用 atom 顶层键的 map。依次校验 `preview_ref`、`dataset_ref` 为 1–128 字符的字符串，`source_info` 为 map，`target_tree` 为已确认预览的 map，`target_revision` 为 1–2,000,000 字符的原样字符串，`documents` 为非空 map 列表，`bad_smells` 可省略（默认 `[]`）或为 map 列表 | 形状错误返回 4587。保留已确认目标、覆盖确认、内容 hash 和完整重试意图校验。已授权同 actor 同意图重试返回原 Job，其他有权 actor 或意图变化仍是 4580，目标过期仍是 4579                                                          |
| `get_doc_import_job(community, job_ref, actor)`                 | 合法 actor / community / UUID                                                                                                                                                                                                                                                                      | 对合法 UUID 保留 Gate 后查 Job，无权时保留 Gate 错误；有权但不存在或跨社区返回 4524                                                                                                                                            |
| `stage_doc_import_bodies(community, job_ref, principal, items)` | 合法 principal / community / UUID；1–4 个 map。每项要求非空字符串 `external_ref`，同批唯一，且只提供一个非 nil 的 `body_bag`、`skipped` 或 `failed` map。`skipped.code` 为字符串；`failed.code/message/stage` 为字符串；沿用现有内层 snake_case atom/字符串键                                      | 批和变体形状、引用缺失/重复、结果字段类型错误统一为 4587。BodyBag 深层校验、文档内容限制、跳过原因和失败阶段的允许值仍由 Staging 决定；工作流能记录的逐项失败继续落到该 item。合法批进入原事务，保持同 hash 重试与整批回滚行为 |
| `apply_doc_import(community, job_ref, principal)`               | 合法 principal / community / UUID，无额外负载                                                                                                                                                                                                                                                      | 保留 4524、Job 未就绪 4526、旧目标 4579，以及已完成 Job 重放和事务回滚                                                                                                                                                         |
| `fail_doc_import(community, job_ref, principal, code, message)` | 合法 principal / community / UUID。code、message 均为有效 UTF-8 字符串，允许空串，不自动转换 atom、数字或 nil                                                                                                                                                                                      | 非字符串或无效 UTF-8 返回 4587。沿用持久化阶段截断 code 至 120 字符、message 至 2,000 字符的行为。已完成或已取消 Job 仍返回原投影                                                                                              |
| `cancel_doc_import(community, job_ref, principal)`              | 合法 principal / community / UUID，无额外负载                                                                                                                                                                                                                                                      | 保留 4524、取消时清理暂存正文，以及已完成 Job 保持原状态和重复取消的现有行为                                                                                                                                                   |

服务操作只收 `%ServicePrincipal{}`，要求字段通过构造器形状检查，且 `audience == "phoenix:import-api"`、`scopes` 含 `"import:write"`。直接传 claims map 或 `%User{}` 都返回 4585。根输入中的字符串使用有效 UTF-8；不修剪或重写不透明 ID、revision 和内容。 `source_info` 仍由 DocValidator 校验 `repo`、`repo_url`、`branch`、`commit`、`framework`、`content_root` 及字符串列表 `config_paths`。每个已选 document 的 `source_ref`、`source_path`、`title`、`route`、`content_hash`、`size_bytes` 和可选 `overwrite_confirmed` 沿用现有 [输入模型](../../../backend/api/lib/groupher_server_web/schema/cms/import/spec.ex)与领域校验。根只验证 document 元素是 map，领域继续决定它是否属于 TargetTree，以及内容是否满足导入条件。

### 验收样例

- 扩展 [Import 根接口测试](../../../backend/api/test/groupher_server/cms/import_entry_test.exs)。以同一有效 community、用户、principal 和 Job 为基线，单变量覆盖错误 community、未持久化 community、坏 UUID、找不到的合法 UUID 和跨社区 UUID。对含 job_ref 的五个入口各覆盖坏 UUID 与 4524 的区别；用户读取用有权 actor。补大小写 UUID 解析和合法请求成功用例。
- 锁优先级：坏 actor/principal + 坏 community → 4525/4585；有效身份 + 坏 community + 坏负载 → 4586；有效身份/社区 + 坏 UUID + 坏负载 → 4587，字段为 job_ref；有效身份/社区/UUID + 坏负载 → 4587，字段指向负载。断言未进入 Job 查询、锁或写入。请求形状合法但无导入权限时，断言 Gate 先于 Job 查询/创建。
- 按入口覆盖特有输入：构造器缺字段、scopes 类型错和可构造但不能执行的错误 audience/scope；preview 非 map；start 缺键、超长 ref、坏 document 元素、坏 bad_smells；stage 批大小 0/1/4/5、非 map、重复 ref、缺少或混用变体；fail 分别传坏 code、坏 message、无效 UTF-8，再验证有效长字符串保留现有截断。负向用例对比对应 Job、Item、Body 或工作区状态，成功用例沿用现有 stage/apply/fail/cancel 断言。
- 对 `start` 分别传非 map、缺 `:preview_ref`、非列表与空 `documents`，断言 4587、对应字段路径，且未开启业务事务。对 job_ref 补裸 16 字节与 32 字符无连字符的拒绝用例，并用同一个标准 UUID 的大小写形式确认能读到同一 Job。
- 用合法 actor、有效输入及带正整数但已不存在的社区 ID 直调 `start_doc_import/3`，断言 4601 且无 Job 或 Item 写入。再用独立数据库连接和事务并发提交同 actor、同社区、同一 preview 与相同意图。两次均成功并返回同一 Job 引用，库中按 `community_id + preview_ref` 只查到一个 Job，Item 未重复。测试不能让两个调用共用同一个 sandbox 事务来证明并发。
- 回归 [Import HTTP 测试](../../../backend/api/test/groupher_server_web/query/cms/import_test.exs)。保留无服务身份 4018、缺 scope 4031、CMS 拒绝通用测试凭据 4585。GraphQL 变量类型错误继续由 schema 处理。用能通过 schema 的坏 UUID、超长 ref 或非法批大小验证 4587 暴露到 `extensions.code`，并与合法但找不到 Job 的 4524 对照。GraphQL 通过 adapter 提供社区和身份，4586 主要由根接口测试证明。
- **Import Worker 保留现有分类。** 4586/4587 只使用数字 `extensions.code`，不新增 `reasonCode`。实际 [GraphQL 客户端](../../../backend/import/src/lib/groupherGraphql.ts)只映射 `extensions.reasonCode` 或顶层字符串 `code`。在 [Phoenix transport 测试](../../../backend/import/src/lib/import/transport/phoenix/docsImport.test.ts)经真实客户端解析模拟的 HTTP 200 GraphQL 错误体，断言 4587 保留错误消息且没有领域字符串 code。再从 [Import HTTP handler](../../../backend/import/src/lib/import/http.ts) 验收 500 / `docs_import_failed`。对照 4579/4580 连同原有 `reasonCode` 仍走 409。
- **异步 Apply 单独验收。** 在 [Worker apply](../../../backend/import/cf-worker.ts) 注入客户端解析 4587 后抛出的错误，断言调用 `failDocImport` 向当前 community 和 Job 记录 `doc_import_workflow_failed` 及原错误消息；记录成功后，Workflow 仍重新抛出同一个错误。对照 4579/4580 带各自 `reasonCode` 时，按原冲突码记录失败并完成专用分支，不走通用失败记录或重抛。分别记录 transport、handler 和 workflow 的覆盖。
- 从 `backend/api` 运行前文 Import 聚焦命令，再跑 `mix test test/groupher_server/error_cat_test.exs test/groupher_server/cms/import_flow_test.exs` 验证错误码、重试、目标过期和回滚。交付时列出新增 typed 错误影响到的 GraphQL 字段和原语义保持的用例。

## Resolver 检查器扩围合同

现有 `pnpm check:resolver-boundary` 扫描 resolver 的全部 `.ex` 文件，已经由 pre-commit 和 `docs:check` 执行。保留当前规则和退出语义。[Context v2](../../../scripts/check-backend-context-v2.mjs) 已扫描生产 Web 目录的通用跨 Context 调用和部分别名；新规则从 Resolver/Schema 的实际行为入口补齐覆盖，尤其是批回调、持久化访问和语法上下文。全量报告记录与 Context v2 重叠的规则和位置，修一处源代码即可关闭重叠记录。

### 路径和识别范围

- 第一批完整扫描 `backend/api/lib/groupher_server_web/resolvers/**/*.ex`、`backend/api/lib/groupher_server_web/schema/**/*.ex`、`backend/api/lib/groupher_server_web/schema.ex` 和 `backend/api/lib/helper/gql_schema_suite.ex`。Schema 目录下的共享宏、字段、查询、变更与中间件注册一并检查。检查宏定义内可静态识别的调用；通用宏展开和跨文件动态调用不承诺解析。
- 每次报告扫描整个范围，包含未提交的新文件。测试、生成的 schema、`deps`、`_build`、Context 内部和 HTTP controller 不属于这次扫描范围。OpenGraph HTTP 路径由迁移测试验收，扫描器只覆盖其 GraphQL 侧。
- 解析带位置信息的 Elixir 语法，按词法作用域解析完整模块名、普通别名、`as:`、分组和链式别名，包含局部同名遮蔽。支持跨行、带括号、无括号和管道调用。注释、字符串、文档样例、类型声明和 struct 模式匹配不计作调用。让新增严格规则可在现有 Node/pnpm 环境运行；如果实现需要额外解析运行时，晋级前先在 CI 和本地入口明确提供并验证。

| 规则 ID                 | 首批识别的调用形态                                                                                                                                                                                             | 放行边界                                                                                                                                    |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `persistence_access`    | 对 Repo、`Helper.ORM`、`Ecto.Query` 的直接、别名、捕获和 literal `apply/3` 调用；`import` 这些能力或通过已解析的导入裸调。覆盖 resolver 函数体、schema 字段闭包和可见的中间件回调                              | Context 根读取方法、纯分页参数转换和响应投影。仅在注释或类型里出现的模块名放行                                                              |
| `context_internal_call` | 调用 `.context-registry-v2.json` 中 Context 根模块下的内部函数，含完整路径、别名、跨行 pipeline、捕获和 literal `apply/3`；覆盖 schema 内联 `resolve` 和编译期能识别目标的宏体                                 | 根 facade、已公开 Web resolver、struct/类型引用、`ErrorCat.error_pattern` 和纯协议辅助函数。是否为内部模块按 Context 注册表和规范模块名判断 |
| `callback_target`       | `batch({Module, :fun}, ...)`、`resolve(&Module.fun/3)` 等已知 API 的静态回调目标，含多行 tuple、别名及明确可解析的 literal `apply`。同一回调位置只记一条主 finding；若目标同时触发其他规则，用关联规则字段说明 | Web resolver 或公开根 facade 作为回调合法。动态 module/function 或无法证明的间接回调列入人工核对，不猜目标、不进入严格违规计数              |
| `persistence_shape`     | 将现有两类约束扩到 schema：业务 struct 当作局部加载的 schema 构造，以及用 `Map.from_struct/1` 直接投影持久化 schema。能静态确认类型才作为严格候选；类型不明的用法单列人工核对                                  | 允许 `%Community{} = community` 等匹配、字段取值、显式响应构造以及明确的非持久化结构。扩围阶段不回收现有 resolver 门禁规则                  |

标签的 `batch({CMS.Communities, :tag_group_titles}, ...)`、Dashboard schema 内的 `ThemePreset.options/0` 和 `ThirdPartyAnalytics.enabled_valid_configs/1` 都应命中。OpenGraph 的 `Helper.OgInfo.get/1` 属于非 Context helper，先按已知迁移路径报告为人工核对项，单独确认归属；其他 Helper 调用不因此被一律禁止。

### 命令、报告与晋级

- 新增目标命令 `pnpm report:resolver-boundary`，默认输出可读清单，`--format=json` 输出机器可读结果。报告发现问题仍退出 0；路径缺失、文件读取或解析失败、无效参数退出非零，并指出失败路径或参数。这些执行错误不能输出为“无违规”。
- 输出包含扫描范围和文件数，按规则、路径排序的结果，以及违规、人工核对和执行错误的汇总。每条记录含稳定规则 ID、级别（`finding` / `manual_review`）、仓库相对路径、1-based 行列、调用形态、原始写法、解析后的模块/函数/arity（未知为 null）、说明及可行的迁移方向。JSON 包含格式版本，顺序稳定；既有和新增门禁的统计各自展示。首次报告随实施附上命令、所扫基线和各类命中处置。
- 规则逐个晋级。条件是：全范围扫描无解析失败；本规则已知样例和允许样例均通过；全量报告中该规则的确认违规归零；剩余人工项逐条说明为什么无法自动判定和如何单独验收。不能用整目录忽略或按当前行号冻结存量来达成归零。命中真实违规则先迁移调用方，再启用阻断。
- 回调去重只影响展示。计算门禁时检查该位置命中的全部规则，包含主规则和关联规则。任意一条已晋级就应阻断，报告只显示一次并保留各规则 ID。
- 晋级时把规则加入 `pnpm check:resolver-boundary` 严格集合，在独立变更里验证发现该规则的违规时退出非零。报告命令仍显示全部规则。同步将 [pre-commit](../../../lefthook.yml) 的触发路径扩到新增的 schema、共享宏和检查器文件；[文档工作流](../../../.github/workflows/documentation.yml) 继续从 `docs:check` 执行，验证 schema-only 变更确实会跑到门禁。

### 验收

**固定迁移前识别基线**为提交 `d8fa5a0a20417c23e5f8b0ae484194a49c7e0590`。用 `git show <SHA>:<仓库相对路径>` 读取以下三个文件。检查器实现时将保留原调用和必要 alias 的源码摘录保存为测试 fixture，并注明提交与原路径；测试运行不依赖仓库历史或额外 checkout：

| 原文件                                                             | 固定至少一个命中                                |
| ------------------------------------------------------------------ | ----------------------------------------------- |
| `backend/api/lib/groupher_server_web/resolvers/cms/communities.ex` | batch 目标 `CMS.Communities.tag_group_titles/2` |
| `backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex`    | `ThemePreset.options/0`                         |
| `backend/api/lib/groupher_server_web/schema/cms/spec.ex`           | `ThirdPartyAnalytics.enabled_valid_configs/1`   |

1. 扩展 [现有检查器测试](../../../scripts/check-resolver-boundary.test.mjs)。正例至少覆盖 schema 直接查 Repo、分组/重命名别名访问内部模块、多行 batch tuple、函数捕获、literal `apply`、管道和无括号调用。逐条断言规则 ID、行列及规范目标；覆盖同一回调不重复计数。
2. 反例至少覆盖同名但指向合法模块的局部别名、合法 Web resolver 或公开根回调、struct 匹配、ErrorCat pattern、Pagi 转换、字符串/注释和类型引用。动态回调返回人工核对项。持久化 shape 测试区分构造、匹配和未知的 `Map.from_struct/1` 输入。
3. 用临时测试目录验证 CLI：现有严格违规仍退出非零；新增发现只报告时退出 0；同一发现启用该规则后会阻断；读取/解析失败非零；全量 JSON 固定排序、能被解析，新增 schema 文件计入。用隔离 fixture 让同一回调同时命中主规则 `callback_target` 与关联规则 `context_internal_call`，避免既有规则先阻断。两条都只报告时退出 0；主规则仍只报告、关联规则晋级后，严格命令退出非零，结果仍只显示一条并保留两个规则 ID。规则晋级后演练一次只有 schema 文件变化的 hook/CI 路径。
4. 从仓库根运行 `pnpm report:resolver-boundary`、`pnpm check:resolver-boundary`、`pnpm check:backend-context-v2` 和 `pnpm docs:check`。固定旧源码 fixture 必须命中上表；当前树的报告按实际迁移状态核对，已迁移调用应无对应记录，未迁移调用应报告。交付时同时记录基线 SHA、当前扫描版本与行为测试结果。

## 标签、Dashboard、OpenGraph 迁移合同

以下接口名是实施目标。已有调用方见上方盘点清单。三条路径分别交付，GraphQL schema、HTTP 路径和前端请求沿用现有合同。

### 标签批量标题

- 唯一要切换的调用点是 [community_tag_group_title/3](../../../backend/api/lib/groupher_server_web/resolvers/cms/communities.ex) 的 batch fallback。换成 `batch({CMS, :list_community_tag_group_titles}, group_id, callback)`，公开入口 `CMS.list_community_tag_group_titles(batch_opts, group_ids)` 复用现有 Communities 批读取。保留 Absinthe 回调的两个入参和原始 `%{group_id => title}` 返回形状。该入口只供已有 ID 的字段投影使用，不新增公开 GraphQL 字段。
- 字段优先取已加载 `tag_group.title`，其次取已有字符串 `group`，最后才对非空 `group_id` 合批。未找到标题或没有 group ID 时返回 nil。重复 ID 仍由下游去重，直接调用根入口的 map 中省略不存在的 ID。Core `TagFields`、Dash `DashboardTagFields`、标签组查询与标签变更结果保持原样。
- 验收从 [标签组 GraphQL 测试](../../../backend/api/test/groupher_server_web/query/cms/community_tag_groups_test.exs)补起。另用能够实际触发 batch 的 Absinthe 用例，传同一批次的多条标签父对象，确保没有预加载标题和已有 group 字符串。覆盖两个不同 group ID、一个重复 ID、一个未知 ID，逐项核对标题与 nil。捕获 Repo 查询，只计组标题读取。对照一条 fallback 与多条 fallback，均为一次查询；独立验证两条快速路径和无 group ID 均为零次。保留真实标签组请求的顺序和字段值；报告模式不再命中该内部 batch 目标。

### Dashboard 主题与第三方分析

修改两个 schema 文件里的六个调用点。根接口沿用内部查询的纯值返回，schema 负责包装 `{:ok, value}`；保持根接口与 GraphQL 的字段职责分开。

| 调用点                                                                                                       | 目标 CMS 根入口                                                                     | 返回合同                                                                                                                 |
| ------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| [cms_queries.ex](../../../backend/api/lib/groupher_server_web/schema/cms/cms_queries.ex) 顶层 `themePresets` | `CMS.list_dashboard_theme_presets/0`                                                | 内置预设的顺序、枚举值及 tokens，顶层注册表不带社区 Custom                                                               |
| 同文件顶层 `thirdPartyAnalyticsProviders`                                                                    | `CMS.list_dashboard_analytics_providers/0`                                          | 现有 provider 顺序、标识和配置字段定义                                                                                   |
| [spec.ex](../../../backend/api/lib/groupher_server_web/schema/cms/spec.ex) Layout `themePresetBase`          | `CMS.dashboard_custom_theme_base/1`，参数是保存的 custom preset                     | 未保存 Custom 时返回 nil；已有 Custom 才读取并按当前预设规则归一 base。把现有分支集中到根入口所委托的 Dashboard 读取逻辑 |
| 同文件 Layout `themeTokens`                                                                                  | `CMS.resolve_dashboard_theme_tokens/2`，参数是 active preset 与保存的 custom preset | 内置预设 tokens、Custom 合并后的 tokens、缺失或无效数据沿用现有回退                                                      |
| 同文件 Layout `themePresets`                                                                                 | `CMS.list_dashboard_theme_presets/1`，参数是保存的 custom preset                    | 现有内置顺序，有可用 Custom 时追加原有 Custom option                                                                     |
| 同文件 Dashboard `enabledThirdPartyAnalytics`                                                                | `CMS.list_enabled_dashboard_analytics_configs/1`，参数是保存的 integrations         | 只返回启用且满足 provider 校验的配置，保留现有次序与空列表行为；普通 `thirdPartyAnalytics` 字段仍返回原配置              |

根方法委托给 `CMS.Dashboard` 下现有主题及分析读取能力，复用其 token 归一、默认值与 provider 校验。切换后移除两处 schema 对 `ThemePreset`、`ThirdPartyAnalytics` 的直接 alias。Dash [主题页面 loader](../../../frontend/workspace/src/routes/$community/appearance/theme.tsx)、[第三方集成](../../../frontend/core/unit/DsbThread/ThirdPart/index.tsx)与共享 [社区查询](../../../frontend/core/schemas/pages/community.ts) 沿用现有字段，Community 和 Dash SSR 的主题 CSS 输入同样保持。

验收在真实 GraphQL 查询中同时覆盖顶层两个注册表与社区 Dashboard 的四个字段。用没有 Custom、已保存非默认 base 的 Custom、已激活 Custom 三种布局对照 nil、base、options 顺序、浅深色 token 合并。分析 fixture 生效、停用、无效和空配置分开断言，并对照普通配置字段仍保留原数据。运行 [主题预设测试](../../../backend/api/test/groupher_server/cms/dashboard/theme_preset_test.exs) 和 [Dashboard 变更测试](../../../backend/api/test/groupher_server_web/mutation/cms/dashboard_test.exs)，确认原写入和响应不受影响。扩围报告应清掉对应 schema 内部调用，GraphQL 合同检查通过且无需更新前端查询。

### OpenGraph 两个读取入口

将共用能力放在新的公开 Context `GroupherServer.LinkMetadata`，以 `link_metadata` 登记到 [Context v2 注册表](../../../backend/api/.context-registry-v2.json)。它负责元数据读取、URL 校验、provider 选择和回退。保留两个明确的入口，分别沿用现有的数据来源与行为：

| 要切换的调用方                                                                                                | 目标公开入口                                                                                                                                         | 需保持的行为                                                                                                                                                                                                                                                           |
| ------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [GraphQL OpenGraph resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/open_graph.ex)        | `LinkMetadata.open_graph_info(url)`                                                                                                                  | 沿用 `Helper.OgInfo.get/1` 的站点读取、HTML title fallback、favicon、站点名归一和错误输出。字段、登录要求及 Dash 媒体报道编辑的调用保持                                                                                                                                |
| [HTTP OG controller](../../../backend/api/lib/groupher_server_web/controller/og_controller.ex) 的主请求和回退 | `LinkMetadata.editor_link_preview(url)`，返回 `{:ok, metadata}` 或 `{:error, fallback_metadata}`，两种 metadata 均包含 title、description、image_url | 主路径仍用配置的 OpenGraph adapter。失败或缺有效内容时沿用既有 `OgInfo` 与默认 favicon 的回退优先级。HTTP controller 继续组装 HTTP 200 与 Editor.js 的 `success/meta/image.url`，保留缺参数、description-only（标题取前 8 字符，图片为 nil）及已知 provider 失败的响应 |

HTTP URL 校验放在实际抓取前，回退仍走受校验的 `open_graph_info/1`。保留两个 adapter 配置入口，也保留主路径与回退的取图差异。controller 负责将请求参数和结果映射成现有响应；GraphQL resolver 只改委托。不借这次迁移替换 provider 或调整错误分类。仓库内未找到该 HTTP URL 的前端直调，保留独立路由以兼容既有消费者。

验收以现有测试 adapter 为基线，避免依赖公网成功。扩展 [HTTP OG 测试](../../../backend/api/test/groupher_server_web/controller/og_test.exs)覆盖成功、仅 description、provider 失败后的元数据图/图标/默认 favicon、缺参数和不安全 URL；用可观测 fake 确认被拒 URL 不触发对该目标的 fetch，成功时不额外跑回退。为 [GraphQL OpenGraph 测试](../../../backend/api/test/groupher_server_web/query/cms/cms_test.exs)补可在 CI 执行的登录、成功字段和失败基线，锁定实际 GraphQL 错误码与形状；原来依赖公网的用例不能单独作为验收。核对 GraphQL 不调用 Editor.js 主 adapter，HTTP 主路径与回退各调用预期 adapter。

三批均执行 Resolver 和 Context v2 边界检查。有 GraphQL 调用点变化的批次执行 `pnpm contract:graphql`，有 HTTP/Context owner 变化的批次补编译与对应 controller 测试。报告命令落地后复核迁移目标；无需等待新规则晋级才开始迁移。

## 无调用根委托删除合同

首轮静态扫描确认七个签名目前只命中 [CMS 根模块定义](../../../backend/api/lib/groupher_server/cms.ex)。删除对象是对应的 `defdelegate` 和其专属文档，底层构造器、错误定义、编号和翻译继续保留。下表的“删除条件”均以当前实施批次的证据为准。

| CMS 根签名                                   | 删除条件                                                                                                                 | 删除后保留并验收                                                                                 |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------ |
| `error_cat_custom/0`                         | 确认没有 CMS 上的无参数调用、`&…/0`、动态空参数列表或自动代理的零参导出                                                  | `CMS.ErrorCat.custom/0` 与通用 custom 4001；底层无参构造仍返回 4001                              |
| `error_cat_custom/1`                         | 独立确认没有一参捕获、动态 details 列表、或将原始错误包装后发往 CMS 的动态调用                                           | `CMS.ErrorCat.custom/1` 继续携带既有 details，格式化与 4001 保持                                 |
| `error_cat_invalid_requirement/0`            | 确认没有按 reason 选 `:invalid_requirement` 后加 `error_cat_` 前缀再调 CMS 的零参分发；枚举 CMS 导出的调用方不要求该签名 | `CMS.ErrorCat.invalid_requirement/0` 与 4502                                                     |
| `error_cat_invalid_requirement/1`            | 对同类前缀分发检查一参路径，尤其是携带 requirement/details 的分支；无捕获或发布契约引用                                  | `CMS.ErrorCat.invalid_requirement/1` 的 details 与 4502                                          |
| `error_cat_missing_passport/0`               | 核对 Passport/授权错误分发没有将 `:missing_passport` 拼接成 CMS 零参调用；无导出契约引用                                 | `CMS.ErrorCat.missing_passport/0` 与 4505，保留现有权限拒绝合同                                  |
| `error_cat_missing_passport/1`               | 独立核对携带 Passport 上下文或 details 的一参分发、捕获和兼容代理                                                        | `CMS.ErrorCat.missing_passport/1` 的 details 与 4505                                             |
| `unsupported_community_trash_thread_error/0` | 确认回收站 Schema、resolver、根业务入口及命令回调都没有用这个 helper；动态错误分发表未指向该签名                         | `CMS.Articles.ErrorCat.unsupported_community_trash_thread/0` 与 6033；回收站仍由用例层产出该错误 |

### 动态调用复核

1. 删除前记录分支 HEAD 和候选文件 diff，重跑首轮扫描。覆盖受跟踪和未被忽略的新增 Elixir 文件，并对 scripts、配置、发布入口和测试数据补做文本搜索。按完整名称和 arity 分开记录。检查有默认参数、生成委托或反射注册时产生的实际导出；仅在删除验收里断言“签名不存在”的测试属于合同记录。
2. 查找 `apply/3`、`Kernel.apply/3`、`:erlang.apply/3`、`Function.capture/3`、`function_exported?/3`、`__info__(:functions)`、`module_info(:exports)`，以及 job/RPC 回调配置中的 MFA tuple。对模块非 literal 的调用追踪别名、模块变量、参数传入和分发表，判断目标是否可能是 `GroupherServer.CMS`。对可能命中 CMS 的点，再追踪函数名来源和参数列表长度，分别排除 `/0`、`/1`。
3. 对生成调用补查 `Module.concat`、`String.to_atom`、`String.to_existing_atom`、`quote/unquote`、字串插值和拼接。尤其检索 `error_cat_` 前缀、`unsupported_community_trash_thread` 以及 reason → name 的表或规则。只对可能到达 CMS 根的分支追踪。已有 `apply(GroupherServer.CMS.ErrorCat, reason, [])` 这类引用属于底层构造器，保留。可在 `backend/api` 用 `mix xref trace <可疑调用文件>` 复核编译器能识别的目标；xref 没命中不足以证明运行时计算目标不存在。
4. 查已知的发布契约、集成入口、插件注册和持久 job payload 的调用格式。对可能派发到根模块的动态点，记文件/入口、模块可能值、函数名来源、arity 和判定。发现真实消费者时先迁移，或保留该签名；存在具体的外部依赖线索或动态分支无法排除时，标为待查并跳过该签名。仓库扫描结论只覆盖可核实的消费面。

### 分批与验收

| 批次                       | 变更范围                                                              | 针对性验收                                                                                                                                                                                                                  |
| -------------------------- | --------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. 通用 custom             | `error_cat_custom/0,1`                                                | [ErrorCat 合同测试](../../../backend/api/test/groupher_server/error_cat_test.exs)验证 custom 4001 和 details。分别核对两个根导出                                                                                            |
| 2. Requirement 与 Passport | `error_cat_invalid_requirement/0,1`、`error_cat_missing_passport/0,1` | ErrorCat 合同测试覆盖 4502/4505 及带 details 的构造；运行 [Passport 授权测试](../../../backend/api/test/groupher_server/cms/passport/authorization_test.exs)，保留原授权结果。若其中某个 arity 待查，其余已核实项仍可提交   |
| 3. 回收站 helper           | `unsupported_community_trash_thread_error/0`                          | 运行 [thread 合同测试](../../../backend/api/test/groupher_server/cms/articles/community_article_trash_contract_test.exs) 与回收站命令测试；断言不支持的写入 thread 在 CMS 用例层仍返回 6033，支持 thread 的行为沿用现有验收 |

每批在 `backend/api` 执行 `mix compile --warnings-as-errors`、`mix test test/groupher_server/cms/command_entry_contract_test.exs` 和该批行为测试。验收先加载 CMS，再用 `function_exported?/3` 逐个核对该批导出已消失，底层构造器仍可调用。根 AST 复扫区分真实调用与新增的“导出已移除”断言。随后从仓库根跑 `pnpm check:cms-facade-boundary`、`pnpm check:backend-context-v2` 和 `pnpm check:resolver-boundary`。交付记录每个签名的去留、证据、实际删除范围和检查结果。

## 实施记录

- AlertWall 社区审核读写共用 Passport 授权模块。仅 scope 加载的 `:invalid_scope` 映射为 4353。写入口独立校验 actor，保留参数错误优先于 actor 错误。根入口、授权阶段和 GraphQL 分开测试。
- Import 用 4586 表示错误的 community 参数，用 4587 表示错误的 UUID 或负载。GraphQL 中能抵达该校验的 job 引用字段包括 `importJob`、`stageDocImportBodies`、`applyDocImport`、`failDocImport` 和 `cancelDocImport`，创建输入也可返回 4587。Gate 在同一事务持有社区锁，独立连接并发测试验证两个 start 返回同一 Job。Worker 分别在 transport、HTTP handler 与 Workflow 校验数字码的现有分类、失败记录及重抛。
- 标签 fallback 切换到 CMS 根并保持一次 SQL。Dashboard 六个字段均通过 CMS 根读取。验收发现旧数据中的非法分析配置会绕过 Ecto 对未变字段的格式校验。本批在投影 enabled 配置时重新验证已保存字段，普通配置字段继续返回持久化数据。OpenGraph 独立验证 GraphQL 与 HTTP 的适配器调用、回退顺序和错误形状。
- 检查器使用提交 `d8fa5a0a20417c23e5f8b0ae484194a49c7e0590` 的固定样例。报告格式 v1 扫描 83 个文件，旧门禁和扩围均为 0 命中，人工核对为 0。确认型违规按规则阻断。无法解析的回调目标和持久化形状保留人工核对，OpenGraph helper 的已知旧入口保留人工提示。
- 复核补漏：AlertWall 授权在 `load_scope` 返回裸 `:error` 或 `nil` 时兜底为 4353，保留已有 `{:error, reason}` 原样透传。Import 的 `preview` 与 `start` 对 `source_info`、`target_tree` 和 `documents` 统一要求普通 map（拒绝 struct），分别锁定 4587 的字段路径。GraphQL 增加 `importJob` 坏 UUID 和 `stageDocImportBodies` 非法批的 4587 断言。OpenGraph 对 `:unexpected_format` 及其他 `OpenGraph.Error` 返回 Editor.js HTTP 200 fallback，并用 fake 锁定。

| 已删除的 CMS 根签名                                                  | 核查与验收                                                                                |
| -------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `error_cat_custom/0`、`error_cat_custom/1`                           | 分别核对精确名称、零参与一参导出。调用面没有命中，底层构造器仍返回 4001，一参保存 details |
| `error_cat_invalid_requirement/0`、`error_cat_invalid_requirement/1` | 查精确名称和错误分发前缀。未发现 CMS 动态路由使用这两个签名。底层保留 4502 与一参 details |
| `error_cat_missing_passport/0`、`error_cat_missing_passport/1`       | 查精确名称、Passport 分发及支持两种 arity 的导出。底层保留 4505 与一参 details            |
| `unsupported_community_trash_thread_error/0`                         | 回收站仍由用例层返回 6033，根导出移除。相关名称在运行代码与测试中只命中移除断言           |

根模块的动态导出清单主要出现在本地 seed Context 合同测试，所检查的函数族与这七个签名无交集。复扫也覆盖含 `apply`、函数捕获和动态名称拼接的调用形式。结论范围为仓库内源码、配置和可见的发布契约。

最终使用独立测试库运行后端全量，共 3085 通过、0 失败、28 跳过、1 排除，耗时 645.6 秒。Import Worker 共 157 通过、1 跳过，类型检查通过。后端编译及两项 lint、GraphQL 源码及生成合同、`pnpm docs:check` 均通过。使用临时 Git index 仅暂存 schema 文件，确认 pre-commit 实际触发并通过 Resolver 门禁。
