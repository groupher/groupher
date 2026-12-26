# BS3 Post 互动准备

复用 `post.upvote` 与 `post.undo-upvote`，共享执行键 `post.upvote.roundtrip`。离线合同测试 `bun test scenarios/system/interactions/post-upvote.test.ts` 只证明断言与命令编排。

Seed 发布一篇 Post，独立读者按稳定 ID 在 PagedPosts 中定位社区内编号。游客必须取得 4301 且事实不变。会员提交和重放同一 commandId，撤销另用新 ID。Mutation 核对即时私有状态，公开统计及已发布修订由 ArticleStats 与 ArticleInteractionStates 交叉回读。原生事务、Receipt、事件防重由 `backend/api/test/performance/posts/votes_test.exs` 验证。当前没有丢响应故障注入或排空后隐式订阅证明，未签收 B2 禁止项。

## 独立验收

1. 按 [BS2 本地受管准入](../../README.md#bs2-本地受管执行) 核对本 checkout 的 full Hub、规范 Community HTTPS、专属 dev 库迁移及服务归属。GitHub BS2 夹具已验收运行设施，但没有运行此真实业务用例。
2. 用 `pnpm scenario:run post.upvote post.undo-upvote --check system --list` 确认只选中一个执行键。入口就绪后，去掉 `--list`，指定新目录 `--output .playwright/scenarios/post-upvote-<本轮>` 执行。
3. 用 `pnpm scenario:summary --system --plan <目录>/plan.json --artifacts <目录> --output <目录>/summary.json` 核对两条业务记录的发布与定位、游客拒写、独立读回、重放和 `cleanup: cleaned`。原生 SQL 用例另走专属 test 库。

2698 本轮准入阻塞：secondary 未运行，规范域名未解析，专属 dev/test 库各有 9 条待应用迁移。由环境所有者完成域名配置和目标库迁移后，才能启动真实验收。B2 排空后的无关系、人数或资料增量及无订阅外发，需要提供同一 run 的权威关系与交付证据；不能以点赞计数归零推定。E5 恢复另按下述证据验收。

## B3 与 E5 交接

- 07 的 E5 是 Accounts 关注链，使用正式浏览器会话、同源 GraphQL 和 Cookie、Origin、CSRF。按同一消息事务对照首次关注、重复拒绝、取消、重建和旧撤销迟到。请求 UUID 只追踪输入，原 operation_ref 和关系实例取权威提交证据。必须取得事件、真实分区、follow_notice 工作、领取代次、交接与终局、通知成员、阅读及未读、成就与资料，以及收件人和其他身份回读。真实停流、恢复、排空及管理员会话与权限复核单独验收。隔离适配与人工触发不签署正式接管。
- 11 的 B3 需要固定两侧 SHA、迁移、BEAM、同一选集和观测层、输入清单、角色映射、实际提交顺序、队列配置、交付范围、同一存储事务及每源终局。原生采集器提供 `environment.json`、`requests.ndjson`、`reconciliation.json`。缺失、重复、未结、未排空、错身份或修订不一致时拒绝比较。Post 互动属于 E7 对照，不能代替 E5 关注证据。此处无压测或生产签收。
