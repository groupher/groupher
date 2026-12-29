# MCP Review 修复

基线：`8d4894542`。本次覆盖 P1-05、P1-06、P2-01；最终统一回归及提交身份由交付记录登记。

## 先红后绿

`mcp_review_regression_test.exs` 的三项原始回归在修改产品代码前均失败，主代理统一日志为 `.playwright/monitor-v3/review-all-red.log`：第二次读取新增工具导致 `Map.fetch!` 失败、已发布 Evidence 由6条变成7条、只有 MCP 基础读取权限的用户按 login 查询仍被允许。

一致读取测试随后强化为真实两连接：写入连接先创建截止前调用但不提交；旧实现进入第二次调用读取时释放写入事务，产生新工具只出现在分子的情况。修复后只有一次调用读取，先观察一个已提交调用，迟提交后新的完整计算观察两个。测试通过查询次数和分子不超过分母断言检查真实行为。

## 读取与快照

参数检测在同一条 PostgreSQL 语句中按工具、结果、失败阶段、字段和错误码聚合，工具分母由同一次结果集合求和。正常样本仍计入分母，参数错误仅取对应组；历史未恢复组继续独立补足。每次参数统计的调用表 SQL 从2条变为1条，历史 Finding 读取仍为1条。

普通参数、授权检测以及 ReleaseReview 复发聚合均保存所有匹配成员的 call_id，原始和复发 Evidence 查询在原授权、窗口、维度、留存约束上增加固定成员条件。因此迟提交不会改变已发布证据，留存删除只会减少可读取成员并沿用过期提示。`history:true` 是单独标明的补充历史浏览，不冒称检测快照。

该实现保存完整成员引用，有与匹配调用数量成比例的数组成本；没有将完整调用报文写入 Finding，也没有引入历史版本表。实际 SQL/规模复测结果以最终统一记录为准。

## 用户检索

MCP 的 Traces、详情、Overview、Feedback 和 Evidence 与 Logs/API 使用同一用户检索能力：社区 `logger.user.read`、平台 `logger.platform.user.read`。这两个已有 action 管理按用户查询的敏感检索能力；仍先验证本来源读取与原范围身份，不从用户检索权限推导 MCP 阅读权。未指定 login 时不额外索权。

回归包含只有 MCP 基础读取权限时拒绝指定 login，以及补充平台用户检索权限后的列表、Overview、Feedback 允许。原始 login 字段的已授权摘要展示沿用当前合同，本次不将筛选权限扩展为字段隐藏机制。

## 当前实测 SQL 与版本绑定

`.playwright/monitor-v3/review-green-core.log` 已实际采集到参数检测调用表 SQL 为1条（原2），参数复发为3条（原4），1/10/50个关闭分组均保持3条；对应测试继续使用精确次数断言，按实际减少量更新预算。没有把错误结果的次数当成性能通过：所有原始业务断言仍需最终整组绿色验证。

追加的同窗口、同 cutoff 成员变化 token 测试先在上述日志中失败，之后才将原证据 refs 和 recurrence_snapshot 加入 snapshot token。MCP Evidence cursor 也绑定排序后的固定成员集合，避免同窗口重新发布替换成员后继续消费旧游标。没有增加旧 token 兼容路径。

### 公共投影消费者回归

整合回归发现列表和 Summary 原先刻意排除证据私有字段，新增 token 绑定后必须同步其生产者。新增列表/详情 token 一致、仅成员修订废弃旧列表游标、DTO 不包含任何私有证据字段的回归；产品投影修改前，`review-token-projection-red.log` 中该文件5项均因缺失真实引用失败。

修复让列表和 Summary 在计算 token 前读取真实 refs 与复发快照，输出前明确删除；集合版本也纳入这两个字段。未采用空引用 fallback，未把完整 API detected_record 元数据载入列表。Summary 查询次数保持原预算；引用数组的传输成本随成员数量增长，属于该方案需继续监测的真实成本。

## 整合验证结果

主代理统一 Monitor 领域整合已达到139/139通过。初轮`.playwright/monitor-v3/review-monitor-integrated.log`实测发现 retained_recurrence 的 Calls SQL 也从3条减少为2条，精确预算已同步减少，业务断言未放宽。真实两连接、固定证据成员、同窗口 token、list/detail/Summary一致、平台权限回归均通过；Summary保留4条SQL，实测1142微秒。最终全后端与浏览器验证在统一交付记录汇总。

另外补齐社区用户权限矩阵，使用实际非lord CommunityAdmin记录：A普通MCP读取者无login可读、有login的列表/详情/Overview/Feedback及Evidence拒绝；授予现有`logger.read`和`logger.user.read`并重新加载Scope后四个记录入口允许；用A的Scope访问B或B真实Scope读取A记录仍拒绝。该新增专项结果由主代理最后一轮聚焦日志登记。
