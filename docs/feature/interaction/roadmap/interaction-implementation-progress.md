# Interaction 异步链路施工进度

> 状态：planned

[正式施工合同](async-reaction-stats.md) · [A0 最终决策](async-reaction-stats-a0/final-decision.md)

施工 checkout 为 `dude/interaction-async-a0`，A0 归档 `eba8c8536`，施工方案 `52c1ed40d`。全部阶段顺序实施，当前正式链路仍处于开发中。

## A1 数据与约束

- 正式模型由 CMS.Interactions 持有单份可靠事件、逐事件待办、合并目标进度、统计发布 fence、Stats、Preview 与发布覆盖凭证。事件历史身份与可擦除身份独立，投影 FK 与保留删除下界的 fence 独立。
- Analysis 模型新增动作账本、规范目标小时净变化、检查点及修正进度。现有参与身份及业务指标表在 A6 接入；首版计算选周检查点作为初值（五年密集序列 261 个周点对 1825 个日点，日点范围读取扫描更短）。每次修正最多 168 小时，不把该基线当作正式长期容量验收。A6 实测范围读取与修复，A8 复核完整成本。
- 测试库 `groupher_groupher_d6af7f10_d6af7f107ce11860_test` 仅增加新表，原实验数据未清除。已应用 migration `20261220000100`、`20261220000200`。
- `async_model_test.exs` 2/2 通过，包含事件去重、精确待办唯一键、未发布状态、零值发布与独立凭证保留，实际 Repo telemetry 断言三类 INSERT。首轮读取整行触发 Postgrex 不支持直接解码 roaringbitmap64，改用现有标量读取约定后通过。
- `mix compile --warnings-as-errors`、`mix lint.context`、`pnpm docs:check` 通过。文档检查发现冻结诊断使用 PostgreSQL `pg_locks.relation` 被命名 gate 误报，精确识别该数据库字段，保留实验源码。
- 空库通过 Dev Hub 新建本 checkout 的 dev 目标 `groupher_groupher_d6af7f10_d6af7f107ce11860_dev`，`db migrate --target dev` 全量迁移成功，两条新 migration 均为 up；未启动或切换共享运行时。A1 本地提交 `d627f04f`。

下一步接入 A2 Post 命令，保持 Gate、Lifecycle、Fact 和 Receipt，移除 Post 前台同步 Stats、Analysis 及逐事件投递，真实入口及读取按 A4.3 验收。

## A2 Post 命令

- Post 的现有 Gate eligible query、物理 Fact INSERT/DELETE 和 Command Receipt 保持。有效变化以一条集合 `INSERT ... SELECT` 写 InteractionEvent，冻结 binding、作者及实际 Fact 身份。Post 同步 Projection、Analysis 写入和旧逐事件 Outbox 登记退出前台。
- 认领新命令后检查本节点保护状态；重放先于保护检查，新请求拒绝后可在解除保护时用原 commandId 重试。持续积压保护的监控与正式错误展示留后续阶段。
- `async_post_command_test.exs` 4/4 通过（1.6s），含有效加撤、同 ID 重放、重复关系无变化、错误绑定、写入保护及外层事务回滚重试。真实 telemetry 断言有效操作一次源事件 INSERT，前台无旧统计、Analysis、逐事件 Outbox 写入。
- GraphQL 公开统计/私人状态与后台结果读取在 A4/A5 接入；同用户高并发和所有入口统一验收随核心闭环和 A7 复测。

## A3 可靠派发、领取与恢复

