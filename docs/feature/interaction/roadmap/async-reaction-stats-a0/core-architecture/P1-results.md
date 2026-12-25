# P1 结果

12/12 窗实际启动，冻结参数、SHA、每窗源码快照和 GraphQL 文档核对通过。逐请求重算见 [离线证据](evidence/p1-offline-closeout.json) 和 [逐窗对照](P1-comparison-tables.md)。旧 summary.json 保留。

## 消费者与正确性

| A 场景 | 有效变化含尾部 | 可靠事件 | Stats 发布增量 | Preview 发布增量 | 自动排空上界 |
|---|---:|---:|---:|---:|---|
| hotspot | 43594 | 43594 | 301 | 114 | 5.78–6.31s |
| distributed | 40670 | 40670 | 2079 | 2757 | 6.99–7.18s |

所有 A 窗 Fact、Receipt、事件身份、派发、精确 Bitmap、Count 和 Preview 对账通过。所有 S 窗前台及同步统计核对通过，后台六窗超过 60 秒观察期且仍有待办，完整业务验收失败。

计时上界由窗口 UTC 起点加 30 秒至首个 end_backlog 采样时间得到。执行器在收集尾部、落原始数据及读取 end_backlog 后才启动 background_drain_us，因此该阶段计时不能作为停写到排空的时间。持续最老待办年龄、Stats/Preview 每事件发布可见 p95/p99 均未验证。

两组使用完整 Plug GraphQL 路径，去除请求外层 checkout。A 联合消费者仅 Dispatcher、Stats、Preview，S 仍执行原生副作用；消费者覆盖不同，不能将性能倍率完全归因于单个锁，也不能外推生产容量或与历史基线混算。
