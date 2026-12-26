# MG2 单跳与权限验收

> 基线 1fbcd4d0d，独立测试库。见[模块用法](../../feature/article/mentions-workflow.md)和[实施计划](../mentions.md)。

```sh
MIX_ENV=test mix test test/groupher_server/cms/mentions_{mg1,mg2,comment_write,mg1_projection,mg1_storage}_test.exs test/groupher_server/cms/articles/binding_instances_test.exs --seed 4
```

32 项通过，1 项需 TEST_REF_ISOLATED=1 的 Seed 夹具跳过。测试明确登记来源与目标实例，沿用原命令创建的正文。生产接线等待绑定写入方。单跳读取根据焦点的来源列或目标列筛选，按同一排序分页。双向边分别保留一次，重复引用合并为一边，排除自引用、用户与外链。游标不能跨方向或焦点使用。

分别对来源和目标施加 human_review_hold。受限焦点拒绝访问，另一端不返回该边。隐藏父级后，普通评论路径、评论焦点及反查均拒绝或裁剪。续页重新核验权限。原关系保留，撤销限制后按当前权限重验。回迁验证见[MG1](mentions-mg1-workflow.md)。

Repo telemetry 当前进程 query 事件计数，timer.tc 计时。双位置文章引用、一个用户和一个外链的样本中，单跳 23 条 SQL、7.598 ms，反查 23 条、8.248 ms。单次本地样本仅用于复核访问路径。

尚需验证仅可知存在的占位、跨页新增删除、评论选择器、GraphQL 与前端权限缓存。当前接口仅供 CMS 内部查询，未切换现役图。
