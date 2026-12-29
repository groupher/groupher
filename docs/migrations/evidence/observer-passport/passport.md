# B1 · Passport 独立和全局权限迁移验收

2026-12-14。本地 PostgreSQL 14.23。源码基准为 `46a15b47c`，含 MCP 专项 `39e7c00b2` 的整合及当前 Passport 拆分补丁。[执行计划](../../observer-passport-execution.md) · [A5 基线](../../observer-passport-baseline.md#a5--功能和-sql)

## 含权限数据的迁移和恢复

以项目 B2 空库重放的结果为来源，克隆到独立的本地数据库。迁移前共有 859 条迁移，末版为 `20261214000100`。通过 Ecto 为两个不同账号写入两条 `cms.global_passports` 样本，一条是 revision 2 的 root，一条是 revision 4 且显式授予 `community.application.review` 的普通账号。

Ecto 迁移 `20261214000200` 创建 `passport` schema，通过 `ALTER TABLE cms.global_passports SET SCHEMA passport` 移动已有表。DDL 在同一事务内执行。升级后共 860 条迁移；回滚恢复原 schema，再次升级取得相同目标。表、主键索引、用户唯一索引、主键约束、revision check 和指向 `accounts.users` 的用户外键 OID 与定义一致。用户外键保留 `ON DELETE RESTRICT`。

升级、回滚和再次升级均保留两条权限记录、一个 root 和一个显式 grant。全行指纹始终为 `968f8be4805e174dbc2b3c0a333d6fbc`。将迁移前的 PostgreSQL 逻辑备份恢复到另一个一次性库后，权限行指纹与 859 条迁移的版本记录相同。

再次升级后用当前 Passport Facade 加载两条迁移前写入的权限记录。两个账号均获准 `community.application.review`，仅 root 获准另外的 `review.platform.read`。

## 权限 SQL 与 A5 对照

在独立空库完整重放至 `20261214000600`（共 864 条迁移），使用一社区、一篇 Post、一条诊断事件和 owner/root、outsider 两个账号。复用 A5 的权限和 Scope 动作，对每条路径连续取五次同进程 Ecto telemetry。每组数值按 owner/root、outsider 顺序排列，耗时为中位数，单位毫秒。

| 权限路径                                 | A5 → B1 SQL/请求 |        数据库耗时 A5 → B1 |          入口耗时 A5 → B1 |
| ---------------------------------------- | ---------------: | ------------------------: | ------------------------: |
| Global Scope 与单 action                 |        1/1 → 1/1 | 0.157/0.135 → 0.129/0.076 | 0.250/0.168 → 0.185/0.111 |
| Community Scope 与单 action              |        2/2 → 2/2 | 0.347/0.191 → 0.203/0.146 | 0.439/0.275 → 0.295/0.204 |
| Article Scope 与单 action                |        2/2 → 2/2 | 0.359/0.265 → 0.243/0.189 | 0.435/0.342 → 0.327/0.244 |
| 联合加载三层 Scope 并连续判定三个 action |        1/1 → 1/1 | 1.121/0.150 → 0.282/0.181 | 1.202/0.245 → 0.362/0.253 |

Global 读取 `passport.global_passports`，Context 单独加载时再查一条当前资源的成员事实。联合查询从 users 一次联结 `passport.global_passports`、`cms.communities_admins` 与 `cms.article_co_authors`，随后三个 action 的判定无 SQL。两边均正确允许 owner/root、拒绝 outsider。对照用来验证 SQL 形状和结果，少量连续样本无法判定请求总体提速。

另以相同账号、数据和时间窗，各取五次以下路径。下表的 Community Activity 统计是 `Activity.community_log_stats` 的领域入口，传入已定位社区，显式 Scope 在计时前由 CMS 加载并绑定当前操作者。另有 GraphQL 测试验证已加载的 Scope 确实下传。

| 入口                                           | SQL/请求 | 数据库耗时 | 入口耗时 |
| ---------------------------------------------- | -------: | ---------: | -------: |
| 社区活动统计自行加载 Scope                     |        3 |      0.813 |    1.607 |
| 社区活动统计传入已授权 Scope                   |        1 |      0.596 |    1.242 |
| 带显式社区绑定的 Gate 文章编辑准入，owner/root |       23 |      2.469 |    3.142 |
| 同一文章和社区的 Gate 编辑准入，outsider       |       23 |      2.065 |    2.757 |
| 已加载 Scope 的受限凭据准入                    |        0 |          0 |   <0.001 |

社区活动统计的两种入口返回相同结果。传入 Scope 后只执行活动统计查询，去除了 Global 和社区管理员两条读取。Gate 总计包含定位、锁、文章与社区生命周期、review 状态、用户读取及事务控制；三层权限仍只需一条联合查询。受限凭据的已绑定账号与 Grant 准入成功，空 Grant、其他凭据的 Grant、凭据用户与当前操作者不一致均被拒绝；四种路径均复用已加载 Scope 且未发出 SQL。

作用域探针与两个 Activity 回归共 3 项全部通过，ExUnit 用时 1.9 秒。该结果验证 B1 所影响入口与本地样本，生产延迟与并发负载需使用实际部署采样。