- A2 本地提交 `9fe063de`。独立 `InteractionDispatcher` 以持久 pending 为依据，批量源锁、逐事件 Todo、目标集合 Preview generation UPSERT、源确认同事务提交；未知来源单独保留失败 Todo。后台使用本 checkout 同一数据库的独立两连接 Repo，Oban 唯一派发 job，200ms 补扫作为实验初值。
- `InteractionQueue` 按实际最老合格目标选择，逐事件有界领取、代次、租约、确认、过期恢复、失败有限退避和定向重投；`InteractionProgress` 保存并保护合并请求中的新增代次。
- `async_dispatch_test.exs` 1/1 通过（1.0s），真实 Post 有效操作的两条源事件产生 8 条消费者工作，单次 Preview 集合推进；连续空派发无新增。实际 SQL 断言每批一条 Todo INSERT、一条 Preview UPSERT、一条源确认 UPDATE。模拟领取验证旧代次拒绝、后续 generation 保留、过期重领和单项失败后其他工作继续。
- Stats / Preview 正式发布 worker 与真实自动调度闭环在 A4 接入。其他消费者的实际消费与完整故障负载分别留 A6/A8。

## A4 核心统计、预览与实际 GraphQL 闭环

- A3 本地提交 `f12759129`。A4 Stats 采用 C2 四目标事务、最老合格 Todo 选择、progress→fence 锁序、锁后 Fact 集合读取、同一 Bitmap 表达式计算 Count、独立版本及实际 Todo 确认。重建使用数据库 Bitmap 聚合；整批失败有限二分，单目标失败保留退避与代次，删除下界阻断复活。
- Preview 单独领取代次并按当前 Fact 读取最近五位成员；列表相同仍确认其 generation。补扫唤醒唯一 Stats/Preview Oban 任务，执行时使用独立两连接 Repo。
- Post 公共计数/头像读取新表，本人即时状态查询 Fact，已发布本人命中另行计算。缺失已发布 Stats 的读取提示待修复；公开 GraphQL 与后续前端版本合同仍在 A5 继续。
- `async_publication_test.exs` 2/2 通过（2.2s）。四目标首次及增量发布、精确待办确认、缺行修复通过；满批实测各一次 Stats 集合 UPDATE、fence UPDATE、实际 Todo UPDATE。真实 Plug GraphQL 操作在公共计数仍为 0 时返回本人已赞，发布后重放命令返回当前公共计数 1。
- `async_runtime_test.exs` 1/1 通过（1.8s）：同 checkout 的隔离 test 库真实 Plug 确认，独立 Supervisor/Oban 启动后无人工调用发布入口，停止写入自动结清，匿名 GraphQL 成员预览及公共计数读回正确。新创建的测试夹具及尚未接入的消费者待办保留在隔离 test 库，原实验数据未清理。
- 此处是功能阶段的有限样本，完整读写共同负载、资源竞争、时效和普通性能差距仍由 A8 执行；A6 消费者尚未接入。

## A5 GraphQL 与前端私人状态合同

- A4 本地提交 `b98f62df4`。`ArticleInteractionState` 新增 `publishedUpvotesCount`、`publishedViewerHasUpvoted`，和该次读取的 revision 同版；`viewerHasUpvoted` 是实际 Fact。查询、Mutation fragment、生成类型和 GraphQL schema 已更新。跨设备重新读取仍为当前数据库状态，私有响应明确 no-store。
- Core 公开缓存不再以乐观操作增减公共计数；个人显示用同版公共 count + active − included。私人的请求/确认观察序号独立于公共 revision，旧响应只保留更新的公共配对，确认回执按账号与路径保护并在之后的私有观察后清除；同一规范文章操作串行。各 Post 点赞布局与固定头部使用同一计算。
- 六个前端测试文件 60/60 通过，覆盖六步计数合并、同公共版本私人状态变化、迟到请求、重放、跨账号、失败回滚与缓存。Core 类型检查及 GraphQL 生成产物检查通过。后端真实自动发布与 schema 私人读回测试 2/2 通过（2.6s），新账号会话可从合法私有读取获得已发布 count/included；响应为 no-store。
- 本批未切换共享运行时，浏览器实际产品联机验收留到整套入口闭合与 A8，私有缓存和 GraphQL 真实输入已有阶段测试。

## A6 消费者与历史计算

