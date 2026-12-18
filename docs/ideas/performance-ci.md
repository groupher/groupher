# 以业务场景统一 E2E、SQL 与 Bundle 验收

> 状态：2026-12-17 已在独立 worktree 实施首批场景、报告和门禁能力。实际覆盖、实测、Report Only 状态和外部验收见[业务场景验收指南](../infra/tooling/acceptance/scenarios.md)。本文保留设计、比较口径及完整接入顺序。

团队工作空间扩展后，给 Inbox 增加一列摘要可能让每条会话多查一次数据库，共享组件的一次导入也可能让公开阅读页加载编辑器。希望每个 PR 都能回答三个问题：哪些入口受影响，成本变化来自哪里，是否超过已确认的预算。

## 架构原则与复杂度约束

1. 一个用户目标只登记一个业务 ID。`post.detail` 同时关联 E2E、SSR、SQL 和 Bundle，各执行器独立运行。
2. 公共清单只登记业务归属、触发范围和检查引用。操作顺序、数据准备、测量窗口及断言写在原生测试中。
3. 按业务场景选择，按执行器的实际工作单元去重。
4. 多个场景可以共享一个测量目标及其预算，结果回链到所有相关场景。
5. 普通用例直接使用测试结果。只有需要分开判定多个业务结果时才增加步骤级证据。
6. 新增普通场景无需改选择器、报告器、公共 Schema 或 CI Workflow。
7. 出现真实重复需求后再提取共享能力。首期不做通用 case 继承、依赖编排或动态插件。
8. 先用全量执行检验选择结果，再根据实际成本缩减范围。

### 最小登记示例

第一阶段已用 [JSON 清单](../../scenarios/README.md) 登记全栈 E2E，运行 `pnpm scenario:list` 查看映射，`pnpm check:scenarios` 校验引用。下列 YAML 展示含后续性能检查的拟议结构。普通用例只需业务 ID 和测试引用。性能通过 `checks.<检查>.cases` 引用更细的原生案例，Bundle 引用已有路由目标。

```yaml
- id: community.about
  checks:
    e2e:
      tests: [community.about.read]

- id: comment.page
  triggers: [frontend/core/query/viewer.ts]
  checks:
    sql:
      cases: [author-scaling, offset-next-page, cursor-next-page, nested, viewer-batching]

- id: post.detail
  checks:
    e2e:
      tests: [community.post.read]
    bundle:
      targets: [community.post.detail]

- id: post.upvote
  checks:
    e2e:
      tests: [community.post.list.vote-roundtrip, community.post.detail.vote-roundtrip]
    sql:
      cases: [first, replay]
    bundle:
      targets: [community.post.detail]
```

`post.detail` 和 `post.upvote` 共享详情首屏目标，测量、预算判定和回归各计一次，按路由及加载阶段回链两个场景。列表首屏和点击后加载需分别取证，不能沿用详情首屏结论。

| 执行器 | 执行与复用单位                           | 原生代码负责                                |
| ------ | ---------------------------------------- | ------------------------------------------- |
| E2E    | 同一项目、环境和输入下的 Playwright 用例 | 角色切换、浏览器操作、等待与断言            |
| SSR    | 路由和请求条件                           | 原始 HTML、Hydration 与请求追踪             |
| SQL    | Elixir case 指定的请求序列               | 隔离夹具、GraphQL 操作、事务和 SQL 采样窗口 |
| Bundle | 构建目标、路由与加载阶段                 | 资源去重、压缩参数和依赖归因                |
| Load   | 负载模型                                 | 数据分布、并发与持续时间                    |

只有执行条件一致才复用。业务 ID 负责结果归属，执行键用于去重，样本键用于比较。页面总量按实际请求计数，同一请求关联多个场景也只计一次。

### 先复用现有 E2E

[全栈配置](../../frontend/e2e/playwright.scenarios.config.ts) 通过 `pnpm test:e2e` 发现 `*.live.spec.ts`，使用 [Seed 夹具](../../frontend/e2e/fixtures/seed.ts) 和[独立 CI](../../.github/workflows/e2e-scenarios.yml)。保留现有文件和运行方式。[按应用运行的配置](../../frontend/e2e/playwright.config.ts) 还包含使用模拟 GraphQL 的路径，覆盖矩阵要标明环境，模拟请求不能提供真实 SQL 证据。

