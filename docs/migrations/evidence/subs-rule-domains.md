# Subs 规则域与区间迁移排演

基线 `00685412db238579e2f312823a86861f671a4cb9`，分支 `dude/meh-08-domains`。[20261226011000](../../../backend/api/priv/repo/migrations/20261226011000_create_subs_rule_domains.exs)仅建立四张新表。现役主动关系仍由 CMS 维护。原关系不代表对选项、站内或邮件的许可。

## 结构与恢复

- `subs.rule_domains` 按稳定社区 ref 唯一。共享读取与排他变更使用同一行。社区模块代次及启用起点独立于本人区间。模块关闭时起点为空。
- `subs.subscriptions` 按本人和社区约束未取消关系唯一。条件引用关系 ID 与原社区 ref 的复合外键。关系和条件使用不循环的正 bigint 身份。终止保留原行，条件结束或暂停时清空当前有效起点。
- `subs.conditions` 当前只允许 `post_publication`，每个关系内未结束条件唯一。渠道表只允许 `inbox`，关闭后清空起点，重开增加代次。有效起点取模块、条件和渠道起点的最大值。
- 回滚先锁四张表，任一表非空或任一身份序列已分配即拒绝。已分配后的回滚不得重置身份。回退不级联删除其他对象。

## 独立测试库

Dev Hub secondary `62f789680f8f86b4`，专属库 `groupher_groupher_62f78968_62f789680f8f86b4_test`。迁移前最高版本 20261226010700。首次迁移、空表回滚、重迁成功。另在回滚后插入一条原社区主动关系作为夹具，重迁时复核关系 ID、用户 ID、社区 ID、社区 ref 和入库时间一致。旧关系数为 1，四张新表均为 0 行。写入测试域后回滚返回 P0001，原关系及测试域仍在。只清理该测试域，再次在空表回滚并重迁成功。

命令在 backend/api 内执行，限全新独占库及 11000 为末次迁移的情形。

```bash
MIX_ENV=test mix ecto.migrate --to 20261226011000
MIX_ENV=test mix ecto.rollback --step 1
MIX_ENV=test mix ecto.migrate --to 20261226011000
```