- A5 本地提交 `84b0197a1`。Analysis 独立领取真实事件，批量动作账本按 event/operation 去重，当前账号身份锁、动作次数、小时净变化、参与关系及确切确认同事务。迟到动作删除受影响的后续检查点，按周、每段最多 168 小时重算；完整周末值与待交接/失败来源在同一数据库视图查询，缺失覆盖返回 partial。
- Ticket 按来源和 actor 合并实际工作并可靠交给现有反馈投影，验证真实绑定来源。成就、通知按独立事件领取与效果确认，通知使用稳定投递键、先按账号锁顺序保护身份；Post 赞通知独立成员唯一键保证人数准确，最多五个展示成员。
- Stats 发布同事务登记下游 Search/Cache 合并工作；搜索先记录实际计划文档键及版本，Algolia 确认等待平台任务完成，迟到确认重新登记修复，定期重放已确认的期望键。缓存按已发布 generation 执行对应 Ticket 缓存失效。三张新增 migration 已在本 checkout 隔离 test 库应用。永久删除键集合仍需 A7 接入，外部旧回填及真实远端时效待 A8 验收。
- `async_analysis_test` 与 `async_effects_test` 合计 5/5 通过，迟到周检查点、重复动作、规范小时净值、真实绑定 Ticket、成就通知、有限头像集合与独立搜索/缓存工作均通过；新增周期搜索重放用例 3/3 通过。自动 Plug GraphQL + 独立 Oban 的六角色闭环 1/1 通过（5.2s）。搜索测试使用配置的本地同步 fake，未联系生产提供方。原始数据库的并发测试时出现连接数不足日志，串行运行已完成，未变更共享服务配置。
- 后续 A7 按入口清单覆盖非 Post 点赞、Article/Comment 表情、收藏，以及维护、删除和注销，退役同步链路。

## A7 规范关系与入口切换（施工中）

- Post、Blog、Changelog、Doc 和 Comment 点赞撤赞、Article/Comment 表情以及 Article 收藏有效关系，统一由原 Gate/Receipt 命令写 Fact 与 InteractionEvent；文件夹关联操作继续沿原账户合同。按关系维度派发 Stats、Preview 与合法消费者，Comment 动作不进入父文章 Analysis。各维度集合发布及本人当前 Fact 走同一正式实现。
- ArticleStats、列表排序、Ticket 来源计数、Comment 作者点赞标识、会员预览和 Analysis 趋势读取切换正式模型。私人 Article 点赞同版对仍用 upvote revision，公开合计 revision 由各 Stats 版本求和；Comment 公开互动 revision 同时纳入表情版本。成员头像按发布的用户 ID 读取当前资料。
- 已接入评论 tombstone/文章销毁的发布终止及删除键冻结、独立 Stats/Preview 修复登记和身份脱离 helper。旧互动逐事件 Outbox worker、同步普通投影以及旧 Preview job/恢复已移除，举报保留既有私有审核计数合同。物理账号注销入口仍需遵守当前账户生命周期缺失及 ALWAYS 删除保护，不能当作已交付的完整注销命令。
- 已运行 `async_dimensions`、`async_post_command`、`async_publication`、`async_dispatch`、`async_runtime`，第一轮 7 个、扩展后 11 个用例全部通过（包括四种 Article、Comment 删除后未派发事件不复活、独立 Preview、真实 GraphQL 自动消费）。后续修订仍需复测。A0 原始实验不重跑。
- 尚未闭合旧断言和原生 SQL 场景迁移、跨绑定动作归属、删除和身份脱离的完整对账、缓存旧回填、正式持续负载及 F01～F24 全矩阵；这些不能计入已验收范围。

## A8 第一轮实测和修复（施工中）