| 现有用例或待接入口                                                                                                                                                                                                                     | 对应的候选场景                                                   | 需要补充的证据                                           |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------- | -------------------------------------------------------- |
| [预览并重访详情](../../frontend/e2e/scenarios/community/post/read.live.spec.ts)                                                                                                                                                        | `post.preview`、`post.detail`                                    | 区分站内跳转和直接 SSR，核对生产首屏依赖                 |
| [发布、评论、回复、游客读取](../../frontend/e2e/scenarios/community/post/interactions.live.spec.ts)                                                                                                                                    | `post.publish`、`comment.create`、`comment.reply`、`post.detail` | 每个写操作独立计量。读到回复不能证明翻页正确             |
| 同文件的评论表情添加与撤销                                                                                                                                                                                                             | `comment.emotion`                                                | 作者与游客分别看到 HEART 计数及撤销后的消失              |
| 同文件的列表点赞与撤销、[详情点赞与撤销](../../frontend/e2e/scenarios/community/post/regressions.live.spec.ts)                                                                                                                         | `post.upvote`、`post.undo-upvote`                                | 独立游客核对计数，另测重放和热点                         |
| [Doc 阅读](../../frontend/e2e/scenarios/community/doc/read.live.spec.ts)、[公开看板](../../frontend/e2e/scenarios/community/kanban/board.live.spec.ts)、[更新日志](../../frontend/e2e/scenarios/community/changelog/read.live.spec.ts) | `doc.detail`、`ticket.kanban`、`changelog.detail`                | 公开读取不能代替后台编辑或状态流转                       |
| [主题设置](../../frontend/e2e/scenarios/dash/appearance.live.spec.ts)、[SEO](../../frontend/e2e/scenarios/dash/seo.live.spec.ts)                                                                                                       | `dashboard.appearance`、`dashboard.seo`                          | 分开记录允许、拒绝、访客读回                             |
| 同一回归文件的无首页社区、[About](../../frontend/e2e/scenarios/community/about.live.spec.ts)                                                                                                                                           | `post.detail` 的无首页变体、`community.about`                    | 核对游客和登录用户访问、介绍与统计                       |
| [Dash 信息](../../frontend/e2e/scenarios/dash/info.live.spec.ts)、[看板列名](../../frontend/e2e/scenarios/dash/kanban.live.spec.ts)、[Docs Marker](../../frontend/e2e/scenarios/dash/docs-marker.live.spec.ts)                         | `dashboard.info`、`dashboard.kanban`、`dashboard.docs-marker`    | 分别核对另一管理员读回、游客读回、标签改名与跨库图标保存 |
| 删除恢复、Ticket 状态流转                                                                                                                                                                                                              | 见下表                                                           | 在已查的全栈用例中尚未确认覆盖，盘点其他测试后再补       |

### 普通用例与多步骤流程

[About 用例](../../frontend/e2e/scenarios/community/about.live.spec.ts) 断言游客能看到“社区简介”和“社区概况”。直接登记用例结果即可，覆盖范围限于这两个可见性断言，不推断统计值准确。

点赞和撤销共享往返用例，列表与详情则各执行一次。`post.undo-upvote` 引用与 `post.upvote` 相同的两个用例。由测试用 `test.step` 或等价事件标注归属，[现有 list 和 HTML 报告](../../frontend/e2e/playwright.scenarios.config.ts) 之外按需输出结构化步骤结果，保留用例、入口、attempt 和实际断言。以下模拟一次列表执行。

| 步骤       | 实际证据                               | 归属                                               |
| ---------- | -------------------------------------- | -------------------------------------------------- |
| 准备帖子   | 发布成功                               | 仅准备，不计入 `post.publish`                      |
| 点赞       | 操作者点击、重访和独立游客刷新均看到 1 | 计数断言通过，本人选中状态缺证据，列表变体部分覆盖 |
| 撤销       | 点击失败                               | `post.undo-upvote` 列表变体失败                    |
| 撤销后读回 | 未进入步骤                             | 未执行，不产生通过证据                             |

前置失败时下游标未执行。一次尝试必须独立满足所需断言，不能将首次的点赞成功与重试的撤销成功拼成完整通过。缺失断言标部分覆盖，缺报告标漏跑或采集失败。

现有两个往返用例都检查计数，尚未直接断言[本人点赞状态](../../frontend/core/query/mutation/article/upvote.ts)。新增断言应在重访后验证本人按钮选中，撤销后验证取消选中。游客读回的 `toPass` 在同一次 attempt 内轮询，记录轮询次数与最终结果。中间读回失败不直接判业务失败，超时才失败。实际写入另按命令与请求记录，刷新不算写入，重复写请求也不能被轮询合并。

