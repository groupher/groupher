# D2 事务、锁与连接

## 实际边界

```mermaid
sequenceDiagram
 participant H as GraphQL/测试执行器
 participant R as Repo
 participant P as PostgreSQL
 H->>R: 身份及 FrontDesk / Gate 定位
 H->>R: Command / Receipt transaction
 R->>P: BEGIN、局部超时配置、Receipt 认领
 R->>P: Gate 条件 Fact INSERT/DELETE RETURNING
 R->>P: Receipt 确认
 R->>P: COMMIT（失败则 ROLLBACK）
 H->>R: 公共 Stats、私人当前状态
 H->>H: GraphQL 输出编码
```

实际 SQL 顺序与源码栈见[逐条账本](D2-sql-audit.md)。G0-sql 事务还承担同步投影、Analysis 和 Outbox；G1 实验删除这些工作，所以它并非可靠异步业务实现。Receipt 与 Fact 必须原子提交，不能把认领与确认拆成无恢复保护的独立提交。身份读取和结果组装无需持有 Fact 写事务；返回私人状态仍须读取当前 Fact，不能用旧命令 outcome 替代。

## 双连接阻塞证据

真实请求配合人工 holder 分别验证如下资源。人工 holder 的长事务仅用于证明等待关系，不能当作普通请求自然持锁时间。

| 资源 | 获取和释放 | 等待证据 | 必要性 |
| --- | --- | --- | --- |
| Receipt 唯一键/现有行 | 认领或重放检查至事务结束 | 相同 commandId 请求等待 holder，pg_blocking_pids 指向 holder | 保证同命令唯一与重放 |
| ArticleUpvote 唯一键 | 条件写入至提交 | 同用户同目标冲突等待 | 防止重复事实 |
| Article 外键父行 | Fact 写入的 FK 检查至提交 | 人工父行冲突阻塞真实请求 | 引用完整性；具体行锁获取时刻未知 |
| User 外键父行 | 同上 | 先触达用户活动字段后仍可验证 FK 冲突 | 引用完整性 |
| ArticleBinding | Gate 条件写入中的保护，至事务结束 | holder 冲突、事务 ID 等待 | 保持当前绑定准入语义 |
| PostReactionInfo | G0-sql 同步统计写入至提交 | 持有统计行时 G0-sql 阻塞，G1 候选可完成 | 同步投影路径需要，G1 实验不写此行 |

等待采样为 `Lock/transactionid`，它不是 PostgreSQL 行锁模式的直接读数。不能从最慢 SQL 推定被阻塞的 SQL，更不能把 SQL 执行耗时、锁等待、持锁、事务及连接占用混为一谈。精确自然持锁时间、单条锁等待分解记为 **null**；原始记录保留 holder 获取前后、观察到阻塞、请求释放、holder 完成时间，可构造人工持锁上下界。

证据位于 `.playwright/interaction-a0/diagnostics/d12-locks-g1-r3/locks.ndjson` 和 `d12-locks-g0sql-r1/locks.ndjson`，两组均 6/6 通过。G1 r1/r2 的错误测试假设及解码失败日志保留，不计为业务通过。

## 授权并发边界

现行 Post Gate 使用语句快照。请求已开始并等待 Binding 时，另一个事务隐藏绑定，原重叠请求仍可能按原语句快照成功；隐藏提交后新开始的请求必须拒绝，不能留下 Receipt。G0-sql 与 G1 候选均验证这一行为。它不保证锁获准时重新取得全新快照。通用 Gate 文档的父行保护描述不能替代此特定路径合同；本轮未修改 Gate。

## 连接占用和非 SQL 时间

正式负载 A/B/C/D 的外层 Repo.checkout 覆盖客户端连接构造、GraphQL 执行、提交后查询和序列化。A-query/E 取消此外层包裹，事务仍占用同一连接，其他查询按 Ecto 正常获取和释放。产品 HTTP 没有该测试外层包裹，故不能将窗口差异直接宣称为生产 HTTP 优化收益。

[请求时间线](D2-request-timeline.md)提供每请求的借用区间墙钟并集和逐连接累计量：480 请求中 69 个存在重叠，不能简单累加。非 SQL 占用是基于 Telemetry 时间区间的代理残差，包含调度、编码、传输与采样成本，不是纯 CPU。缺失 queue/decode/idle 不按零计算。pg_stat_statements 未安装，track_io_timing 关闭；本轮未改变数据库能力。
