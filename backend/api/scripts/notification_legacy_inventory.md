# #770 通知旧任务停领对账

适用基线为组合树 `3a69b35f46545f25a6742d67fbe3073aaac06f5c`。与互动待办的 `interaction_notification_drain.sql` 分开留证。这里补齐 04 现有隔离合同的逐项清单，覆盖旧关注、提及和原评论通知。演练限本人独立测试库。

## 运行

1. 从独立归属清单核对精确数据库名、127.0.0.1 和 5432。用已知的本机授权连接。校验和留档候选源码 SHA、实际作用域、取样时间，确认日志目录只供该轮使用。
2. 从 API 根目录执行下列命令，先以独立清单中的库名替换 `owned_db`。设置 `expected_db` 为清单值。环境里若有 libpq 连接覆盖，执行前移除。
3. 停止新增输入后，对同一库、同一候选分别记录停领前后的清单。SQL 在一次只读可重复读事务内输出事件和任务 ID、类别、状态、处置标签及同组数量，不输出身份、载荷或凭据。

```bash
psql -X -w -U postgres -h 127.0.0.1 -p 5432 -d "$owned_db" \
  -v expected_db="$owned_db" -f scripts/notification_legacy_inventory.sql
python3 scripts/notification_legacy_inventory_fixture.py "$owned_db"
```

## 判定

- `legacy_account_unverified` 是旧 AccountEvent。双方账号及动作不能证明原关系发生。即使 Job 显示完成也只记录 Job 结果。不得从当前关注关系重建旧发生。
- `legacy_mention_unverified` 包括 `mention.notify` 和引用这类载荷的 CMSMentionNotifier。取消表示 Worker 隔离该旧载荷，原 Outbox 状态仍须留档。破损引用列为 `mention_job_unresolved`，不得按当前评论补发。
- `comment_original_ref` 是 `comment.inbox_delivery` 中引用、操作、来源版本、类型和传输归属结构一致的候选。执行前仍由领域验证原证与当前授权。它与旧提及共用 Worker，不能按 Worker 名把当前任务一并取消。没有匹配原证的当前载荷列为 `comment_unverified`。
- Oban 唤醒、CMS Outbox、EventHub 原事件和领取是不同层。同一发生可以出现在多层，分层计数。只靠 Oban 清零、Job 完成或源事件完成，无法证明业务交付已排空。
- `in_flight`、`in_flight_unknown_lease`、`expired_not_drained`、`failed_waiting`、`failed_terminal`、`backoff` 均保留。有效租约须等持有者终局，过期租约仍需走原恢复合同。失败和无证记录保留独立处置清单，不写成已投递。收到总控授权前，不动现有队列配置或任务行。最终签收还要核对统一通知、未读和旧表写入差异。

夹具以 CTE 覆盖只读关系，在同一个测试库连接内运行实际分类查询。它不创建表，不写入或清理任务，也不启动应用。真实 Worker 的原合同另由本版 `follow_default_test.exs` 与 `mentions_notification_cutover_test.exs` 验证。