复杂流程在测试中明确每个结果依赖的断言。列表与详情各自验证，SQL 读回不能证明按钮选中。区分已登记、已实现、断言完整和本次通过。覆盖不足与执行失败分别报告。

### 主要业务链路清单

下表是首轮盘点范围。场景名为提议，GraphQL 入口对照[现有契约](../../backend/api/schema.graphql)。落地时每行补齐调用文件、实际字段及 Fragment、后端入口、身份、数据分布、同步和异步边界、负责人、测试链接及缺口。

| 链路        | 场景举例                                                                                      | 对照条件与正确性要求                                                                                                                                         |
| ----------- | --------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| SSR 加载    | `community.home`、`post.page`、`post.detail`、`doc.detail`、`changelog.page`、`ticket.kanban` | 游客与成员直达、无权限、资源不存在。按页面汇总 GraphQL 次数、重复资源读取、HTML 体积（KB）和 Hydration 后重复请求，再下钻单次操作                            |
| 内容读取    | `post.page`、`post.preview`、`post.detail`、`doc.tree`、`doc.detail`                          | 翻页、排序、筛选、关联资源和用户态。单列 `trackArticleView` 的写入及投影成本                                                                                 |
| 评论读取    | `comment.page`、`comment.replies`                                                             | 根评论、置顶、引用、回复、多作者，核对页边界、顺序和可见性                                                                                                   |
| 发布与编辑  | `post.create`、`post.publish`、`post.edit`、`doc.publish`                                     | `createArticle`、`createAndPublishArticle`、`publishArticle` 分开采样。覆盖草稿、直接发布、重新发布和快照冲突，游客读回公开版本                              |
| 点赞与互动  | `post.upvote`、`post.undo-upvote`、`comment.upvote`、`post.collect`、`post.emotion`           | 首次、取消、同 ID 重放、新 ID 重复操作、无权限。独立访客检查计数，成员检查自身状态                                                                           |
| 评论写入    | `comment.create`、`comment.reply`、`comment.edit`、`comment.delete`                           | 核对父子关系、计数、删除后的展示与通知                                                                                                                       |
| 删除与恢复  | `post.trash`、`post.restore`、`post.permanent-delete`                                         | `trashArticle`、`restoreTrashedArticle`、`permanentlyDeleteTrashedArticle`。空关联与大量评论、附件对照，核对恢复冲突、可见性和清理。永久删除限隔离库专属数据 |
| Ticket 读取 | `ticket.page`、`ticket.detail`、`ticket.kanban`、`ticket.timeline`                            | 公开与内部视图分开，检查多列分页、时间窗口、关联 Post 和权限                                                                                                 |
| Ticket 状态 | `ticket.transition`、`ticket.move`、`ticket.publish`、`ticket.unpublish`                      | 见下方状态与版本示例                                                                                                                                         |
| Ticket 协作 | `ticket.dependency`、`ticket.assign`、`ticket.update`                                         | 依赖、成员规模、动态可见性及通知                                                                                                                             |
| 账号与管理  | `account.session`、`community.members`、`dashboard.initialize`、`dashboard.permissions`       | 初始化、角色切换、授权与拒绝、配置写后读回                                                                                                                   |
| 搜索与资源  | `search.page`、`assets.upload`、`assets.reference`、`assets.cleanup`                          | 过滤、分页、批量引用、清理边界                                                                                                                               |
| 后台处理    | `background.outbox`、`background.projection`、`background.oban`                               | 空闲调度、重试、乱序、积压、停写追平。与触发命令关联，独立计量                                                                                               |

后续盘点 `pagedNotifications` 与未读计数、`createTicketFromPost`、`createTicketCase`、发布待确认后的恢复、Doc 草稿与公开版本隔离。先查已有断言，再决定补独立场景还是追加 cases。这些补测不阻塞首批试点。

**重放示例。** 在原生测试里完成首次写入，固定资源、身份、输入和 `commandId` 再发一次，单独采样第二次请求。登录、造数、独立正确性读回及清理均在 SQL 和 Load 测量窗口外。

**发布示例。** 对同一发布动作分别记录首次执行、相同 `commandId` 重放和预期版本冲突。实际经过的 Receipt、Gate、Lifecycle、Working Copy、Snapshot、事务、Outbox 各自归因。断言重放没有重复发布或重复副作用，冲突没有部分提交。若把工作移到后台，同时看前台耗时和后台总成本。

**Ticket 示例。** 按 [Ticket 契约](../feature/tickets/ticket-contract.md) 区分以下维度，状态集合不代表任意转换都合法。

