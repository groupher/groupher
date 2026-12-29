# Monitor V3 实施记录

状态：全部 BE/FE 本地实现与验收完成，secondary 已恢复初始停止状态；最终提交和 Git 复核见交付报告。

以下带“当前/续跑”措辞的旧章节均为历史checkpoint；以文首批次状态和文末最终记录为准。

- worktree：`/Users/xieyiming/.codex/worktrees/monitor-v3/groupher`
- 分支：`dude/monitor-v3`
- 远端基线：`79f8b1efa5803d15d5ddcb1c329039c126101ff5`
- 主工作区 dev 比远端领先 1 个提交，未带入。
- 两份设计文件 SHA-256 已与主工作区一致核对。
- 已使用本任务登记secondary与独占dev/test；没有接管primary或其他环境。初始运行状态恢复待最终收尾。

## 批次

- [x] BE-01 基线验证与数据合同
- [x] BE-02 全量命名与迁移（空库、存量副本 A、身份及实际恢复验证见 naming-plan.md）
- [x] BE-03 采集与计量（采集回放、并发、故障隔离、字段回退及静态检查通过；查询和比率在后续批次）
- [x] BE-04 请求与决定查询（详情、独立授权、快照、十万条 SQL 对照及相关回归通过）
- [x] BE-05 统计趋势
- [x] BE-06A 生命周期
- [x] BE-06B 四类检测器
- [x] BE-07 三来源摘要
- [x] BE-08 后端综合验收（3560项全绿；整体验收收尾另列）
- [x] FE-01 三个原型及自主设计评审
- [x] FE-02 页面接入
- [x] FE-03 联合验收

## 25 条审查检查表（原始检查目标，实际结果见证据索引）

保留原 15 条和 3 条补充意见，追加定稿审查的 3 个 P1 与 4 个 P2，共 25 条。此表保留原始检查目标，逐条实际结论见[25项证据索引](review-evidence-index.md)。

