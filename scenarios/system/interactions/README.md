# BS3 Post 互动验收

复用 `post.upvote` 与 `post.undo-upvote`，共享执行键 `post.upvote.roundtrip`。离线合同测试 `bun test scenarios/system/interactions/post-upvote.test.ts` 只证明断言与命令编排。

Seed 发布一篇 Post，独立读者按稳定 ID 在 PagedPosts 中定位社区内编号。游客必须取得 4301 且事实不变。会员提交和重放同一 commandId，撤销另用新 ID。Mutation 核对即时私有状态，公开统计及已发布修订由 ArticleStats 与 ArticleInteractionStates 交叉回读。

## GitHub 托管验收

1. `Full-stack scenarios` 的非 SSR、非 Load job 在受管服务就绪、BS2 自验回收后显式执行两条业务记录。沿用 GitHub hosted 身份、候选 SHA 和专属 loopback 数据库准入；数据库探针也独立核对实际库标记。
2. 点赞和撤销各自追平后，只读核对事件、消费者待办、投影代次和通知收件人。检查新旧订阅关系、社区人数、会员资料及仅作者收到点赞提醒；Seed 首次发布给管理员的提醒按 Outbox 事件、冻结收件人和送达键独立归因。逐事件消费者和本地统计、预览未排空时，禁止项不能通过。Search 与 Cache 核对去向登记；外部索引及 CDN 交付、其他 B2 互动和主动订阅链路不在此执行键的验收范围。
3. 在 `bs3-post-evidence-*` 查阅 `plan.json`、System 分片和 `summary.json`。汇总要求登记的步骤全部通过且 `cleanup: cleaned`。原生 SQL 用例另走专属 test 库。

本机 secondary 仍需域名授权。该 System 执行键使用托管 job；本机可运行离线合同测试。丢响应故障注入和 E5 恢复另行验收。

## B3 与 E5 交接

- 07 的 E5 是 Accounts 关注链，使用正式浏览器会话、同源 GraphQL 和 Cookie、Origin、CSRF。按同一消息事务对照首次关注、重复拒绝、取消、重建和旧撤销迟到。请求 UUID 只追踪输入，原 operation_ref 和关系实例取权威提交证据。必须取得事件、真实分区、follow_notice 工作、领取代次、交接与终局、通知成员、阅读及未读、成就与资料，以及收件人和其他身份回读。真实停流、恢复、排空及管理员会话与权限复核单独验收。隔离适配与人工触发不签署正式接管。
- 11 的 B3 需要固定两侧 SHA、迁移、BEAM、同一选集和观测层、输入清单、角色映射、实际提交顺序、队列配置、交付范围、同一存储事务及每源终局。原生采集器提供 `environment.json`、`requests.ndjson`、`reconciliation.json`。缺失、重复、未结、未排空、错身份或修订不一致时拒绝比较。Post 互动属于 E7 对照，不能代替 E5 关注证据。此处无压测或生产签收。