- [正式运行首轮证据](interaction-a8-evidence/README.md)在 `22ebd911e` 完成三对 4 并发热点与分散窗口，31,513 个有效变化无 GraphQL 错误、最终计数差异为零，最后一窗超过 30 秒排空上限，按约定停止。只读定位剩余 972 项均为 Ticket。12/24 并发和完整共同负载未执行完毕。
- 针对该路径将实际 Ticket 引用范围改为集合查询，并按来源/账号合并实际重算，空引用集合一次确认。25 个目标的真实 SQL 验证读取已发布路径和待处理范围各一次。冻结作者的 add-only 点赞奖励按受益人原子合计，收藏净奖励使用 Fact 身份账本支持撤销先消费，通知同样按当前事实判定旧收藏动作。Stats 和 Preview 各自推进缓存请求，所有有效 binding 一并失效，评论直接来源的 Ticket 缓存也订阅发布。
- 真实 GraphQL/消费、四种 Article 和 Comment、通知冻结归属、失败回滚等定向用例 29/29 通过，新增 Ticket 集合 SQL 与收藏乱序用例 5/5 通过。新增收藏奖励 migration 在同一隔离 test 和 dev 目标应用。完整故障矩阵、各类真实外部提供方和普通浏览器读写仍待验证，首轮性能失败保留。

## A8 第二轮及 Comment 私有读取补齐（施工中）

- `4ea6df9e7` 保留第一轮未结清的待办，在新窗口启动后 2,942 ms 自动结清 972 项。4、12、24 并发各三对热点与分散窗口全部完成。108,867 次确认变更、0 GraphQL 错误、0 最终计数差异。最低 86.980/s，最长结清 28,155 ms，正式性能目标仍未通过。每个窗口含后台角色采样及私人读探针。[实际证据](interaction-a8-evidence/README.md)。
- 通知对同目标、同成员、同冻结收件人与绑定的重复互动批量确认，保留每项待办、独立事务和失败拆批。Comment 接入同版 count/included、本人多个当前表情、点赞和表情独立 revision、同版作者点赞标识；公开缓存不受私人乐观状态修改。
- GraphQL SDL 和生成类型已更新。Core 类型检查、生成物检查和 239 个定向前端测试通过；12 个原生 SQL 场景通过，归档实验测试未执行。场景运行器按登记文件选择测试，避免无关历史实验重定义模块干扰正式入口。正式故障矩阵、混合互动负载与真实用户可见时效尚待验证。

## A8 第三轮与混合负载准备（施工中）

- `4d0aa2643` 后 12/24 并发定向复测 26,871 次变化，GraphQL 错误及计数差异为 0，最后一窗仍超 30 秒。保留 745 个通知与 58 个 Ticket 待办。热点通知合并有效，分散角色总成本仍高。
- 混合负载加入四种 Article、Comment、真实收藏夹、实际已绑定 Ticket 和反馈队列，首次启动暴露缺少 Oban job 的持久反馈唤醒。增加有界自动恢复及独立动态 Repo 支持；第二次启动原待办在 748 ms 内结清。两窗五秒样本 897 次有效变更，0 读写错误，统计与头像最终对账无差异。该样本为正确性复测，正式混合窗口与用户可见时效仍需采样。[证据](interaction-a8-evidence/README.md)。
- Ticket 可靠源的发起方在清理 Receipt 后仍可恢复；擦除后的身份也不会再从 Receipt 反查。实际 Ticket 反馈重建、结果重放、通知/成就及真实自动链路的 19 个测试全部通过。
- 账号身份脱离时现有 Analysis 参与者 owner 在解除账号关联前保存单篇匿名参与标识，正式源增加可空 `participant_ref`。脱离后由积压源补入动作和历史累计，已移除的当前 Fact 不会复活。隔离 test 库中新 migration 与新增入口测试通过，Analysis 三个定向用例全部通过。完整账户注销 owner、跨连接交错与所有外部清理仍属未完成范围。

## A8 正式混合首轮与死锁修复（施工中）

- `b5a7a317d` 后首次正式混合首窗 4 个 Comment 表情写错误。定向复现捕获外键锁与账号 `FOR UPDATE` 的真实死锁，涉及 Article/Comment 表情插入。消费者和邮箱调整为 `FOR NO KEY UPDATE`，保留账号脱离独占锁；短暂数据库冲突纳入原命令未决恢复协议。
- 修复后 4/12/24 并发各三对窗口全部通过，80,761 个确认、零读写错误、零最终 Stats/Preview/Ticket 对账差异，自动排空最长 19.613s。233 条独立哨兵的保守 Stats p95/p99 下界 3.623s/4.681s，Preview 2.272s/3.100s，Stats 有 3 项右删失。完整性能验收未通过。[实测](interaction-a8-evidence/README.md)。

