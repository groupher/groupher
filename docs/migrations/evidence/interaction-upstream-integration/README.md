# Interaction 与 Monitor V3 迁移集成

> 状态：current

上游 `5996cf69d` 已占用 `20261220000100`（Monitor scheduler cursor）。Interaction 在实验分支曾以相同版本创建可靠来源、Todo、统计及消费代次。正式分支保留上游 migration 原文件，将 Interaction 前置 migration 移至 `20261220000101`，位于下一项 `20261220000200` Analysis 之前；DDL 内容保持一致。

## 迁移目标与旧实验库处置

- 新空库和仅应用上游的数据库走普通 Ecto migration，无须修改账本。版本 `20261220000100` 对应 Monitor，`20261220000101` 对应 Interaction。
- 已应用旧 Interaction 版本且未执行 Monitor V3 的实验库，其 `20261220000100` 是 Interaction DDL。先停该隔离库的所有写入、备份并复制到独立目标。在副本确认旧 schema、`cms.interaction_events` 等完整表及后续版本存在、Monitor scheduler 列尚未创建、`20261220000101` 尚无记录。仅此条件下，在独占事务将旧账本一行 `20261220000100` 改为 `20261220000101`，保留 `inserted_at`，再走正常 Ecto 迁移补齐 Monitor。迁移完成后比较 Interaction 来源/Todo 行数与身份指纹、Monitor scheduler 列、两个版本及再迁移无待执行项。
- 上游数据库已具有 `monitor.detector_states.scheduler_until`，即使没有 Interaction 表，亦不得调整其上游账本。如果出现两份结构均存在、部分结构、或两份账本身份不明，先在副本核对实际 DDL 与数据归属，不能仅凭版本号推定。

既有实验原库保留原记录和数据，本次演练使用副本；正式生产迁移需独立批准。旧 A0 版本冻结报告中的历史 migration 编号保留原语义。

## 本轮隔离演练实测

集成前功能分支 `dfbbb67e6`，上游 `5996cf69d`，合并提交 `94401c13b`。原 Interaction migration 与重编号文件 SHA-256 均为 `105c432e572fce4d189a2091c3e475c0622d424d283b8a7e17ab3d859aab326e`。所有正式 migration 文件中的时间戳唯一。

| 路径                     | 开始                                                                                    | 结束                                                                                  | 结果                                                                                 |
| ------------------------ | --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| 原 A0 受保护库的完整副本 | 907 个版本，旧 `00100`，`observer.detector_states`                                      | 916 个版本，`00100` 和 `00101` 均登记，`monitor.detector_states.scheduler_until` 存在 | 旧 Interaction 账本仅在副本重定位；正常迁移补齐九个 Monitor 版本，再次迁移无待执行项 |
| 上游 dev 版本路径        | 正常迁移至 `20261220000100`，890 个版本，cursor 已存在，Interaction 表及 `00101` 不存在 | 908 个版本，cursor、Interaction 来源/Todo 均存在                                      | 正常升级并再次迁移，181 项 Ticket/Interaction/Monitor 定向测试全通过                 |
| 全新隔离库               | 空数据库                                                                                | 908 个版本，用户/文章/互动来源均零，cursor 已存在                                     | 一次完整迁移及重复迁移成功                                                           |

副本在 PostgreSQL 模板复制后补写原 worktree 的已验证 ownership comment，保留原项目数据库归属检查。此前第一次连接因模板复制未携带数据库级 comment 被 guard 拒绝，未绕过 guard。副本中旧账本在事务内变更，原库的版本与数据保持原状。

旧 A0 原库和迁移副本的 Interaction 集合对比：来源 584 条、按 ID 排序的 MD5 `969751a1c0ac446e863f09d960251f5e`；Todo 2,490 条、按 ID 排序的 MD5 `eea2313e4f92f186114e0309e31e9aac`；正式反应统计 375 条。原库在演练结束后仍为 907 个版本，原 `observer` schema 与上述身份指纹一致。实验库中历史额外八个版本未移除；正式新库以当前 908 个文件版本为准。

上游基准备份、旧 A0 原库、升级副本及新库回归数据均为同一 worktree 的隔离数据库，保留以便独立复核。原正式 A8 的 300 秒负载及 F09/F14 证据保持原 SHA 和判定，本次不重新压测。

