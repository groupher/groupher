# MG1 事务与双向查询验收

> 基线 c5d118da7db3adce83856b39547238220a3b127d。见[模块用法](../../feature/article/mentions-workflow.md)、[存储与选版投影](mentions-mg1-storage.md)和[实施计划](../mentions.md)。

## 独立验收

在独立测试库运行以下命令。28 项通过，1 项需 TEST_REF_ISOLATED=1 的 Seed 夹具跳过。现役命令尚未自动登记实例，测试在夹具中显式登记。业务接口遇到缺证拒绝，读取不补建。

```sh
MIX_ENV=test mix test test/groupher_server/cms/mentions_{mg1,comment_write,mg1_projection,mg1_storage}_test.exs test/groupher_server/cms/articles/binding_instances_test.exs --seed 4
```

真实选版与评论写入返回体进入原事务。对照重复引用、移位、删除再加、反序编辑、旧选版拒绝、无引用、永久清理和回滚。发生用替身验证同范围重放、共享与绑定互斥、原实例撤销和迟到拒绝。X→Y→X 物理行不变，三次逻辑身份独立，反查只返回当前社区定位。软隐藏保留关系，恢复后重新裁剪。游标跨焦点或方向复用被拒绝。

## 发布替换实验

在 fedeb6bd9 与 50e6ea6d7 的隔离副本试验接线。创建时紧随物理绑定插入登记实例，发布只核验，选定后预载同一 Snapshot 的正文。用 MG1 替换旧捕获，保留审核和资产入口。实验后恢复原代码。首次编号补登记会与原实例冲突，已撤掉。

组合发布重复引用只写一边，事务内反查立即可见。外层回滚同时撤销公开头和关系。草稿、首发、重放、编辑和历史选版沿用同一连续绑定。编辑移除引用后反查为空，重新发布历史版生成新关系。未启用 MG3。

Repo telemetry 统计当前进程 query 事件，timer.tc 计时。组合发布 146～148 条、27.15～33.923 ms，草稿首发 112 条、22.486 ms，编辑 90 条、12.611 ms，反查 23 条、5.718 ms。均为隔离单次样本，输入与 F0 不同，不能据此判断性能变化。

正式切换前还需核验审核、Doc、Ticket、评论写入口、资产同源和并发编辑。出现错误时回滚原事务，保留已提交的终局凭据。数据库回退遵循[非空保护](mentions-mg1-storage.md)。

## 双绑定评论引用

基线 e03e40e76。先用 X、Y 双绑定复现三项失败。Y 捕获稳定评论时错选 X，隐藏 Y 后仍返回 X，同批两个评论也错选 X。修复后在 Gate 查询中按捕获社区过滤稳定评论。显式 X 路径独立核验，X 解绑和重建后 Y 关系 ID 及原实例保持一致。

独立运行 `MIX_ENV=test mix test test/groupher_server/cms/mentions_comment_scope_test.exs --seed 4`，3 项通过。单条与两条评论的目标确认均为 2 条 SQL，分别 35.678 和 21.154 ms。隔离叠加 #700 的 d0de881ff 后同组 3 项通过，仍各 2 条 SQL。统计覆盖目标确认，使用当前进程 Repo telemetry 和 timer.tc，单次样本不用于性能比较。