- 补齐 Article 收藏与各表情独立私人版本组合、Comment 单调观测顺序、根管理员按失败代次精确重投及审计、默认关闭的有界留存清理。列表点赞和收藏排序改为读取规范 Stats，覆盖缺失与零值同序。新增重投 migration 已在隔离 test/dev 库应用。
- 定向后端 49 个、前端 240 个用例通过。扩展后端回归首轮 114/148、第二轮 134/148、扩展四种 Article 表情后 149/162；原失败涉及旧同步断言、真实排序遗漏以及隔离测试库内其他测试遗留的可靠待办。逐项修正并保留失败历史，最终回归以新运行结果为准。
- 全量本阶段扩展回归 162/162（25.7s）通过，留存定向回归 7/7 通过。文档检查、生成 SDL 与 Core 合同检查通过。

## A8 资源复测与恢复交错（施工中）

- `d37660262` 后四连接定向 12/24 并发四窗完成，20,464 个确认、零读写错误和最终差异，最长排空 15.693s。29 条独立哨兵仍超时效目标，增加连接未改善局部运行表现，保留两连接配置。真实 SQL 次数、累计排队、数据库计数及互动表存储差值已入库，[证据](interaction-a8-evidence/README.md)。当前环境 WAL 与 CPU 缺测。
- 17 个真实双连接准入和恢复测试全部通过（7.3s），包括 F15 清理与失败重投并行和 F22 身份脱离先于入账、入账先于身份脱离两种锁序。F22 此处验证现有身份脱离合同，完整永久账户注销流程仍未接入。

- F13 百万热点场景首次正式定向测试失败。普通目标被选中且最终计数正确，但原查询扫描近百万待办，领取 3.162s，批次发布 5.559s。按测量结果调整派发目标进度与 Stats 领取路径，保持精确 Todo 确认。留存增加默认关闭、配置后定期唤醒的有界后台工作和已完成来源候选索引，尚待重测。

- Stats 就绪目标改动完成，相同百万规模领取由 3.162s 降至 6.181ms，实际批次发布 422.587ms，普通目标对账正确；EXPLAIN 对 8 个就绪目标各一次索引探测。隔离 dev 与 test 库均完成新索引 migration。后端扩展回归 165/165，新增 F01/F12 重建与前台并发、F03 百目标损坏隔离、F21 版本 120 缺失拒伪零及 121 修复，一并定向回归 29/29。F14 真实停止派发五秒 smoke 通过，尚需实际一小时窗口。

- F19 补齐合并前后尚未处理的绑定归属，动作账本保留冻结源，实际指标及参与关系映射当前目标，无重复入账。F10 迟到动作已确认但周检查点未修复时返回 partial，修正后 complete。相关定向 17/17、Analysis 非独立连接回归 65/65 通过。
- F24 人数不变的成员替换与修复已真实发布，Ticket 通过新增独立修复角色完整核对来源，Search 本地 fake 接受迟到旧写后周期纠正，HTTP volatile Stats/评论/点赞排序关闭共享缓存，Query 合并仍保留独立版本。下游、恢复、发布及 Analysis 定向 32/32 通过；前端 53 个单元用例与 Community 合同、类型检查通过。真实外部环境未执行。
- F05 永久删除增加 Analysis 新表 Article 生命周期约束，删除与后台入账锁序一致。隔离 test 库的新增绑定重定向与生命周期 migration 均已应用；既有试验孤立行保留，新增写入及未来目标删除受外键约束。当前真实一小时派发停机测试运行于 `1831d2a60`，新 migration 待此窗口结束后在隔离 dev 应用。
- 新 Analysis 生命周期、F05 永久删除与既有 Article Trash/绑定用例共 39/39 通过。F16 实际检查点事务持锁时旧动作及今天前台写入均提交，释放后可靠入账并修正旧检查点；更新后的真实并发回归 19/19 通过，含两种 F22 脱离次序和 F15。

