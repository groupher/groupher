# MG1 存储与选版投影

> 2026-12-26，基线 b4c60e489e0dc470382bbba9289c323bf6007366。范围为本次独立存储和纯投影。完整阶段见[实施计划](../mentions.md)和[MG0 入口矩阵](../mentions-mg0.md)。

## 存储合同

[迁移 20261226010300](../../../backend/api/priv/repo/migrations/20261226010300_create_mention_relations.exs)建立 cms.mention_relations 和 cms.mention_receipts。现役旧图表保持原结构，旧数据不迁入。当前关系的连续实例为 UUID，正反向按真实来源与目标列建立索引。评论以父资源和评论双列核验归属。结构化节点与普通链接分开，位置按原序保留在 positions.items，次数与数组长度一致。

仅有真实范围依赖时，source_binding_ref、target_binding_ref 才记录对应的正 bigint 逻辑实例。物理行只用于当前校验，迁出、合并或解绑时由所属事务终止旧实例。PG14 的部分唯一索引对可空范围归一为 0，空范围也防重。绑定移动时不得把凭据改挂到新实例。

凭据按连续实例、scope_type、scope_ref 唯一。原发生和选版单独保存，撤销及永久撤回保留证据。明确共享 Doc 使用 shared/0，独立绑定使用 binding 和逻辑实例。共享与绑定互斥及同范围发生冲突由持有来源锁的业务层校验。评论与回复共享 comment 发生，发布与编辑使用各自的规范 UUID。期限未定禁止自动清除凭据。

## 选版边界

[投影](../../../backend/api/lib/groupher_server/cms/mentions/projection.ex)接收原命令持有的 ArticlePublic、完整 Snapshot 或评论正文，另传原物理绑定及已证逻辑实例。校验选版、正文所有者、评论父级和版本证据后，调用 FrontDesk.project 一次取得有序 written_references。合法空正文和解析失败分开。投影不查询数据库，不分配 P1，也不承担权限核验。

## 独立验证

使用本次基线的独立源码归档和恢复副本，PostgreSQL 14.23。基线备份有 910 条迁移，按版本集合、业务行数和约束定义核对。应用 EventHub 与 MSG1.2 迁移后，当前关系迁移、空表回退与重新迁移的版本数依次为 912、913、912、913。空表回退后，921 条约束定义的指纹及版本集合与迁移前一致。

两条独立连接以相同实例和范围写入合成凭据，分别插入 1、0 行。首事务刻意持锁 2 秒，第二次插入耗时 2010 毫秒，仅用于验证冲突等待。非空回退按预期返回 P0001，两张表与 913 条迁移仍在，保留一条演练凭据。旧端点和旧边数量均为零。

```sh
cd backend/api
MIX_ENV=test mix lint.db_columns
MIX_ENV=test mix test test/groupher_server/cms/mentions_mg1_storage_test.exs test/groupher_server/cms/mentions_mg1_projection_test.exs --seed 4
```

[存储用例](../../../backend/api/test/groupher_server/cms/mentions_mg1_storage_test.exs)核对空范围防重、两侧绑定独立、父级归属、互斥目标、位置及终局凭据。[投影用例](../../../backend/api/test/groupher_server/cms/mentions_mg1_projection_test.exs)核对原绑定、选版和解码次数。8 项独立用例通过，与 MG0、FrontDesk、Attribution、消息事实及 Post 通知联跑共 57 项通过，0 失败，4.6 秒。数据库实际列和 Ecto 持久字段检查通过。

来源实例的真实登记、双向授权查询、正文接线、撤销与恢复仍待联验。MG2 的 GraphQL 和 UI 另行验收。
