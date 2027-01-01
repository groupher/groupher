# Press、Search 与 CDN 的独立投递

> 状态：current
>
> 描述本批工作区代码；部署 Phoenix 后才生效。生产发布状态以 [部署记录](./cloudflare-workers-deployment.md) 为准。

## 三个服务如何分工

Press 负责公开内容输出与自己的缓存，Search 负责搜索索引，CDN purge 清除公共页面缓存。
三个服务消费同一次变化，不互相调用，也不以对方成功为前提。

```text
一次内容变化
    |
    v
事实事件（发布 / 更新 / 可见性变化）
    |
    +-- Press 任务  --> 独立成功 / 失败 / 重试   [press queue]
    |
    +-- Search 任务 --> 独立成功 / 失败 / 重试   [search queue]
    |
    +-- CDN 任务    --> 独立成功 / 失败 / 重试   [public_cache queue]
```

父事件只在数据库事务内创建三个子事件和对应 Oban jobs，不调用外部服务。某个子任务失败不阻止
其它子任务领取和执行。父事件 ID 是稳定的子任务 workflow identity；重复分发不会重复创建或
重跑已完成子任务。子任务各自维护 lease、状态和最多 8 次 Oban 尝试；平台凭据缺失只影响对应任务。

## 内容更新与可见性变化的范围不同

同一 Article 可以同时出现在多个社区。发布/更新改变共享内容，必须刷新所有公开 bindings。
先前拆分误用了单 binding 同步，会发生如下问题：

```text
Article A 从「旧标题」更新为「新标题」
    |
    +-- home Search: 新标题   <-- 当前社区更新了
    |
    +-- tech Search: 旧标题   <-- 其它社区漏了
```

本批根据 Search child 的 `source_event` 选择同步范围：

```text
article.published / article.updated
    |
    +-- upsert_article(article_id)
           +-- home: 当前公开内容
           +-- tech: 当前公开内容
           +-- 其它公开 binding: 当前公开内容

article.visibility_changed / article.review_changed
    |
    +-- sync_binding(article_id, community_id)
           +-- 指定 binding 可见: upsert 指定 entry
           +-- 指定 binding 隐藏: delete 指定 entry
           +-- 指定 binding 已被 unmirror 删除: delete 指定 entry
```

```text
从 tech unmirror
    |
    +-- 数据库: 删除 tech binding，Article 和 home binding 保留
    |
    +-- Search child 稍后执行
           +-- 找不到 tech binding --> 删除 tech Search entry --> 完成
           +-- home Search entry 保持不变
```

binding 不存在是这条投递路径的有效结果；Article/Community 定位失败和真实服务错误仍报告错误，
不能把所有数据库异常都当作“已经删除”。读取当前状态也保证 unmirror 后又 mirror 时，旧任务不会
盲目删除重新可见的 binding。

## 共享 Docs 的缓存受众

Docs 发布通过 `QueueRelease.run/7` 在选定共享 ArticlePublic、封存 Release 后，调用
[`Articles.Effects.Outbox.enqueue_docs_release/5`](../../backend/api/lib/groupher_server/cms/articles/effects/outbox.ex)
批量登记逐篇事实。该调用同时冻结其他社区的 Press/CDN 失效任务，与本次发布、回执及 Oban 唤醒同事务提交。

受众限于社区生命周期允许公开读取的站点（active、read_only）。暂停或归档的社区不登记任务。
镜像来自尚未归档集合中的 `stage: :public`、`type: :page` 节点，且必须存在同社区的 Doc Binding。
查询覆盖所有集合，按 Article 与社区去重。同社区多个集合共享路由编号和缓存范围；源社区的任务仍由原事实
事件分发一次。只有绑定、只有 draft 页面或仅存在于已归档集合的站点不会额外生成共享缓存任务。
`hidden` 与 `unlisted` 页面仍可能通过公开地址读取，继续纳入失效范围。

```text
Docs 发布事务
    +-- ArticlePublic / Release / 原逐篇事实
    +-- 其他公开社区：Press cache_invalidation + article.cdn_purge
    +-- 对应 Oban 唤醒
COMMIT
    +-- 原逐篇事实分发源社区 Press/CDN，Search 保持既有策略
    +-- 共享缓存任务各自领取、失败重试与完成
```

