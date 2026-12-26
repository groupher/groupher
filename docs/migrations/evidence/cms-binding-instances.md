# CMS 连续绑定实例验收

独立存储阶段基线 2a996742333caa9208e370549bcb44edece400c6，分支 dude/meh-07-scope。新增 [20261226010500](../../../backend/api/priv/repo/migrations/20261226010500_create_binding_instances.exs)、[模型](../../../backend/api/lib/groupher_server/cms/model/binding_instance.ex)及[事务入口](../../../backend/api/lib/groupher_server/cms/articles/binding_instances.ex)。仅供 MG1 和 S1.2 的独立联验。生产命令、既有物理绑定、E6 路由和触发器未变更。

## 命令接线

基线 2c33eb7fe6588bc6c61559fb1e26f65209e1bcb9，分支 dude/meh-07-binding。使用既有 20261226010500 表。普通创建、组合发布与 Ticket 用户、工作项、案例走 Identity.create_loaded。Doc 工作区新建、复制及批量导入通过 Docs.Content.create_workspace。各入口都在插入物理行后以原 operation_ref 开启逻辑实例，草稿即有实例。发布和导入已有目标只核验原实例。先核验再编号和捕获提及，缺证拒绝整个事务。

镜像首次插入才登记，重试复用已核验实例。迁入空目标关闭源后复用物理 ID 开新实例，合并保留目标实例。解绑检查通过后结束原实例，重建重新分配。隐藏与恢复保留原实例。全局永久删除按文章锁定全部绑定，Doc 清理和社区销毁按原范围锁定并在级联前关闭。保留其他社区及历史终局。现行写入没有旧数据补开路径。E6 和 MG1 消费仍需独立验收。

在专属 test 库核对迁移后，以 TEST_REF_ISOLATED=1 MIX_ENV=test mix test 配合 --seed 0 实测。404 项通过，0 失败，86.9 秒。覆盖[实例命令](../../../backend/api/test/groupher_server/cms/articles/binding_instances_test.exs)、[真实创建与发布](../../../backend/api/test/groupher_server/cms/articles/article_event_constraints_test.exs)、[双连接锁](../../../backend/api/test/groupher_server/cms/articles/doc_binding_lock_concurrency_test.exs)、[六篇导入与重复导入](../../../backend/api/test/groupher_server/cms/import_flow_test.exs)、[Doc 清理回滚](../../../backend/api/test/groupher_server/cms/doc_tree/history_purge_test.exs)、[Ticket 命令](../../../backend/api/test/groupher_server/cms/tickets/commands/mutate_test.exs)、受影响的分析、互动、回读和查询夹具。#697 的 1ac02f864 基线测试单独取样，双方镜像调用使用明确 operation_ref，17 项通过。正式集成时复核新增调用。

命令 SQL 采样以独立 Sandbox 的同一 Post 和两个社区执行，计数排除事务控制。时间单位为微秒，未归属 SQL 为 0。首个样本含冷启动。仅核对访问路径。

| 命令              | SQL | 实例表 SQL | 查询时间 | 窗口时间 |
| ----------------- | --: | ---------: | -------: | -------: |
| 组合创建与发布    | 140 |          3 |   282351 |   612565 |
| 同一 Receipt 重放 |   9 |          0 |     2390 |     3869 |
| 镜像              |  57 |          2 |    51275 |    98326 |
| 合并              |  87 |          5 |    72884 |   112721 |
| 迁入空目标        |  87 |          7 |    24755 |    32115 |
| 重新镜像          |  57 |          2 |    12709 |    16952 |
| 解绑              |  41 |          5 |    15973 |    24061 |

生产切换前应核对现有物理行与实例匹配、旧命令在途和清理边界。存量缺证保留拒绝态，不以当前行推断历史。未启用强制触发器或正式压测。

## 接口和锁

调用方在同一事务先取得社区、文章和绑定准入。物理写入必须与实例开闭一起提交，错误由外层事务回滚。首次插入和迁入后显式调用 open_in_transaction，原实例关闭用 close_in_transaction，批量读取用 resolve_active_scopes_in_transaction，历史通过 history 按逻辑 ID 读取。scope 从已核验实例返回 %{scope_type: :binding, scope_ref: id}，物理 binding_id 只定位当前绑定，历史查询不授予访问权限。

新建后按物理行加锁，核对文章、社区及稳定 ref。相同操作和范围复用活动实例。若原实例已关闭，同一物理行回迁后重放旧操作返回 binding_instance_closed。原范围换物理行后重复旧操作返回 binding_instance_conflict。两个全历史唯一键分别约束 (physical_binding_id, open_operation_ref) 和 (article_id, community_id, open_operation_ref)。同次操作可包含不同目标。活动行另按物理行和文章社区对分别唯一。关闭以逻辑 ID、原身份和未关闭状态条件更新，重复相同关闭返回原终局，旧实例不得改变当前实例。

关闭返回 `{:ok, {:closed, instances}}` 时才可执行对应物理写入。原操作和原因一致的已关闭集合返回 `{:ok, {:replayed, instances}}`，按输入顺序读取原终局并跳过物理写入。空集返回 invalid_binding_closure，新旧混批返回 mixed_binding_closure。新关闭取得物理锁后核对同一操作的历史范围，旧操作指向同一文章社区的新一代时返回 binding_instance_conflict。