| 编号   | 批次              | 必须能复现的检查                                                                                               |
| ------ | ----------------- | -------------------------------------------------------------------------------------------------------------- |
| 01     | BE-01、03、05     | 失败归属完整时为 10/100，覆盖不可靠时禁用比率                                                                  |
| 02     | BE-06A            | 空候选不能批量关闭问题，只有明确恢复才结束活跃                                                                 |
| 03     | BE-01、03、05     | 900 次无效凭据不改变根字段 5% 拒绝率                                                                           |
| 04     | BE-03、07         | 注入写入故障，独立出口收到信号，页面不报正常                                                                   |
| 05     | BE-07、FE-02      | 预览 D、C、B，直接展开更早分组，完整总数为 4                                                                   |
| 06     | BE-06A、FE-02     | 尚未恢复、人工处置和判断有效性分别展示                                                                         |
| 07     | BE-05、06B        | 四规则分别覆盖分母、阈值、恢复、重复告警和分组上限                                                             |
| 08     | BE-04、06B、FE-02 | 快照换代提示并回首页，证据过期独立处理                                                                         |
| 09     | BE-02、03、05     | 三类历史与新数据按资格对账，无虚构完成时间                                                                     |
| 10     | BE-02、08         | 改名不改变环境身份，生产缺失配置阻止启动                                                                       |
| 11     | BE-06A、07        | 同一检测器成功时允许部分分组样本不足                                                                           |
| 12     | BE-03、08         | 预留失败拒绝，诊断失败不改变业务结果，清理不破坏用量                                                           |
| 13     | FE-01、02、03     | 切换运行窗口不改变当前活跃问题及各来源检测时间                                                                 |
| 14     | FE-01、03         | HTTP 200 部分失败，三条决定可定位并返回                                                                        |
| 15     | FE-01、02、03     | 三来源复用页面与导航，各自负责选集、行、证据和权限，回归平台操作                                               |
| 补充 1 | BE-06A            | 失败只更新尝试，重试同一窗口能成功，旧任务不能倒退进度                                                         |
| 补充 2 | BE-06A            | A 恢复，消失的 B 保持活跃并提示样本不足                                                                        |
| 补充 3 | BE-03、07、08     | 社区 A 看不到 B、全局未知归属或采集失败数量                                                                    |
| P1-01  | BE-06A            | [同窗口修订](../../monitor-v3-contracts.md#窗口修订与连续次数)只贡献一次，结论反转可撤销，版本变化重新累计     |
| P1-02  | BE-06A            | [MCP 两条写入路径](../../monitor-v3-contracts.md#mcp-人工处置与复发)共用判断，通过五组处置与复发回归           |
| P1-03  | BE-06A            | [并发回写](../../monitor-v3-contracts.md#并发尝试与回写)覆盖跨窗口、同修订、回滚和超期重试，旧失败不覆盖新成功 |
| P2-01  | BE-01、03、05     | [多根字段](../../monitor-v3-contracts.md#请求操作分类)只计一个请求与一个耗时样本，决定独立计数                 |
| P2-02  | BE-04、06B、07    | [分页快照](../../monitor-v3-contracts.md#分页快照策略)排除迟提交，排序跨页变化明确失效                         |
| P2-03  | BE-02、08         | [两阶段演练](../../monitor-v3-contracts.md#两阶段演练)各有升级与回退记录，最终版从原始基线完整升级             |
| P2-04  | FE-01、02         | [浏览器设计评审](../../monitor-v3.md#fe-01-设计评审)展示三个原型与同尺寸对照，用户确认后才推广                 |

## 最后补充要求

- [x] 同窗口修订恢复进入窗口前的完整分组集合，覆盖恢复反转、样本不足和分组消失。
- [x] 成功发布主动验证当前尝试、状态、期限、窗口、版本和成功进度。
- [x] API 原型使用 HTTP 200 部分失败、多根字段、三条决定、长 ID 和可展开证据。

## 当前续跑状态

BE-02 至 BE-04 本地批次验收通过，实施继续进入 BE-05。BE-01 的完整字段映射、失败回放及统计资格仍需随采集合同补齐，不能视为完成。
本轮未交接或启动共享 Dev Hub 产品服务；独占 dev 库已恢复为原始 869 迁移基线，后续 BE-08 必须从此原始备份重新建副本 B。
任务私有 Node 26.15.1、pnpm 12.25.1 已准备并启用，官方 Node SHA-256 校验通过；系统默认工具链未改动。后续 Node 命令先执行 `source .playwright/monitor-v3/toolchain/activate.sh`。
FE-01 采用任务明确授权的 Agent 自主评审流程，保留三原型、截图对照和全部状态验收，未获用户亲自设计确认。

命名批次提交：`0e68f8dc3`（标准提交钩子通过）。工作区在该提交后干净。完整 V3 目标仍为 active，未完成整体交付。
两份主工作区设计文件再次只读核对未变化：主方案 SHA-256 `b16df7d151b54db1c92653e29bdc557866f9db95982a30472d5000f4070c3a58`，合同 SHA-256 `2aa1192773e1c6aa592258d8909604db9d471d07b2cbb5fa22b6f2639e293fe0`。本 worktree 只做格式化和已迁移源码链接修正，保留设计语义。

## BE-03 当前实施结果

采集写入、独立真实目标、执行结果、Access 阶段与独立采集信号已经实现。详见 [API 采集合同](api-collection.md)。受控真实 GraphQL 回放验证 90/10、95/5 加 900 无效凭据、三根字段与三决定、部分失败和错误响应；不是最终浏览器原型证据。

共享相关回归 134 项通过；连接关闭专项 12 项通过。首次共享回归的 MCP 双池限流因 PostgreSQL 连接数耗尽失败，任务测试进程池缩到 5 后通过，并已在全新本任务测试库单独重跑 1 项通过。没有停止其他 worktree 服务。

新增字段 down/up/down/up 验证通过，历史完成时间和执行结果保持未知，原始计量身份和 HTTP 事实不变。目标测试库重新从空库执行完整 883 迁移，dev 库仍是独立原始 869 迁移基线；BE-08 的备份 B 规则不变。

`docs:check`、`mix lint.style`、`mix lint.context`、`mix lint.db_columns` 已通过，编译无警告。BE-04 接续请求和决定的稳定 ID、详情、授权关联、筛选和快照；BE-05 实施统计资格及覆盖不可靠时禁用比率。BE-01 的完整三来源字段映射和统计资格仍未全部完成。

## BE-04 当前实施结果

请求和决定的稳定身份、独立详情、双向关联、全部筛选及签名快照已实现。集合摘要覆盖内容变化，分页前后复核实际集合。两连接迟提交、旧预留补写、清理和排序更新均明确失效。详见 [API 读取合同](api-reading.md)。

专项 19 passed；相关 Monitor / API / Credential / MCP / Passport 回归 117 passed，8.4 秒；规模专项单独 1 passed，6.8 秒（默认排除的 performance 用例已明确单独运行）。两个社区 100,000 行、匹配 50,000 行的真实 GraphQL 查询，对照 5 轮中位耗时由 1096.228 ms 降至 132.438 ms，SQL 保持 7 条，未加索引。完整计划与限制见 [SQL 证据](api-query-performance.json)。

SDL 生成、GraphQL 合同、79 源文件生成检查、Core / Dash 类型检查、docs:check、Elixir style / context 与 115 字段分页复杂度检查通过。BE-03 本地提交为 `9eb26c9e4`。BE-05 将实现与该读取范围一致的指标字典、趋势、覆盖资格及失败率禁用；完整 V3 尚未交付，FE 仍未开始。

## BE-05 当前续跑入口

BE-04 已本地提交 `b7a5deca7`，标准钩子通过。BE-05 正在实现，尚未验收完成：新增共享 Eligibility、Measurement、Buckets、Coverage、Presentation、Stats；Workflow.selection 复用列表授权及可见范围。共享聚合、Collection 和 Persist 的 15 项回归通过，P95 过滤使用 Ecto filter(fragment(...)) 后再 type(:float)。

当前统计整体查询、桶及资格展示代码刚写入，尚未编译验证，GraphQL 统计字段尚未接入；需补集成、UTC/DST、健康缺失、未完成和同口径 SQL 测量。Coverage 暂只证明本节点；生产环境完整性保护仍返回 environment_coverage_unverified，BE-07 必须完成明确拓扑与独立健康信号的核验，不能留下该占位保护后声称完整交付。Collection.snapshot 已改为 GenServer.call，确保读取前处理已有采集信号；未知目标采集失败只向资格传递不可用状态，社区不得收到平台计数。

## 并发实施检查点（2026-12-18）

用户已明确要求尽量并发，现由主代理整合查询与接口，三个子任务分别实施前端、API/MCP 检测及投递健康、共享生命周期与来源摘要。继续使用同一独占 worktree，所有改动仍属本次授权，尚未 push。

- BE-05：共享资格、原始样本 P95、UTC/DST 连续桶、覆盖与不可用比率、GraphQL Stats 已实现；核心统计与桶 7 项通过，真实 Schema 统计专项亦通过。当前正在补真实 Plug → Stats 与 MCP 同样本 P95、完整 SQL 测量，未作最终验收。
- BE-06A：Attempt 身份、期限、失败隔离、分组基线和同窗修订已实现；修订、并发、回滚等聚焦回归有通过记录，新增完整执行状态与最终复查用例仍待联合回归，不视为批次完成。
- BE-06B：四类 API 规则、稳定分组、Evidence 检测快照及显式恢复已实现并有专项通过记录；共享流程与权限最终整合待验收。参数为 controlled-local-v1，不是生产校准结论。
- BE-07：来源摘要、完整计数、独立分组、列表集合版本及共享枚举正在接入。Collector 拓扑验证与 MCP Worker 独立投递健康已写；Worker TypeScript 全套 43 项通过，真实托管 Worker 回放尚未完成。
- FE-01：已实际查看并保存 1440×1000 AssetsHub 对照图；开始复用项目组件、Salon、受控 Drawer，正在准备三来源代表性持久化样本。前端操作首次 codegen 通过；最终代码、三原型状态矩阵和截图评审尚未完成。
- 目标 dev 库现已升级至 004，test 已升级至 006。此前“dev 仍为原始基线”是较早检查点，已不代表当前状态。BE-08 必须从私有不可变 `pre-v3.dump` 重新恢复 B，禁止从当前 dev 复制冒充第二次独立演练。
- 本任务使用隔离 secondary Dev Hub；primary 未交接、未改服务集合。为集中编译与迁移，secondary Phoenix 已通过公开入口暂时停止，后续必须恢复并真实浏览器验收；结束后恢复 secondary 原停止状态。

整体目标保持 active；BE-01、05–08、FE-01–03 均不能标记完整交付。

## 最终联合验收记录（覆盖以上历史checkpoint）

最终完整后端在公开重建的空test887上执行：3560 passed、0 failures、45 baseline skipped、56 baseline excluded，1326.9秒；日志`.playwright/monitor-v3/be08-full-backend-clean-final.log`。先原样聚焦PublicCache第251行1项通过1.4秒，再运行完整suite；OAuth本轮约13秒、status0。第三轮因PublicCache全局健康失败中止的历史不抹除，详见[后端回归](backend-regression.md)。

正式原生场景8/8通过，3.6分钟，报告`.playwright/monitor-v3/scenarios-native-final-2/e2e/report.json`。额外一次真实Playwright处置链58.6秒：IGNORED v3→合法recurrence Reopen→Resolve v5；处置前真实Evidence token与列表endCursor均被拒绝，UI Retry清游标回首页并显示Resolved。证据`.playwright/monitor-v3/fe-platform-disposition-evidence.json`、`.playwright/monitor-v3/fe-platform-list-real-snapshot-stale.png`。FE-01/02/03 已完成授权的 Agent 自主设计评审、最终长ID/空分组/展开收起截图亲检；Earlier实际0、Unknown实际1，不冒称有更早历史成员数据。正式8/8及额外真实处置链证据见 frontend.md。

受管MCP aligned三phase已通过：实际unavailable原因分类；ACK1/failed、frontier、console及SummaryUnavailable；恢复后新producer total1且coverageSupported。配置按字节恢复，#16撤销后401400。详见[采集健康](source-health.md)，不把受控健康回放说成生产拓扑证明。

原生冷次曾出现409，失败保留；随后实际required9项及原1500ms探针预算四轮全过，公开URL通过。没有提高timeout、关闭TLS或声称从未失败。

BE01–08本地后端交付已具备完整回归证据。FE-01/02/03 已完成授权的 Agent 自主设计评审、最终长ID/空分组/展开收起截图亲检；Earlier实际0、Unknown实际1，不冒称有更早历史成员数据。正式8/8及额外真实处置链证据见 frontend.md。用户授权的Agent自主评审、三原型/四页截图与正式交互分开记录。

已核验12个本地提交，新增后端核心`a5c0aa4c1`与OAuth harness `33ecadb01`；主代理仍按边界追加本地提交。最终HEAD/全部提交、最终Git状态、secondary恢复初始stopped与primary前后对账由root填充[交付报告](delivery.md)。不push、不PR、不合并、不删除worktree；完整目标尚未标complete。

## 最终交付签核

FE-01/02/03 已完成授权的 Agent 自主设计评审、最终长ID/空分组/展开收起截图亲检；Earlier实际0、Unknown实际1，不冒称有更早历史成员数据。正式8/8及额外真实处置链证据见 frontend.md。

后端3560/0、原生8/8与真实MCP三阶段均已通过；旧失败记录保留。运行环境实际恢复见 [runtime-restoration.json](runtime-restoration.json)，7个run用户已封存、浏览器已清理，primary服务状态/URL前后完全一致。所有本地提交及最终Git状态见 [交付报告](delivery.md)与最终答复。

最终交付：FE01/02/03已全部签核，Earlier0/Unknown1、长ID及折叠实际复核通过；运行恢复JSON已归档，当前15笔实现/验收提交，最终文档第16笔及Git实测见最终回复。

## 交付后11项Review修复

基线8d4894542，按用户go逐项先红后绿；139项Monitor/性能专项、额外公开枚举及社区权限8项、前端26项、有效浏览器8+1均通过，运行已恢复。新鲜完整后端3583通过/0失败（633.0秒；45既有skip、56既有exclude），最终静态与语法等价整理后16项通过，分批本地提交与最终状态见本轮交付记录；本轮状态与限制统一见[Review修复记录](review-fixes.md)，不能以此前交付的全量记录代替。

## 第二轮5项Review修复

第二轮Review发现第一轮仍缺跨留存、调度跨窗和原始Observer升级证据；不能把上一轮11项记录作为这些边界已通过的证明。本轮基线324725cbe，5项主体已修复，逐项业务红及最终162项Monitor/GraphQL/性能回归、前端45项已通过。原始备份869→887→889升级、实际Evidence读回、恢复869原列指纹、空889均已通过；完整后端3597/0与同批原生浏览器9/9均已通过，运行已恢复初始stopped，已按Logs、MCP、API、前端及证据分5笔本地提交归档。最终状态、本地分批提交及限制统一见[第二轮修复](review-r2-fixes.md)，不push。

## 第三轮5项Review修复

基线c736180f4，聚焦历史采集失败后的推进、首批全部迟到、真实Observer调度升级、Logs连续窗口及部分证据留存。成熟Monitor172/0、追加升级5/0、最终完整后端3610/0、FE45/0及同批原生9/9通过；原始备份实际Job发现并修复旧NULL cutoff，重新升级890、恢复869指纹及空890全库通过。运行已恢复stopped、primary/env不变，分3笔本地提交且不push。当前结论见[第三轮修复](review-r3-fixes.md)，旧轮记录保留历史，不替代本轮验证。

## 第四轮复审：乱序投递与已确认历史窗口

两个P1已先红后绿修复。新社区首次乱序按可见Call、可信Producer前沿及留存边界初始化；Collector事实、当前Producer状态和指定窗口资格分开，当前pending/failed提示保留。18条新后端业务回归、最终含权限专项19/19、Monitor联合189/189（含performance）、Worker健康协议17/17及类型检查通过；空库完整后端3628 passed、0 failures、45 skipped、56 excluded，650.818秒。全程不变更共享运行环境、23端口无监听、registry/env字节保持初始。本地分批提交，不push，见[第四轮验收](review-r4-fixes.md)。

## 第五轮复审：首次未知初始化与共享协议合同

1个P1与1个P2完成。首次无State且健康不可验证时不发布检测和进度，恢复后真实Job重新初始化；Worker报告8例直接消费，只统一平移时间，动态构造器分开。最终基线29例26通过/3业务失败；修复后Monitor联合201/201（含performance）、Worker17/17及类型/静态检查通过。首轮全量一条CMS Assets超时，新库单项8.9秒通过，再以相同seed660780空库全量3639通过/0失败、45 skipped/56 excluded、639.204秒；首次失败保留，未改Assets代码或预算。环境与配置未变，23端口无监听。分批本地提交，不push，见[第五轮验收](review-r5-fixes.md)。

## 最新dev集成验收

695d9120f与本次fetch的dev 7a67c7ab1已集成为b78a6dabf。Bun1.5/cf下修复配置入口/Monitor bindings及UTC测试夹具交集；MCP60、Dev Hub249（4跳过）、后端相关211（2性能排除）、类型/GraphQL/Bun门禁、Dash/Community构建、MCP隔离OAuth及原生9/9通过。新run140秒准备、原生159秒，已清理样本/浏览器、封存账号及恢复owned停止，registry/env字节不变、23端口无监听。用户明确不需要历史数据兼容，本轮未新增；重复备份演练不作为本轮交付条件。见[集成验收](integration-dev.md)。不push。