共享缓存任务身份为原事实 ID 与目标社区 ID。CDN 数据保留原 Snapshot、Release 和 `source_event`，
只将社区 slug、社区 ID 与 `inner_id` 换成目标路由。Release 仍属于执行发布的集合，不为镜像站点伪造
Release，也不向镜像站点复制首发通知或 Search 任务。Press 按目标社区调用既有认证失效端点，清除该社区
pointer 缓存；CDN 清除该社区详情与列表标签。任务执行时不重新查询 Docs 目录确定受众。

镜像 CDN 任务的 `release_community_id` 记录发布社区，`community_id` 和 `inner_id` 标识清理目标。
恢复时沿发布社区已封存的 Release 链核对文章和快照，只有同一目标的后续清理任务才能取代失败任务。

目录删除只影响该站点时继续走原可见性失效，不向仍公开的其他站点广播移除。旧队列不补发、不回填。

独立回归测试见
[`shared_cache_invalidation_test.exs`](../../backend/api/test/groupher_server/cms/doc_tree/shared_cache_invalidation_test.exs)：
从 MirrorPage、ReleaseQueue 入口准备公开镜像，检查跨集合去重、受众排除、回执重放、事务回滚、CDN 标签、
Press HTTP 请求及失败后的独立重试。测试的 Cloudflare 请求由 Req plug 替代，Press 使用隔离测试端点；
它们不能替代真实 CDN URL 与已部署 Press 输出的验收。

## 更新后的边界，不兼容旧线上队列

旧版本与新版本的职责位置不同：

```text
旧版本
    +-- 事实任务 ---------> CDN purge
    +-- projections 任务 -> Press / Search / 其它副作用

本批版本
    +-- 事实任务 ---------> 独立 Press / Search / CDN 子任务
    +-- projections 任务 -> 其它副作用
```

若旧事实任务已经完成、旧 projections 尚未完成，更新代码后可能出现：

```text
                         更新代码
                            |
旧事实任务: done -----------+--> 不再分发
旧 projections: pending ----+--> 只执行其它副作用
                            |
                            v
                     旧 Press/Search 可能遗漏
```

**这是明确接受的旧数据边界。** 按本次决策只保证新逻辑正确，不做旧队列兼容、drain、回填、
重放已完成事件或双路径。旧队列/索引不能作为新版完整性验收样本；使用新版生成的新事件与新测试数据。
本批代码不自动删除线上数据，也不把旧任务的完成状态当作新版三子任务已完成的证据。

## 验证独立投递

本地验证 ReviewBlocks 生效和解除限制时的投递边界。用 [Press invalidation 测试](../../backend/api/test/groupher_server/cms/press/invalidation_test.exs) 检查三个子事件的登记与 Press 重试，用 [Search Outbox 测试](../../backend/api/test/groupher_server/cms/search_artiments/outbox_test.exs) 检查索引变动，用 [Article fanout 测试](../../backend/api/test/groupher_server/cms/articles/fanout_registration_test.exs) 检查 CDN purge 的缓存范围。

生产验收按该次变更的 `operation_ref` 核对 Outbox 子事件。Press 和 CDN 对应子事件都完成后立即读取公开路由，核对内容是否按限制生效或解除。Search 跟踪其独立子事件和索引结果。历史隔离验收见 [部署记录](./cloudflare-workers-deployment.md#隔离-preview-真实队列验收2026-10-27)。

## Free guard 的统计口径

```text
limit: 1
    +-- 无维度 sum: 全账号聚合一行       <-- daily 查询
    +-- 带 dimensions: 返回分组的一行   <-- 不能当成全账号总量

同一个 UTC 时间窗口:
    无维度全账号 requests
             =?
    按 scriptName 分组的 requests 之和
```

本批已通过只读 Analytics 请求对照，时间窗口 `2026-10-27T00:00:00Z` 至
`2026-10-27T02:04:39.492Z`：无维度返回 1 行、483；按 scriptName 返回 10 组、合计483。
这证明该次查询的聚合口径一致，不是 Dashboard 截图或精确计费额度证明。采样和延迟边界仍保留，
不得添加分组维度后继续假设 daily 的 `limit: 1` 是全账号总量。

route API 复核只覆盖本 zone 的 core routes 及指向 edge-router/auth 的 routes。
`press.groupher.com` 是 Worker Custom Domain，不能用这份 route 清单证明其限额行为；
外部探针验证 origin 的可达性和内容拒绝，不能在未耗尽额度时证明实际 1027 行为。
保持 Free，超限拒绝，不升级、不回退；router 自身被平台拒绝执行时不承诺应用层 503。
