# Gate Context

读取方根据资源构造 Scope Context，把 actor 单独传给 Gate。写入方提供业务目标和 action，由 Gate 在加载 canonical resource 后构造 Access Context。两类 Context 的创建时机不同。[Gate 用法](README.md) · [Context 构造器](../../../backend/api/lib/groupher_server/cms/gate/context)

| 查询根         | Scope Context | 调用方需要决定                                                                             |
| -------------- | ------------- | ------------------------------------------------------------------------------------------ |
| Community      | Community     | 公共读取用 `public/0`，管理路径显式选择相应模式                                            |
| Article        | Article       | 普通文章显式指定 thread 和读取阶段                                                         |
| Article（Doc） | Doc           | 使用 Doc 的 public 或 draft 构造器；与普通 Article 共用根 schema 和 Scope.Article          |
| Comment        | Comment       | `for_thread(thread, community_id: id)` 要求请求社区；跨 thread 公共读取使用 `all_public/0` |
| TicketState    | Ticket        | `public(community)` 或 `internal(community)` 使用实际 Community                            |

查询根与 Context 的组合由 [Scope.Query](../../../backend/api/lib/groupher_server/cms/gate/scope/query.ex)分发，资源 Scope 拥有相应过滤逻辑。缺失 Context、根与类型不符会返回 Gate 错误；构造器还可直接拒绝非法选项。管理模式表达读取意图，访问资格仍取决于 actor、资源关系及状态。Doc 公共读取涉及站点边界时应同时核对调用方的社区限制与公开内容条件。[Doc 公共读取专项](../../migrations/docs-public-read-scope-fix.md) · [Scope 测试](../../../backend/api/test/groupher_server/cms/gate/scope)

读取 Article 或 Doc 草稿时，在原始查询上调用 `Gate.scope/4`，传入 `:read_draft` 和对应资源的 draft Context，再执行查询。这样资源加载与读取准入在同一次查询中完成。[Article Scope 与草稿测试](../../../backend/api/test/groupher_server/cms/gate/scope/article_test.exs)

Community Scope 负责加入 CommunityLifecycle。查询若已包含这个 join（命名或匿名），再调用 Scope 会返回 `:scope_binding_conflict`。调用方应将基础查询交给 Scope，再组合业务筛选。[Community Scope 的 join 冲突测试](../../../backend/api/test/groupher_server/cms/gate/scope/community_test.exs)

写入路径由 [Access](../../../backend/api/lib/groupher_server/cms/gate/access.ex)组织 Community、Article、Doc 或 Comment 的资源事实。变更准入规则时，沿真实命令检查传入的 actor、action、资源与请求社区，再用同一资源验证获准和被拒的操作者。[Access 测试](../../../backend/api/test/groupher_server/cms/gate/access_test.exs) · [Doc Passport scope 测试](../../../backend/api/test/groupher_server/cms/gate/doc_passport_scope_test.exs)

使用通用准入流程的文章写命令取得社区和文章的准入锁后，从数据库联查文章、请求社区的绑定、作者及两层生命周期。Passport 用一次查询读取当前账号的全局权限、该社区管理身份和该文章的共同编辑身份，再分别按原有目录校验权限。每次命令重新取数，公开可见性仍由 Gate 的公开读取规则校验。[资源读取](../../../backend/api/lib/groupher_server/cms/gate/access/load/queries.ex) · [权限范围测试](../../../backend/api/test/groupher_server/cms/passport/loaded_scope_test.exs)

给普通 Post 新增点赞时，Gate 把公开读取、文章已发布、请求社区允许写入及指定绑定仍存在的条件交给点赞写入。小林从 A 点赞，数据库在写入时校验 A，并在同一条语句中保护 A 的绑定到事务提交，供指标事件引用。B 同时解绑不影响这次写入。若 A 已解绑或帖子已下架，写入零行，再按当前状态区分已点赞与拒绝原因。与写入重叠的可见性变更允许按写入所见状态完成。撤赞及评论等命令继续走各自的准入流程。[点赞命令](../../../backend/api/lib/groupher_server/cms/interactions/reactions/upvote.ex)