| 入口                                 | 变体                                                     | 验收                                                                                                       |
| ------------------------------------ | -------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `transitionTicket`                   | User / Worker 的 TODO、WIP、DONE，Case 的 OPEN、RESOLVED | 合法转换、阻断、过期 `expectedWorkflowVersion`，核对关联 Case 与 Post 进度                                 |
| `moveTicket`                         | 同列排序、跨列移动                                       | 对照 10、100、1000 条的列，记录更新行数、锁等待和顺序，检查过期版本不会覆盖新排序                          |
| `publishTicket`、`moveTicketToDraft` | DRAFT / PUBLISHED                                        | 核对生命周期版本、发布预览与修订，发布还检查工作流版本。验证访客可见范围和公开动态，工作完成不自动代表公开 |

### 共享数据语义，分别准备环境

共同约定身份与资源状态。`member` 是账号别名，涉及社区成员权限时要核实实际关系。全栈沿用[用户夹具](../../frontend/e2e/fixtures/users.ts) 的独立 run、隔离会话和成功后清理机制，失败时保留待清理的 run。SQL 用隔离库原生夹具，Load 用专属数据。报告记录实际规模、版本、缓存、积压、重试和清理状态，排除登录原始输出、令牌及 Cookie。

各执行器只选有业务意义的组合。浏览器设备、SQL 规模、构建语言和并发分布各自管理，避免全局 Profile 全排列。例如评论 SQL 对比 10 和 50 条时，E2E 无需跟着跑两遍。

## 统一验收路径

| 时机           | 执行范围                                               | 交付证据                                         |
| -------------- | ------------------------------------------------------ | ------------------------------------------------ |
| 本地开发与验收 | 运行受影响的实际业务入口或生产构建，解释新增查询与依赖 | 场景、复现方式、基线与候选差异、必要性           |
| PR CI          | 按变更路径选择场景，公共依赖变化展开到所有相关消费者   | Job Summary 展示差异，上传机器可读报告和诊断产物 |
| 定期任务       | 固定环境跑多种数据规模、并发、冷暖缓存和浏览器场景     | 趋势、吞吐、尾延迟、异常入口及可复现样本         |
| 合并后         | 在受信任的目标分支生成带提交标识的基线                 | 可追溯的基线历史，预算变更独立记录               |

原生执行器从测试元数据或目标定义发现稳定键，清单直接引用，改标题或移动文件仍能绑定。允许多场景引用同一键，重复定义、悬空引用或删除仍被引用的目标均报错。

## SQL 按业务入口测量

优先覆盖 Community SSR、文章详情、分页评论、Dashboard 初始化和发布 Doc。随后加入 Assets 批量处理、Oban 空闲调度和任务追平。Gate 权限读取归入触发它的业务请求，避免漏掉多次授权产生的重复查询。

1. 固定请求字段、身份、社区、数据分布、分页参数、缓存状态和数据库夹具版本。用隔离库运行真实入口，将初始化和造数排除在采样窗口外。
2. 关联请求、GraphQL 操作和 Ecto 查询，区分主请求、关联加载、事务与异步任务。记录 SQL 次数、归一化指纹及重复次数、查询总耗时、连接池等待、返回行数和端到端耗时。报告不保留绑定参数或业务正文。
3. 同一列表分别请求少量和多量记录，观察同一指纹是否随记录数增长。重复指纹是排查线索，确认存在逐条查询后再将增长模式写成回归断言。
4. 对热点查询在隔离夹具上检查执行计划、实际扫描行数、循环次数、返回行数与 Buffer。定期压测同时记录样本数、P50、P95、P99、吞吐、失败率；异步任务另记每任务成本和停写后的追平时间。

例如分页评论从 10 条增加到 50 条时，若作者查询从 10 次增至 50 次，报告应指出对应指纹、入口和增量。若仅是固定增加一次权限查询，应说明业务理由并复核入口预算。示例数字不代表现有测量结果。

## Bundle 按应用和路由测量

沿用 [Community 生产构建](../../.github/workflows/build-community.yml)，参考 [Icons CI](../../.github/workflows/icons.yml) 中基线与候选对照的做法。先测 Community 公开阅读页、Dash 编辑页和 Landing 首页，再覆盖 Widget、Apply 等入口。共享 core、语言包、图标、构建配置和锁文件变化要触发相关应用。