## 合并后验收

- Ticket 反馈 worker 保留唯一任务约束、动态 Repo 委派及失败标记重试，`FeedbackDelivery` 接入 `Monitor.record_log`。新增实际异常时 Monitor 失败日志持久化断言，保留 changeset 拒绝及终态记录失败后 snooze 断言。定向后端 181/181，56.7s。
- 合并后新空库广泛回归 3,691/3,692，19 跳过、82 排除，641.7s，唯一失败为 MCP OAuth E2E 子进程调用 `bun` 时本机 PATH 未包含其安装目录（`:enoent`）。新增隔离空库使用固定 Bun 1.5.0 和正确 PATH 聚焦复验同一测试，1/1 通过、9.9s。无业务代码更改；保留广泛回归失败及聚焦结果，并由远端完整分片 CI 再验证。
- 前端 Core Query 与 Community cache headers 定向 37 文件、242/242 通过。GraphQL 静态合同、生成物合同、Community 15 路由合同均通过。Scenario Registry 与 62 项场景工具测试全部通过，N+1 和 Monitor 的选择测试均保留。
- 依赖锁文件供给链校验通过，首次 postinstall 只因 shell 路径缺少 Bun 未能执行；以现有 Bun 1.5.0 配置 PATH 后，冻结锁文件离线安装及 GraphQL 代码生成成功，生成物无未登记差异。
- 次级 Dev Hub `doctor` 归属核对通过，`groupher-groupher-d6af7f10.localhost` 仍缺系统 hosts/解析，非交互 `sudo` 返回 1；未修改系统网络、共享运行时或其他 checkout。真实浏览器快速加撤与切号仍缺验收证据。
- [原生 SQL 脱敏证据](native-sql.json)：互动 12/12、后台 3/3（7 条样本）、N+1 与同场景既有用例 9/9（17 条样本）已通过。第一次互动运行因报告生成期间文档内容变化导致工作区摘要校验拒绝，冻结内容后复测 12/12，完整性验证通过。
- GraphQL N+1 五组从 1 到 20 个资源的 SQL：Post 9→9、Doc 9→9、Comment 44→44、Article 私人互动 16→16、Comment 私人状态 24→24。Comment 的 `growth-review` 指纹形态变化与 `repeated` 固定重复均继续 report-only，报告 `blocking=false`、`errors=[]`。未新增 P1、严格门槛或主动 SQL 优化。

## 最终命名门禁修正

合并后实际 `mix lint.db_columns` 发现 `ConsumerRetry.work_kind` 与 `cms.interaction_retries.work_kind` 不符合数据库分类列命名约定。提交 `090c0ccb4` 新增 `20261221000200`，使用 Ecto rename 将列重命名为 `work_type`、将唯一索引名称一并收口，更新唯一重投身份的 schema、写入与断言。既有 `20261220000800` 的历史 migration 保持原文件。

隔离测试目标实测正向、回滚及再次正向迁移成功；新的列名检查与 warnings-as-errors 编译通过，11/11 恢复安全用例通过。最终空库完整迁移至 909 个版本，Monitor cursor 与重投 `work_type` 均存在，再次迁移无待执行项，用户、文章和互动来源初始均为零。最终正式候选为 `090c0ccb48f586a6491d95d1e2217f8f55a8f307`。此修正是数据库命名及 CI 交付要求，未调整互动吞吐、重投代次或消费预算。

N+1 测试的 alias 与两个跨行 inline block 由 `e5c4ce9a4` 按现行 Elixir 规则整理，行为与样本合同保持一致。

最终候选在 909 版本全新空库完整后端回归 3,692/3,692 通过、0 失败、19 跳过、82 排除，682.2s，seed 42504，固定 Bun 路径与隔离测试池 10。原全量的环境失败有单独复验，均保留证据。最终 `mix lint.style`、`mix lint.db_columns`、`mix compile --warnings-as-errors` 通过；Scenario 和 GraphQL 合同与前端 242 项验证仍适用于该候选。最终候选五组 N+1 与既有业务 SQL case 复测 9/9、17 条采样，五组 SQL 计数及分类与上次相同，`blocking=false`，`errors=[]`，见同一 [脱敏证据](native-sql.json)。