- 旧 Analysis 同步操作后总量、基准及快照运行时代码退役，真实 GraphQL 小时趋势通过新动作账本查询。新留存下界基于有效周检查点、未决来源及逐批清理；原历史表保留。13 个月后的日粒度压缩和完整五年存储预算仍待完成。发布覆盖证明在对应来源释放且后续代次存在后才分批清理。Search 的来源 revision 与远端请求代次独立，Cache 同一资源的合并失效一次远端请求并精确确认各待办。扩展回归首轮 277/278，剩余测试遗漏 Ticket 修复角色，补齐后定向通过，完整复跑 278/278（48.1s）。

- 超过 13 个月的完整 UTC 日新增粒度标识及部分索引，按目标锁与事务归并旧小时，迟到动作再次归并后，周检查点及日曲线返回同一净值。定向 10/10 通过，包含五年留存边界及晚到动作的重新确认与查询。新增 migration `20261220001500` 已应用隔离 test。

- `d34fca344` 在已按公平顺序选定的 25 个目标内部按互动维度合并，避免冷热与表情交错时把集合发布拆成逐目标事务。定向发布、真实 GraphQL、生命周期维度回归 9/9，Analysis 留存扩展后完整回归 279/279。原生 SQL 复跑 12/12，首次变更计数同前。
- F14 一小时实际停派发完整结束，13,203 个有效确认、无写错误、恢复前可靠来源一致。旧进程恢复期间加载了共享构建目录的新模块，与已加载旧 schema 不一致，600.334s 超时、13,204 个来源仍保留。该失败与停机原始结果均归档，随后以一致版本执行完整恢复。后续真实停机期间不重新编译 backend。

- 最新独立 dev 迁移 `20261220001000`～`20261220001500` 全部 up。F14 一致版本重新启动并恢复原 13,204 个来源和 67 个 Search 请求，50.996s 完全结清，Stats/Preview/Ticket 差异为 0、Article Analysis 7,924 个来源全部入账，30s 恢复预算失败。

- 最新正式混合 `315d836ef` 18/18 窗全部完成，85,200 次有效确认、零 GraphQL 读写错误与最终差异，最长排空 15.204s。341 条有效哨兵均无右删失，Stats/Preview 下界 p95/p99 分别为 2.024/2.647s 与 2.029/2.583s，改善但仍超目标，完整证据已归档。

- F09 的 Analysis 共享 effect 队列暂停 5.444s smoke 通过，16 个有效变化、恢复 10.847s、9 个 Analysis 来源全部入账、零最终差异，旧日动作积压下查询 partial/null，恢复时补入更早动作后查询 complete/2。一小时窗口已启动，期间不重新编译后台应用。

- F09 一小时共享 effect 队列真实暂停 3,600.470s，13,235 个有效变化、无错误；恢复前 7,942 项 Analysis 待办，恢复后 38.899s 全部结清。7,941 条负载 Article 来源全部入账，跨日夹具由 partial/null 转为 complete/2，最终读模型对账零差异。30s 恢复预算失败。

- F09 试验前后 1,639 个 BEAM 文件集合摘要一致。隔离 secondary Dev Hub 启动因本环境 Portless DNS/TLS 校验失败而阻断浏览器，未调整共享运行时。

- A7 回归补齐旧同步统计断言。Article 排序、独立 Comment 并发及 Ticket 来源反馈 39/39；四类 Article Comment 命令、表情、分页及 GraphQL mutation 完整复跑 425/425。更广的 CMS/Analysis/GraphQL 测试首轮遇到旧同步断言及 DocTree ReleaseEffects 全表 JSON 快照 30s statement timeout，已停止该轮，保留既有隔离数据并定向修正互动相关断言。

- Post/Blog/Changelog/Doc 点赞入口、GraphQL 点赞与收藏列表、账号的收藏夹和互动查询、Article 列表排序和 Ticket 来源反馈追加回归 105/105。四类 Comment 回归 425/425，现行 UI 私人确认即时、公开数后台发布的断言均已接入。