| 层次   | 采集口径                                                                                           | 重点回归                                                    |
| ------ | -------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| 客户端 | 按路由汇总首屏静态依赖，按文件去重，分别统计 JS、CSS 的原始、gzip、Brotli 体积（KB）；异步资源单列 | 公开页加载编辑器、Landing 引入社区业务、Widget 引入完整应用 |
| 服务端 | 单列 SSR 入口及运行时依赖，区分部署产物、外置依赖和调试文件                                        | 全量 locale、Dash 专用模块、无用图标进入服务端              |
| 浏览器 | 固定设备、网络、预热与交互脚本，记录下载、解析执行、Hydration、LCP 和交互延迟                      | 体积稳定但长任务增加、首屏变慢                              |

用构建清单或模块依赖图追踪增量，输出引入路径，避免按带哈希的文件名比较。定期浏览器测试采用可复现的交互序列，真实用户 INP 单独观察。构建产物体积不能替代运行时测量。

## 比较、门禁与例外

基线与候选使用同一目标分支基准提交、工具链、测量器版本、运行环境和测量配置。记录两侧提交、锁文件摘要、夹具版本与场景标识。依赖更新本身是测量对象，两侧分别使用各自锁文件。缺少可比基线时，优先在同一作业重测基准提交；仍不可比则标记原因，禁止将缺失值当作零。

- **先报告。** 按入口列出基线值、候选值、绝对增量、相对变化、预算和结论。基线为零时只比较绝对增量。附 SQL 指纹或新增依赖路径，便于定位。
- **再阻断。** 经重复测量稳定后，逐场景启用 SQL 次数上限、已验证的 N+1 断言、禁止依赖和 Bundle 体积预算（KB）。保留总量上限与单次增长限制，防止连续小幅增长。严格场景采集失败或不可比时单独报错，不能静默放行。
- **隔离噪声。** 共享 runner 上的毫秒差异只报告。定期任务固定负载并交错运行两侧，记录有效窗口和波动范围，样本不足不判定尾延迟回归。
- **复核例外。** 合理增长在 PR 中说明用户收益、受影响入口、实测增量和替代方案。预算调整需负责人复核，临时例外注明范围和到期时间。候选产物不能自行覆盖目标分支预算。

### 预算如何匹配样本

预算跟随测量对象。SQL 用场景与 case 定位，例如 `comment.page / sql / author-scaling`。共享 Bundle 用 `bundle / community.post.detail / initial` 定位，引用它的场景不再各配一份上限。每项预算再指定比较类型、必要的样本维度和指标。下表以相同游客身份和缓存条件下的评论查询为例。

| 比较类型       | 预算键后缀示例                               | 判断依据                               |
| -------------- | -------------------------------------------- | -------------------------------------- |
| 单样本绝对上限 | `absolute / size=50 / sql-count`             | 50 条的 SQL 总数，10 条可有独立上限    |
| 同版本跨规模   | `scaling / size=10→50 / author-query-growth` | 同一版本作者查询次数之差，排查逐条加载 |
| 同规模跨版本   | `delta / size=50 / sql-count`                | 候选 50 条减基线 50 条，定位 PR 增量   |

各比较单独出结论。跨规模要求两端样本都有效，跨版本要求相同样本键与可比环境。缺失、实际规模不符或拿 10 条对比 50 条均不能得出跨版本结论。

严格指标没有匹配预算或匹配多项时报告配置错误。例外只能放行指定范围内的数值超限，不能豁免正确性失败、漏跑、采集失败或不可比。

绝对预算报告区分 `within-budget`（预算内）、`new-regression`（新增超限）、`existing-over-budget`（既有超限持平）、`improved-but-over-budget`（改善但仍超限）和 `worsened-over-budget`（既有超限继续恶化）。单独显示增量和跨规模结论。启用严格检查前，目标分支应已达标或具备明确限时例外，改善标签本身不豁免超限。

**验收策略的来源。** 按目标分支已批准的预算、模式、触发范围、必需 case、规模和指标，对照原生执行器输出的结构化标识与实测样本逐项核销。候选策略单独试算，报告增删和降级。复杂断言、夹具和测量器的语义由代码审查和注入 N+1 等受控自测验证，公共校验器只核对声明与结果。下线或升级经负责人复核、合入目标分支后生效，测量口径变化先重建基线。

## 采集可信度与试点

**先验证业务结果。** GraphQL 返回错误、数据缺失、错误页或权限不符时，保留诊断但不判定性能改善。比如 SQL 从 18 条降到 12 条，返回行却从 220 增至 3800，请求从 35 ms 增至 89 ms，需先查关联放大。以下数字均为模拟。

