# P0 对照计划

## 版本与实验资源

| 组别 | checkout | HEAD | 专属 test 库 |
|---|---|---|---|
| S | interaction-a0-g0-cost/groupher | b5735d3480f34c03f8edbb059f00a01a2c96c2e1 | groupher_groupher_5a6fd8e4_5a6fd8e49b266d17_test |
| A | interaction-async-a0/groupher | 27025a9753034cdaa73a4b31097c2248b8844998 | groupher_groupher_d6af7f10_d6af7f107ce11860_test |

两个 checkout 已有独立 Mix 依赖和构建目录。Dev Hub test target 的数据库名与此前登记一致，PostgreSQL 本地 5432 可达。数据库重建仅使用各 checkout 的公开 Dev Hub test 入口。

S 使用正式同步命令与原 Dispatcher、Interaction、MemberPreview。A 使用隔离实验 GraphQL schema、正式 Gate/Receipt、权威 Fact、原可靠事件、真实 Dispatcher、Stats 和 Preview Oban Worker。A 本轮未联合接入 Analysis、Notification、Achievement、Ticket、Search、Cache 等消费者。

真实 HTTP 需要独立受管理服务；已有 runner 使用 Plug 完整认证和 GraphQL Execute，沿用该入口以避免切换共享运行环境。

## 正式矩阵

| 场景 | 目标 | 并发 | 轮 | 每组窗口 |
|---|---:|---:|---:|---:|
| 热点 | 1 | 24 | 3 | 3 |
| 分散 | 64 | 24 | 3 | 3 |

总计十二个窗口，按 S/A、A/S 交错。每窗 32000 intents、64 预热、30 秒输入，前台池 20、后台池 2、Notifier 1。每个目标按独立用户轮换加撤，预置撤赞 Fact 由真实 GraphQL 操作建立，正式计时前结清已有后台任务。后台自动排空要求 10 秒，观察上限 60 秒。

## 判定

- 热点三轮吞吐中位数 A/S ≥ 1.20，逐窗配对吞吐 ≥ 1.10、p95 ≤ 0.85、p99 ≤ 1.00。
- 分散逐轮吞吐 ≥ 0.95、p95 ≤ 1.10；报告 p99。
- 正常拒绝、错误、超时、供给耗尽、未解释命令结果均为 0。
- A 每个有效变化对应唯一事件，最终成员精确一致，Count = Bitmap 基数，Preview 成员和顺序正确，前台统计共享写入与 Analysis 写入为 0。
- 后台停止输入自动追平 ≤ 10 秒，正常最老待办年龄 ≤ 5 秒，Stats 发布 p95/p99 ≤ 1/2 秒、Preview ≤ 1.5/3 秒。不能精确测量的延迟标为缺测。
- 正常性能负面窗口保留并继续；实际合同、隔离、数据完整性或执行器失效时停止。最多启动十二个正式窗口。

原预算 evidence/decision-budget-v1.json SHA256 为 efdb29345b56cb80872ea8437e8e1df5c13e97da79e47d52ee4d66000e88f1c7。

P0 必须通过后方可启动 P1。