迁往空目标先关闭源实例，物理移动保留行 ID，随后分配新实例。已有目标时关闭源，保留目标实例。隐藏、恢复与重复镜像复用活动实例。永久清理先按原实例关闭再执行删除。读取缺少实例或原三元组不符时拒绝，不从旧行自动补建。逻辑 ID 为正 bigint，跨文本传输用规范十进制，不可用浮点。原范围和当前定位独立。

## 独立存储阶段的物理入口与边界

- [普通创建](../../../backend/api/lib/groupher_server/cms/articles/identity.ex)和[Doc 创建](../../../backend/api/lib/groupher_server/cms/docs/content.ex)插入首行。[绑定写入](../../../backend/api/lib/groupher_server/cms/articles/binding_persist.ex)负责镜像、发布时确保绑定、移动和解绑。[编号](../../../backend/api/lib/groupher_server/cms/articles/numbering.ex)仅设置 inner_id。[隐藏与恢复](../../../backend/api/lib/groupher_server/cms/articles/binding_trash_persist.ex)只写关联表。
- [普通清理](../../../backend/api/lib/groupher_server/cms/articles/retained_history.ex)按文章或社区删除绑定，[Doc 清理](../../../backend/api/lib/groupher_server/cms/doc_tree/workspace_trash_purge.ex)按文章和社区删除。[Doc 历史清理](../../../backend/api/lib/groupher_server/cms/doc_tree/history_purge.ex)和 [Seed 清理](../../../backend/api/lib/groupher_server/cms/seeds/full_community.ex)还可能经文章或社区删除触发物理级联。
- 实查 cms.article_bindings 的 article_id、(article_id, thread) 与 community_id 三条外键均为 ON DELETE CASCADE。实例表不挂这些外键。正式接线前须在所有入口及级联路径核对活动集合和终局，验证实际锁序、清理与恢复。当前只覆盖显式联验，禁止将现有物理行推断为已证实例。

## 迁移和回退

受管 secondary f65c6166ece32242，127.0.0.1:5432，PostgreSQL 14.23，专属库 groupher_groupher_f65c6166_f65c6166ece32242_test。应用基线 20261226010102 后有 911 项迁移，物理绑定为 0。cms.communities.ref 实查 text、非空、唯一，communities_ref_guard 约束写入及变更。新表 id 为 bigint GENERATED ALWAYS AS IDENTITY，NO CYCLE。六个索引、两个业务检查约束，无历史级联。

空库迁移、回退、再迁移完成 911→912→911→912。分配过身份后即使记录已回滚或清理，down 也拒绝移除序列。非空夹具调用迁移回退返回 P0001，原行完整保留，随后按测试 ID 与操作引用清理。空表且已分配高水位时同样返回 P0001。最终版本 20261226010500，测试实例和物理绑定均为 0。禁止以重置序列恢复旧身份。

## 联验及 SQL

在独立测试库执行以下命令。双连接用例在真实提交后核验阻塞，显式清理该例所建夹具。

```bash
pnpm devhub db migrate --target test
cd backend/api
MIX_ENV=test mix lint.db_columns
TEST_REF_ISOLATED=1 MIX_ENV=test mix test test/groupher_server/cms/articles/binding_instances_test.exs --seed 0
RAW_SQL_BASE=2a9967423 MIX_ENV=test mix lint.style
```

[原生联验](../../../backend/api/test/groupher_server/cms/articles/binding_instances_test.exs) 7 项通过。覆盖 X→Y→X、重复操作、合并、隐藏恢复、解绑重建、批量回滚、社区清理、无事务拒绝及双连接同操作争用。通过 pg_blocking_pids 观察第二连接等待第一连接释放，最终只有一条实例。实际列和 Ecto 字段命名检查、风格检查通过。

#690 复现时，源合并后重建再重放原操作，替代物理行被删，7 项中 1 项失败。修复后 7 项通过。原操作迟到保留新源和原目标两条活动实例及对应物理行。另核对同一物理行回迁、跨代冲突、混批、空集和整批重放。双连接用例采用独立登录名避免持久夹具冲突。

修复后同场景单样本中，跨社区移动 36 条 SQL，查询 23792 微秒，窗口 62566 微秒。单独重放关闭 1 条 SQL，查询 224 微秒，窗口 412 微秒。两者均无未归属 SQL。以下为修复前基线。

在独立 SQL Sandbox 中以 SqlCapture 采集一个 Post、两个社区的单样本。查询时间和窗口时间均为微秒，计数排除事务控制，无未归属 SQL。移动包括物理操作和实例开闭。以下样本用于核对访问路径，未测生产负载或并发预算。

| 操作         | SQL | 查询时间 | 窗口时间 |
| ------------ | --: | -------: | -------: |
| 首次登记     |   4 |     1938 |     6960 |
| 同操作重放   |   3 |     1787 |     2156 |
| 活动范围核验 |   3 |      927 |     1713 |
| 跨社区移动   |  34 |    13539 |    26271 |
| 历史读取     |   1 |      138 |      446 |

尚待真实 MG1 引用、S1.2 规则边界、审核解除、原发生、旧撤销和生产清理联验。未启动正式压测或外发。
