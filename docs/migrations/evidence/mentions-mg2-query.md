# MG2 单跳与权限验收

> 基线 1fbcd4d0d，独立测试库。见[模块用法](../../feature/article/mentions-workflow.md)和[实施计划](../mentions.md)。

```sh
MIX_ENV=test mix test test/groupher_server/cms/mentions_{mg1,mg2,comment_write,mg1_projection,mg1_storage}_test.exs test/groupher_server/cms/articles/binding_instances_test.exs --seed 4
```

32 项通过，1 项需 TEST_REF_ISOLATED=1 的 Seed 夹具跳过。测试明确登记来源与目标实例，沿用原命令创建的正文。生产接线等待绑定写入方。单跳读取根据焦点的来源列或目标列筛选，按同一排序分页。双向边分别保留一次，重复引用合并为一边，排除自引用、用户与外链。游标不能跨方向或焦点使用。

分别对来源和目标施加 human_review_hold。受限焦点拒绝访问，另一端不返回该边。隐藏父级后，普通评论路径、评论焦点及反查均拒绝或裁剪。续页重新核验权限。原关系保留，撤销限制后按当前权限重验。回迁验证见[MG1](mentions-mg1-workflow.md)。

Repo telemetry 当前进程 query 事件计数，timer.tc 计时。双位置文章引用、一个用户和一个外链的样本中，单跳 23 条 SQL、7.598 ms，反查 23 条、8.248 ms。单次本地样本仅用于复核访问路径。

## GraphQL 与 UI 组合验证

基线 b870474a5。独立副本与 88aa535f2、cc95b385f、MG1 真实接线及 07 首发替身组合。真实发布和评论命令写入关系，查询夹具直接读取已提交选版。组合 144 项通过。另在独立基线验证单跳、双端限制和原范围 19 项，迁移后的查询与评论测试 22 项通过。GraphQL 测试覆盖跨页增删、失权、缺少绑定、评论选择器及普通深链。[公开查询用例](../../../backend/api/test/groupher_server_web/query/cms/artiment_mentions_test.exs)

组合单次样本中，GraphQL 单跳和反查均 26 条 SQL，评论选择器 30 条。Core 和 Community 类型检查、GraphQL 合同和生成文件检查通过。图、资源状态和文章底部组件共 15 项前端测试通过。生成类型按本树 SDL 更新，合并时需连同消息字段统一再生成。

尚待验收仅可知存在的占位、浏览器路径、最终角色权限变更、历史任务与旧图退出。当前为隔离联验，正式写端切换仍待协调。

## F5 与 MG1/MG2 合流

从独立 05 提交 `93ab93db0` 合入 #710 的 F5 投影。评论创建、回复和编辑共享本次命令的正文投影；一级 Post 在同一事务冻结审核和实例通知，投影完成后再入队。图和评论选择器读取当前关系，普通评论深链继续复核父级。

[原 CI](https://github.com/groupher/groupher/actions/runs/51934800806) 的 Doc 评论、导入发布和 45 条关系分页三个失败用例，在 `cc8ca349f` 上分别用独立空库重放，均因夹具读取不再生成的旧端点而失败。合流后分别从真实 Doc 评论、导入发布及公开 GraphQL 入口验证；分页仍断言 20、20、5 条且没有重复。

同一条本地样本中，评论创建、回复、编辑分别为 43、111、81 条 SQL，各解码一次。包含重复引用、图片与代码块的同源用例中，发布 157 条 SQL、两次解码（WorkingCopy 与已选快照），一级评论 57 条 SQL、一次解码。GraphQL 单跳、反查、评论选择器分别为 26、26、30 条 SQL。以上是调用形态记录，不作为尾延迟预算。

此批不增加数据库迁移。空库重放现有迁移，并核查最终列命名；未演练生产数据恢复或运行旧图容量脚本。旧容量样本基于旧版本、偏移分页和旧边存储，不能与 MG2 数值直接对比。