恢复原 A0 数据的已迁移副本至本 worktree 的注册 `_test` 名称后，追加 `20261221000200` 成功，再迁移无待执行项。最终副本含 917 个版本（历史额外八个版本保留）、584 条来源、2,490 条 Todo、12 条重投记录。重投身份和代次的 MD5 在列重命名前后均为 `20bca2f2824ffd419798ab3fd95d886f`；来源、Todo 指纹亦一致。原 A0 数据库封存为 `groupher_integration_a0_original_d6af7f10`，保持 907 个版本与原 `work_kind`/`observer` schema，未重写其迁移账本。注册测试库现在指向已验证且保留原数据的升级副本；空库完整回归、原生 SQL 和上游基准仍有独立档案。原隔离 dev 数据库及共享运行时均未变更。

历史冻结证据中两处文件的原始补丁空白和 EOF 空白保留，正式活动改动及本次集成补丁的 diff 检查通过。A8 持续 300 秒预算未通过项及真实设备、真实远端、完整账号注销缺口继续见[重构收尾报告](../../../feature/interaction/roadmap/interaction-closeout-report.md)，本轮不改变其判定。

## PR #660 首轮 CI 与评审修正

首次 PR head `9fbc11fd6` 的 8 个后端测试分片均通过，验证任务因以 `origin/dev` 为基准时发现 20 处新增 raw SQL 调用而失败。本地早先的默认基准检查未覆盖整个 PR。修正将业务查询改为 Ecto 集合查询，沿用已有 advisory lock helper；测试 trigger 使用隔离事务内的 Ecto migration 执行，诊断使用实际领取查询的 Ecto EXPLAIN 和 catalog 查询。未改 raw SQL 门禁或性能预算。相关事务、发布、失败拆批与恢复测试 76/76，两个观测 SQL 小夹具 2/2。后者未执行原百万级公平性测试或 A8 持续负载。

首轮 GraphQL 合同中的 PagedComments 89 边界得分 37,114。公共 Comment 选择去除调用方未使用的 `updatedAt`、作者 `shortbio`，保留独立反应版本以及私人作者字段。按原 36,000 预算，offset/cursor 89 均得分 35,690 并接受，90 均得分 36,091 并拒绝。完整复杂度复测普通入口 487 成功、10 预期拒绝、0 失败，API/MCP 合同通过。

首轮原生 SQL 场景的 Post 收藏与表情测试仍按同步公开计数断言，已修正为检查即时私人事实、旧公开快照、真实派发与发布后的公开读回。原场景 `post.collect` 四个 case 与 `post.emotion` first 共 5/5 通过，采样仍只覆盖原 GraphQL 请求。原生 SQL 和 N+1 的远端同基准报告仍由 Scenario CI 产生。

首轮 Icons CI 中 `landing-home` 超出原字节预算。实际生产构建图确认共享运行时通过 GraphQL authoring 加载完整生成文档 registry，包括与 Landing 无关的 Interaction 新增操作。将该构建图中实际加载的 ArticleStats、Community、PressConfig、WallpaperEditor、SubmitReport 引用改为同一生成文档的直接导入。最终本地 Landing client、SSR 及 widget 构建图均无 `generated/gql.ts` 模块；正式字节对比由原远端门禁判定，无预算或操作内容变更。

评审发现 Comment 重叠 viewer 批次的展示与 toggle 取值不一致、表情回执缺文章作者点赞标记、成功消费不清除连续失败预算。前端统一最新账户观察及回执取值，补全表情操作的 `CommentMetaFields`；后端 generic progress 与 Preview 集合确认均重置连续尝试和失败原因，保留失败代次。Core Query 238/238、Wallpaper/AlertWall 13/13、GraphQL 静态及生成合同均通过。后端评审定向 19/20，唯一通知 SQL 次数断言在初次聚焦库为 4（期望 2），新空库专门重现同一测试 1/1 通过；最终完整回归由新空库与远端 CI 核对。此处保留首轮失败与聚焦复验，避免把未完成的后续 CI 当作通过。
