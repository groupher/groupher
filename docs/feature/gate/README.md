# CMS Gate

> 状态：current

Gate 为 CMS 调用方回答两个问题：当前 actor 可以读到哪些资源，以及能否对某个资源执行指定 action。读取约束进入数据库查询，写入准入发生在持锁的资源上。Passport 提供权限事实，Lifecycle 拥有资源状态、转换和并发约束，领域 Command 负责写入及副作用。外部入口通过 CMS 领域 facade 进入。[Gate 接口](../../../backend/api/lib/groupher_server/cms/gate.ex) · [Lifecycle](../lifecycle/README.md)

## 读取列表或单个资源

社区搜索从 Community 开始构造查询。以下调用来自搜索实现：

```elixir
Community
|> CMS.Gate.scope(viewer, :list, CommunityContext.public())
```

`CommunityContext` 是 `CMS.Gate.Context.Scope.Community`。Gate 按查询的根 schema 和 typed Context 分发。成功返回可继续组合的 `%Ecto.Query{}`，错误返回 `{:error, reason}`。搜索在这个 query 上加关键词、分类、排序和数量限制，最后调用 `Repo.all/1`。单项读取也应用同一资源的可见性规则。修改 Community Scope 时，检查公共列表、搜索和详情。若改动的是 Article 或 Doc 的公开范围，还要核对社区内按 thread 统计的文章数。[公共列表](../../../backend/api/lib/groupher_server/cms/communities/query.ex) · [社区内文章计数](../../../backend/api/lib/groupher_server/cms/communities/count.ex) · [社区搜索](../../../backend/api/lib/groupher_server/cms/search/community.ex) · [社区详情读取](../../../backend/api/lib/groupher_server/cms/front_desk/community.ex) · [Context 选型与错误](context.md)

## 在命令中授权写入

创建社区分类时，领域入口先解析 Community。Receipt pipeline 持有事务，gate 阶段检查 actor 的权限并返回锁内重新加载的 Community：

```elixir
gate(fn candidate -> Gate.check_in_transaction(actor, :category_create, candidate) end)
```

准入成功后，change 阶段用返回的 canonical Community 插入分类和绑定，再确认结果。拒绝时不会进入 change。资源若需要状态转换，由领域命令在相应事务内执行 Lifecycle 和版本检查。[分类创建命令](../../../backend/api/lib/groupher_server/cms/communities/categories/commands/create.ex) · [Command 合同](../../architecture/cms-command.md)

选择写入口时先看事务由谁持有。Pipeline 使用对应资源的 in-transaction 检查；绑定依赖请求社区时显式传入 Community。回调式写入通过 `with_check/4` 或对应的 community 入口在锁内消费授权后的资源。单独调用 `access_check/3` 只完成该次检查，后续独立写入不能借用先前的锁。具体资源的 overload 和 Workflow 入口见 [Gate facade](../../../backend/api/lib/groupher_server/cms/gate.ex)。

### 互动与内容写入的并发准入

社区生命周期先按 ID 排序取得共享保护。对单个访问 binding 的普通命令使用其共享键，隐藏或解绑使用对应 binding 的排他键。所有访问社区共用 `article_lifecycle:<article_id>` 父键。点赞、收藏、表情、发表评论和只保存 WorkingCopy 持有父共享锁，整篇隐藏、删除和发布资格变化持有父排他锁。以评论为目标时，在父键之后保护该评论，再从当前社区重读可见性、生命周期和权限。[准入实现](../../../backend/api/lib/groupher_server/cms/gate/access/query.ex) · [锁序](../../../backend/api/lib/groupher_server/cms/articles/mutation_lock.ex)

保存草稿在 WorkingCopy 行上核对 revision。新增评论沿用 Article 的原子编号和 ArticleStats 的评论摘要。独立连接回归在审核记录与草稿历史事件的写入点暂停真实命令，验证点赞能提前提交，并核对跨社区全局隐藏时等待的 advisory key。[并发验收](../../../backend/api/test/groupher_server/cms/interactions/admission_concurrency_test.exs)

## 验证与演进

改变读取条件时，验证允许和拒绝的 actor／资源组合，并覆盖实际产品入口。社区测试包含公开状态、受限状态、显式管理模式和 terminal state；事务测试覆盖缺少 runner 事务时的拒绝。从 `backend/api` 可运行：

```sh
mix test test/groupher_server/cms/gate/scope/community_test.exs test/groupher_server/cms/gate/check_in_transaction_test.exs
```

分类写入有两层验证。分类命令测试断言获准后创建分类及社区绑定，Passport 测试分别断言缺少授权时拒绝、持有对应授权时允许。[分类命令测试](../../../backend/api/test/groupher_server/cms/communities/categories_test.exs) · [社区准入测试](../../../backend/api/test/groupher_server/cms/passport/community_admission_review_test.exs)

其他资源可从 [Gate 测试目录](../../../backend/api/test/groupher_server/cms/gate)选择。[演进设计与验收记录](roadmap/README.md)记录各阶段范围和剩余工作。

## Workspace 配置准入

Workspace 路由以同一套 Passport 事实过滤业务入口及配置叶子。Dashboard 通用配置与 Wallpaper 发布、恢复使用明确的内部配置更新动作，由 CMS Gate 识别社区 Lord、平台 root 或有效的 community.update 授权。单一内容或导入权限不会因已有普通 Admin 成员身份而获得通用配置写入能力。已有独立配置动作继续按其既有权限要求校验。

参见 [Workspace 模块](../../workspace/README.md) 与 [导航合同](../../migrations/dash-to-workspace/navigation-and-access.md)。