**SQL 试点。** 读取两侧实际 [PagedComments](../../frontend/core/unit/Comments/schema.ts) 及展开的 Fragment，记录字段差异。覆盖 `entries`、`pinnedEntries`、`replyToComment`、`replies` 和 `pageInfo`，验证实际返回规模。复用[分页静态检查](../../scripts/check-pagination-n-plus-one.mjs) 排查已知模式，运行时验证实际次数。只改前端字段或共享 Fragment 也要命中 SQL，手写旧查询会漏掉新增关联。

**翻页证据分两层。** [公开分页](../../frontend/core/query/comment.ts) 执行 `PagedComments`。[客户端](../../frontend/core/unit/Comments/pagination/usePages.ts) 逐页收集 ID，[用户态查询](../../frontend/core/query/viewer.ts) 决定是否启用及如何拆分 `CommentViewerStates`。由真实客户端测试或 Playwright 验证批次、游客跳过、缓存命中和历史页重取。

Elixir case 只证明指定请求序列的数据库成本。只有把真实页面翻页动作、全部 GraphQL 请求及每次操作的完整后端采样关联起来，才报告实测翻页总 SQL。缺项单列，禁止用手工重放的合计补齐。

| case                                    | 样本与验收条件                                                                                                                                                                                 |
| --------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `author-scaling`                        | 固定页次，对照真实返回 10、50 条的多作者数据。规模变化只证明增长趋势                                                                                                                           |
| `offset-next-page` / `cursor-next-page` | 按[有效分页配置](../../frontend/core/query/commentPage.ts) 记录 `configRevision`、请求及返回规模。分别用 page/size 与 first/after 连读两页，对照夹具核对顺序、去重、缺漏、置顶展示及下一页边界 |
| `nested`                                | 客户端核对置顶、引用、回复、回执和用户态合并，检查追加一页是否无故重取历史页                                                                                                                   |
| `viewer-batching`                       | 当前每批上限 100。冷缓存下，登录用户单页去重后 99、100、101 个有效 ID 应发 1、1、2 次用户态请求，游客或空集合为 0。页面无法构造时用客户端查询测试验证并标明页面覆盖缺口                        |
| `deep-pagination`                       | Nightly 单独比较深页成本，不阻塞首批试点                                                                                                                                                       |

采集器独立测试主进程、并行 Preload、Dataloader、事务、其他并发请求、造数排除和 Oban 归属。注入已知查询验证采集无遗漏、无串扰，检查异常和脱敏。只过滤 `self() == owner` 会漏掉其他进程。无法证明完整时标记采集失败。另记解码时间和事务次数，不能把并行 SQL 耗时之和当作页面耗时。

**逐次验证 SQL 样本。** 每次执行核对采样起止、请求 ID 与操作、关联进程是否收齐、事务边界和异步任务归属。隔离窗口内出现未归因查询时，先排除无关流量，仍无法解释则采集失败。SSR 同时记录页面总 GraphQL 与 SQL 次数、跨操作重复读取和 Hydration 重取，保留每个操作明细。用故意漏掉关联进程、混入未知查询、返回错误响应的样本验证三者均不能产生有效性能结论。

记录两侧展开 Fragment 后的文档摘要、字段差异及脱敏变量形状。相同输入用于比较实现成本。实际请求增减字段但业务目标及数据规模可比时，单列产品请求变化带来的成本，避免全部归因于后端。分页语义、身份或数据边界改变而无法对齐时标记不可比。

**文章详情 SSR 证据。** [现有浏览器用例](../../frontend/e2e/scenarios/community/post/read.live.spec.ts) 验证预览和重访正文。[已有 SSR 测试](../../frontend/e2e/scenarios/community/post/ssr/ssr.spec.ts) 覆盖帖子列表分页，[应用配置](../../frontend/e2e/playwright.config.ts) 使用开发构建和模拟 GraphQL。生产构建成功也不能证明详情原始 HTML 有正文。

`post.detail` 用同一篇文章直达详情，先从原始 HTTP HTML 解析正文节点，排除仅出现在序列化脚本中的文本，再核对 Hydration 后正文一致且没有非预期重复请求。仅真实 API 环境提供页面 SQL 证据。首屏并列报告初始 JS、CSS、HTML 体积（KB）、序列化 Hydration 数据体积（KB）和初始 GraphQL 请求数。内嵌数据属于 HTML 子集，不能重复累加。新增指标先报告，口径稳定后再定预算。

