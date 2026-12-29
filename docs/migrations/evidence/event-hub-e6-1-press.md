# E6.1 Press 配置与定向交接

基线 fd00618da2c93d936b460432ccd20f8371445ead。独立工作树 b496，MIX_ENV=test，执行数据库操作前核对 Repo.config 指向 groupher_groupher_cb917718_cb917718ca377113_test，127.0.0.1:5432。沿用原 CMS Outbox、CMSOutboxPress、press 队列及现有恢复表，无新增 DDL。仅用本地测试替身，不调用真实服务。

## 两条现役生产者

[配置命令](../../../backend/api/lib/groupher_server/cms/press/commands/update_config.ex)在配置、活动、Receipt 事务内登记 press.config_invalidation，业务键为社区 ID 和 operation_ref。原 present 以 command_id 补登记，实测同一操作产生两条意图。现只在 change 登记，首次与重放均只读回配置。重复请求不修复已删除的意图，丢失唤醒由原补扫恢复。

[文章派生](../../../backend/api/lib/groupher_server/cms/articles/effects/outbox.ex)仍按父事件 ID 登记 press.cache_invalidation，独立处理原文章范围及兄弟失败。配置和文章按事件类型分派，缺失配置冻结字段拒绝执行，不转到文章路径。配置目标冻结原 slug、端点与服务资源摘要。未设置 PRESS_INTERNAL_URL 时配置正常保存，明确写 target=disabled，后续服务启用也不补发。目标变更或受理结果不明时冻结原尝试，保留锁引用和失败代次，拒绝普通人工重投。认证未成功的已知失败仍延续原重试策略。

## 交接候选

[领域入口](../../../backend/api/lib/groupher_server/cms/press/effects.ex)的 handoff_invalidation 与 verify_invalidation 复用配置合同。候选缺端点即拒绝，不建立禁用意图。实际 Press 配置命令仍走原事务生产路径，未装配 EventHub 来源或切换文章派生。交接与复核在调用方事务中完成，核对原目标及任务。提交前终止进程，另一连接读取无意图和唤醒；提交后终止，保留原行及一条任务。模拟丢失唤醒并使等待超过宽限后，现役补扫只重建一次。发生 503 或领取超时后冻结，旧尝试不重发。缺字段及区域变化不发送。无外部幂等期限、接收水位、对账和长期清理证明，生产接管暂缓。

## 回归及 SQL

从 backend/api 执行：

```sh
MIX_ENV=test mix test ./test/groupher_server/cms/press/invalidation_test.exs ./test/groupher_server/cms/press_test.exs ./test/groupher_server/cms/outbox_schedule_check_test.exs ./test/groupher_server/cms/articles/fanout_registration_test.exs --seed 529020
```

首次无端点用例缺 Feed 线程，补齐后聚焦复测及原种子合跑通过，47 项，12.2 秒。独立 SQL 窗口种子 814681，均 collected，未归属为 0。业务 SQL 不计事务控制，首次含准备开销，任务窗口含本地 HTTP 替身。

| 窗口           | 业务 SQL |    μs |
| -------------- | -------: | ----: |
| 配置首写       |       19 | 24540 |
| 命令重放       |        7 |  4092 |
| 定向登记及复核 |        8 | 18127 |
| 补缺唤醒       |        5 |  6460 |
| 再次补扫       |        1 |  1934 |
| 任务执行       |        4 | 77959 |

静态报告 29 条路由、49 条路径，缺失、未知、重复为零。Accounts.Fans.Effects 的 Jobs.account_event 新增一次调用仍待 07 对账。此前 E0.B 记录为历史基线。