**Bundle 试点。** 以 [Community](../../frontend/community/README.md) 游客直达 `/:community/post/:id` 为例，固定语言与内容。根据[构建配置](../../frontend/community/app.config.ts) 纳入入口、Root、Community、Post Layout、页面、共享 Chunk 和 CSS。区分全量构建、路由静态依赖、浏览器冷启动实际加载、打开编辑器等交互增量。标记预加载、缓存与测量截止点。启动资源与静态依赖可能重叠，不直接相加。核实依赖后再制定编辑器、Dash 专用模块、完整图标集、全量语言包、AI 或转换库的禁止规则。

比较前核对两侧路由、语言、生产构建目标、插件列表、非敏感环境摘要、压缩参数、资源纳入规则和启动截止点。保存实际文件集合及差异。Community 的 `E2E_AUTH_STACK=1` 会跳过 Cloudflare 插件，不能直接拿该构建代替生产基线。用不同插件配置验证比较器会拒绝不匹配的产物。

## 首期目录与维护成本

以下为目标布局，现有 E2E 登记文件采用 JSON。预算与报告文件随试点增加。

```text
groupher/
├── scenarios/
│   ├── README.md
│   ├── registry/              # community.json、post.json、comment.json 等
│   ├── budgets/               # sql.json、bundle.json
│   └── schema/                # registry.json、report.json
├── scripts/scenarios/         # validate、select、run、summary
│   └── bundle/                # Vite 图采集、跨应用路由目标和度量
├── frontend/
│   └── e2e/                   # 现有 scenarios、fixtures，按需增加 reporters
└── backend/api/
    ├── dev/seed/              # 现有数据准备
    └── test/performance/      # support、comments、posts 等原生测试
```

[Mix 测试路径](../../backend/api/mix.exs) 包含 `test`，现有 [ExUnit 配置](../../backend/api/test/test_helper.exs) 和[后端 CI](../../.github/workflows/backend-tests.yml) 未排除性能采样。拟给采样用例加 `:performance` 标签，普通 `mix test` 和后端 CI 默认排除，专用入口显式选中并在隔离库串行采样。采集器普通单测继续进常规 CI。

用三次日常改动验收维护成本：

- 新增普通 E2E 只写测试并登记引用。
- 既有场景增加 SQL 检查只写原生 case 并登记引用。启用预算时再补对应约束。
- 复用已有 Bundle 目标只加一条引用。多个场景同时命中时验证只测一次且各自能查到结果。

公共脚本负责校验、选择、调用原生命令和汇总。预算数字只在 budgets 维护，基线与诊断产物由 CI 存储。正式接入后，AGENTS.md 和 GrStack 指向验收入口，领域 skill 维护取证步骤。

## 统一选择、独立执行

```bash
# 当前命令
pnpm scenario:affected
pnpm scenario:run post.detail
pnpm scenario:run post.detail --check e2e
pnpm scenario:run comment.page --check sql
pnpm scenario:run post.detail --check bundle
```

第一阶段保留独立 Workflow。E2E、Performance、Community Build 各自使用同一版本选择器和同一组输入生成可复现计划，按职责执行并分别汇总。后端功能测试保持现有边界。Performance Summary 只判定自身任务，不等待其他 Workflow，也不宣告全局通过。

报告绑定两侧 SHA、计划摘要、Workflow、run ID、run attempt、Job 和产物摘要。用例重试独立记录。首期 Performance 自行构建，只复用本次运行中配置相符的产物。取消、缺失或计划不符时不借用同 SHA 的其他结果。跨 Workflow 汇总和调度等出现实测成本问题后再评估。

未写 `triggers` 时沿用清单所属应用或领域的默认路径，例如评论域覆盖 Comments 目录和 `frontend/core/query/comment*`。特殊路径只追加。测试、case、目标或预算自身变化须选中所有引用场景。共享依赖影响不明时运行相关整组，无法确定归属则报配置错误。

**防止选择器被外层过滤跳过。** [全栈 E2E](../../.github/workflows/e2e-scenarios.yml) 和 [Community 构建](../../.github/workflows/build-community.yml) 的 paths 未覆盖根目录清单，[后端测试](../../.github/workflows/backend-tests.yml) 只列出部分前端输入。各参与场景验收的 Workflow 保留不受业务 paths 过滤的选择与汇总入口，业务路径过滤放在选择之后。计划固定基准与候选 SHA、清单和选择器版本、计划摘要。执行器回传相同标识，汇总时逐项核销。只有成功选择并明确排除的项目才能标未涉及，已选无结果标漏跑，计划不匹配或选择器失败不得通过。

分别用仅修改 `scenarios/**`、`scripts/**`、`pnpm-workspace.yaml`、前端 Query 或共享 Fragment 的 PR 测试触发。保留完整 E2E 并对照实际结果，特别检查未选中的失败用例，解释并修复漏选后才允许缩减。

Performance 初期设 Select、SQL、Bundle、Summary 四个 Job。SQL 与 Bundle 并行，仅复用本次运行中身份及配置匹配的产物。Summary 即使上游失败也要汇总，分别解释未涉及、未采集、不可比、执行失败、超限和通过。严格场景不可比或采集失败单独阻断。用无关改动、共享改动及上游失败验证分支保护下的最终状态。

### 覆盖矩阵和 PR 示例

分别统计场景、适用检查、变体、实际断言及本次结果。未声明列待核实，只有确认不适用才从分母排除。重试和共享目标回链不重复计数。以下为模拟示例。

| 场景              | E2E        | SSR    | SQL    | Bundle | Load   | 本次结果示例 |
| ----------------- | ---------- | ------ | ------ | ------ | ------ | ------------ |
| post.detail       | 直达与预览 | 已登记 | 已登记 | 已登记 | 未覆盖 | Bundle 超限  |
| comment.page      | 部分覆盖   | 未覆盖 | 已登记 | 不适用 | 未覆盖 | 检出逐条查询 |
| ticket.transition | 未覆盖     | 不适用 | 未覆盖 | 不适用 | 未覆盖 | 未采集       |

| 场景与指标                 |   基线 |   候选 |            增量 | 示例预算与诊断                          |
| -------------------------- | -----: | -----: | --------------: | --------------------------------------- |
| comment.page 游客 SQL      |     14 |     14 |               0 | 上限 16，通过                           |
| comment.page 成员 SQL      |     18 |     20 |     +2（11.1%） | 上限 20，解释新增权限读取               |
| comment.page 50 条作者查询 |      1 |     50 |    +49（4900%） | 10 条时已执行 10 次，定位 users.by_id   |
| post.detail 初始 JS gzip   | 238 KB | 324 KB | +86 KB（36.1%） | 总量 300 KB、增量 10 KB，均超限         |
| post.detail 禁止依赖       |      0 |      1 |              +1 | ArticleContent → SharedToolbar → Editor |

报告附命中原因、执行命令、实际输入条件、两侧版本、诊断产物及建议复现步骤。机器报告与界面统一用 KB，1 KB = 1,000。

### 后续优化

先记录等待时间、总机时、重复构建、缓存命中率和误报。验收 Workflow 使用固定版本的 Bun 执行场景脚本，沿用 pnpm 锁文件及原生执行器。选择作业交错运行 Node 和 Bun 并核对计划一致性，同时记录运行时准备、共享依赖安装及首轮与重复执行耗时。压缩算法会影响预算，因此生产 Bundle 使用锁定的 Node 压缩器。运行时对照产物单独留存。历史性能平台和大规模 Load 编排仍暂缓。

## 接入顺序与完成条件

1. **盘点。** 核对所有 `*.live.spec.ts` 的业务归属、断言缺口与 Seed。验证改名和移动仍能绑定，重复定义及悬空引用报错。
2. **点赞往返。** 列表与详情分别执行，每条只跑一次。按[实际操作](../../frontend/core/query/mutation/article/schema.ts) 区分 `UpvotePost` 与 `UndoUpvotePost`。区分本人选中与公开计数，验证准备、撤销失败、前置失败、内部轮询和独立重试的归属。
3. **评论分页。** 验证普通套件与后端 CI 不跑采样，专用入口每个选定样本只执行一次。核对两种分页、嵌套、规模增长和客户端拆批，漏采不得报告翻页总 SQL。注入逐条查询并恢复，验证归因与正确性。
4. **公开文章。** 验证详情首屏共享目标只计一次回归，列表和交互不误报通过。核对原始 HTML、Hydration 重取、生产依赖引入与恢复，拒绝非生产产物。
5. **选择器对照与 PR 只报告。** 保留全量 E2E，验证无 `triggers` 的默认选择及只改测试、目标或预算时的命中。检查独立 Workflow 触发、计划与产物身份、重跑、无基线及漏跑，记录波动和 CI 成本。
6. **逐场景启用门禁。** 验证降为 report、删除触发路径或移除 50 条样本均会被检出。核对三种预算、既有超限及例外到期。优先 N+1 和禁止依赖，再设 SQL 次数及首屏体积（KB）预算，未覆盖入口继续人工验收。
7. **扩展与维护。** 扩展发布、互动、删除、Ticket 和定期 Load。新增业务同步登记，测量方法变化重建基线。落地后更新正式指南、skill 和本提案的实施状态。
