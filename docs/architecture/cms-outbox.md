# CMS Domain Outbox

> 状态：当前合同，已落地。
>
> 范围：承载 CMS 事务提交后必须可靠执行的副作用，包括公共缓存失效、Press 缓存失效、
> 搜索索引、通知、Webhook 和其他领域投递。

后续统一方案见 [EventHub 设计](roadmap/event-hub.md)和[实施计划](../migrations/event-hub.md)。迁移尚未开始，本文仍为当前合同。

[互动命令](../feature/interaction/README.md)在同一事务中提交点赞、撤赞、表情和收藏引起的关系变化及对应的 `InteractionEvent`。
[`InteractionDispatcher`](../../backend/api/lib/groupher_server/cms/outbox/interaction_dispatcher.ex) 批量登记各消费者的待办并确认源事件。合批、重试与恢复见[互动事件批量消费与故障恢复](cms-outbox-batch-consumption.md)。

## 1. 结论

CMS Outbox 是 CMS 共享的内部持久化能力。领域业务通过自己的 `Effects` 登记 intent；`Jobs`
拥有 Oban Worker；`CMS.Outbox.Workflow` 负责认领、重试和投递状态。Outbox 不直接包含业务规则，
也不把 Worker 放在 `cms/outbox/` 内。

```text
CMS Command transaction
  -> Domain.Effects.enqueue(...)
       -> CMS.Outbox.send(event)
            -> insert Event
            -> insert Oban Job or mark for post-commit scheduling
  -> COMMIT

Jobs.CMSOutbox<Domain>.perform(job)
  -> CMS.deliver_outbox(domain, job)
       -> CMS.Outbox.Workflow.<Domain>.perform(job)
            -> CMS.Outbox.execute(event_id, &deliver/1)
                 -> claim / lease Event
                 -> reload canonical resources from stable IDs
                 -> execute the domain effect
                 -> done / retrying / failed
```

[普通 Post 的顶层评论](../../backend/api/lib/groupher_server/cms/comments/effects.ex) 使用延后调度。业务事务写入带 `wakeup_pending` 的 Outbox 事件后就可以完成回执。[Dispatcher](../../backend/api/lib/groupher_server/cms/outbox/dispatcher.ex) 检查是否存在到期待办，空队列只执行一次存在性查询。连续空批从 250 ms 开始逐次翻倍，最多等待 4 秒。发现工作时恢复 250 ms 基础间隔。有工作时在事务中重新检查条件并锁定最多 100 条事件，根据已登记的 worker 路由写入 Oban，并在同一事务清除标志。满批立即续领。空查询之后提交的待办由下一轮检查发现。多个节点跳过已锁住的待办。领取事务中断时，该批仍可重做。[派发测试](../../backend/api/test/groupher_server/cms/outbox_dispatcher_test.exs) 覆盖空闲后提交、重启、回滚及并发交接。评论审核的初始状态和限制在写入评论时就生效，审核任务由已登记的 worker 接手。

普通 Post 的顶层评论在提交时写入一条 `comment.post_created`，携带请求绑定、评论发生时间、审核策略和摘要变化。同一事件的投影事务生成审核及提及通知的子任务、登记 Ticket 和搜索工作，并保存处理进度。GraphQL 发表的顶层 Post 评论还在该事务按原发生日期登记用户贡献并刷新资料摘要。事件检查点与贡献写入一起提交，命令回执重放与后台重试都只记一次。提交后刷新用户缓存和公开页面缓存。Ticket 在消费者接手前也会识别这条事件。

部署时先应用新增索引的迁移，然后停用旧版 Outbox 调度器、评论及互动消费者，再启用新版调度器、消费者与写入口。旧版调度器会把延后事件交给互动 worker，旧版互动消费者也可能将新事件名标为已完成。回退前先停止新增延后事件，再排空已接受的事件或处置失败项。

## 2. 目录与 owner

```text
lib/groupher_server/
|-- cms.ex                              # CMS 对外 Facade
|-- cms/
|   |-- outbox.ex                       # Outbox capability Facade
|   |-- outbox/
|   |   |-- event.ex                    # durable event schema
|   |   |-- persist.ex                  # event/lease/status persistence
|   |   `-- workflow/
|   |       |-- article.ex
|   |       |-- comment.ex
|   |       |-- community.ex
|   |       |-- interaction.ex
|   |       |-- asset.ex
|   |       `-- press.ex
|   `-- <domain>/effects.ex              # 业务 intent owner
`-- jobs/
    |-- cms_outbox_article.ex
    |-- cms_outbox_comment.ex
    |-- cms_outbox_community.ex
    |-- cms_outbox_interaction.ex
    |-- cms_outbox_asset.ex
    `-- cms_outbox_press.ex
```

职责边界：

- `<Domain>.Effects` 决定何时产生什么业务副作用，并在当前事务内调用 `CMS.Outbox.send/1`；
- `CMS.Outbox` 只维护 event、lease、attempt、retry 和最终状态；
- `Jobs.CMSOutbox*` 只做稳定入口转发，不访问 Repo 或 provider；
- `CMS.Outbox.Workflow.<Domain>` 按稳定 ID 重载当前资源并执行对应 effect；
- provider module 只负责具体外部调用，不拥有 Outbox 状态机。

## 3. 写入合同

Outbox Event 与领域事实必须在同一个数据库事务中写入：

```elixir
with {:ok, article} <- Persist.publish(...),
     {:ok, _event} <-
       CMS.Outbox.send(%{
         event: "article.published",
         contract_version: 1,
         worker: GroupherServer.Jobs.CMSOutboxArticle,
         resource_type: "article",
         resource_id: article.id,
         operation_ref: operation_ref,
         dedupe_key:
           GroupherServer.CMS.Outbox.DedupeKey.encode([:publish, article.id, snapshot.id]),
         data: %{
           binding_id: binding.id,
           community: community.slug,
           thread: article.thread,
           inner_id: article.inner_id
         }
       }) do
  {:ok, article}
end
```

`operation_ref` 记录首次登记该效果的来源操作；`dedupe_key` 由具体 Effects 按固定顺序的
业务维度生成。同一业务效果跨操作命中时复用首次 Event，不覆盖其来源。`send/1` 要求调用方
已处于领域事务中。常规路径同时写 Event 与 Oban wakeup。普通 Post 的顶层评论在 Event 上保存待调度标记。禁止在事务提交后再补写 Event：

```text
domain COMMIT
  -> callback
  -> insert Event in another transaction   # 禁止，进程崩溃会永久漏投递
```

Command Action 禁止直接 HTTP、notify、Webhook、搜索服务、异步 task 或其他不可回滚副作用。
`NoExternalEffectsInCommands` Credo rule 检查直接调用；模块依赖检查与 Outbox 集成测试覆盖间接调用。

持久化 payload 只允许 JSON-safe 的稳定 ID 和执行所需的最小、版本化业务事实，例如
`operation`、`changed_fields` 或缓存 scope。禁止持久化 module、function、匿名函数、Elixir struct、
Erlang term 或 `{module, function, args}` 动态调用合同。

## 4. 调用权限

业务代码不能任意调用 Outbox：

```text
允许：<Domain>.Effects -> CMS.Outbox.send
禁止：Commands / Query / Resolver -> CMS.Outbox.send

允许：CMS.Outbox.Workflow -> claim / complete / retry / mark_failed
禁止：普通 Effects / Commands / Worker -> 修改 delivery state
```

这一约束由 backend context v2 lint 检查。Outbox 是少数允许访问 Repo/transaction 的 Owner，但它只能
维护 Outbox 自身的 event、lease、attempt、retry 和 delivery 状态。

## 5. 执行合同

Worker 必须通过 CMS 根 Facade 进入，不得穿透到 Workflow：

```elixir
defmodule GroupherServer.Jobs.CMSOutboxPress do
  use Oban.Worker, queue: :cms_outbox

  @impl Oban.Worker
  def perform(job), do: GroupherServer.CMS.deliver_outbox(:press, job)
end
```

Workflow 负责：

1. 使用 event ID claim event；
2. 对活动 lease 返回 `{:snooze, seconds}`；
3. 从 `resource_id` 和 `data` 中的稳定 ID 重载 canonical resource；
4. missing/obsolete resource 按各业务明确的 no-op 或 error policy 处理；
5. provider 失败返回 `{:error, reason}`，使 Oban 重试；
6. 达到最大尝试次数后将 event 标为 `failed`；
7. 成功后将 event 标为 `done`，重复投递不再执行 effect。

不得把认证失败、网络失败或非 2xx 响应返回为成功。只有本地明确未配置可选服务时，才能按文档定义
返回 no-op；生产部署检查必须保证所需 endpoint、resource 和 scope 均已配置。

Cloudflare 返回 HTTP 429 且提供 `Retry-After` 时，adapter 保留秒数或 HTTP-date 指定的等待时间，加入
1–5 秒抖动；Outbox 在同一 lease fence 下记录错误并设置 `available_at`，释放锁，再让 Oban snooze。
没有可解析的 `Retry-After` 时继续走普通重试退避。Cloudflare 相关 Worker 新任务共用
`cloudflare_purge` 队列（每个 Oban 节点并发 2）；`public_cache` 队列保留为每节点并发 1，用于排空旧版本
已入队任务。`cms_outbox` 继续处理旧版 Comment 任务；排空期间这些旧任务仍可能调用 Cloudflare。
该并发限制是每节点配置，不是跨节点的 zone 全局限流器。

## 6. Public Cache 与 Press

Public Cache 和 Press 都是 Outbox 的下游能力，不拥有可靠投递状态机：

```text
Article/Comment/Community Effects
  -> CMS Outbox
  -> Jobs.CMSOutbox<Domain>
  -> Outbox.Workflow.<Domain>
  -> PublicCache root Facade
  -> tag calculation + Cloudflare provider

Press.Effects
  -> CMS Outbox
  -> Jobs.CMSOutboxPress
  -> Outbox.Workflow.Press
  -> Press.Invalidation
  -> authenticated Press endpoint
```

CMS 的当前写路径不再创建 `PublicCache.Invalidation`；它由 CMS Outbox Workflow 解析 tag 并调用
PublicCache 根 Facade。仓库仍保留一套没有生产领域调用方的 `PublicCache.Invalidation`、
`PublicCache.Workflow` 与 `Jobs.PublicCachePurge` 独立投递设施；这是待删除或重新确认使用方的遗留能力，
不能写成 CMS 当前主链路。`Helper.Later`、动态 callback 和旧模块名兼容入口已经退役。

## 7. 与 CMS.Command 的关系

[CMS Command](./cms-command.md#5-内部执行路径)定义首次执行与重试流程；
[Confirmation](./cms-command-confirmation.md)定义身份及结果恢复。Outbox 保留提交后的副作用意图，
按至少一次投递语义重试，支持失败诊断；永久失败仍须领域恢复。

Command 与 Outbox 使用同一服务端 `operation_ref` 记录操作来源；Outbox 的业务去重键独立于该 UUID。
Receipt retry 不执行 Action，因此不会再次登记 intent；consumer 的重复投递仍须遵守本合同的消费幂等要求。

### 7.1 失败恢复与只读诊断

`CMS.retry_outbox_event(event_id, expected_failure_generation, root_actor, reason)` 在实时 root
检查后，锁定失败代次，校验当前版本、固定 event/worker 路由与领域目标，并原子重置、写入一次
重试凭据和 Oban 唤醒。Assets 的恢复与投递共享 frozen provider 目标守卫；自动 provider 恢复
另外复查持久 run/step 的操作身份与当前租约，不相信进入巡检时的旧 claimed struct。仅明确的临时失败
5603 可自动重排；永久 HTTP 拒绝 5608、未知失败 5609、配置错误 5610 均拒绝。
同代次凭据已存在时复用 already_retried，不重复重置。
Review 恢复共享锁定原请求，核对原操作身份、未替代/未过期、有效请求内容及当前目标；
completed 只确认已有结果，不恢复私有 payload。

`CMS.diagnose_outbox_failures(root_actor, limit \\ 50)` 是有界维护入口，上限 100，返回
`pending` 和 `superseded`。纯 Article 缓存/投影只有在 publish History 或 sealed Docs Release
祖先链及完整替代意图共同证明替代时，才从当前待处理集合中移出。恢复共用这一判定，返回两个
事件 ID 和替代行状态；旧行仍为 failed，保留首次 O/key/payload/generation 和失败事实，不重排、
不写成功重试凭据。首次发布通知不会因新版本被替代；替代行 waiting 也不表示已送达。
没有增加持久告警表或管理页面。其他领域恢复有效性的剩余验收见
[Operation Identity 当前证据](./command-operation-identity.md#93-未完成项与单独验收边界)。

## 8. 测试合同

通用检查选择与证据报告遵循[验证指南](../infra/tooling/validation.md)。公共 Outbox suite 至少覆盖：

- 已 done 的 event 不再调用 action；投递完成前中断允许重试，外部效果依靠稳定业务身份实现幂等，不宣称通用 exactly-once；
- effect 失败后进入 `retrying`，后续可恢复；
- 活动 lease 返回 busy/snooze，过期 lease 可重新认领；
- 同 event/resource/dedupe_key 的意图唯一，命中时保留首次 operation_ref；
- 领域事务回滚时 Event 与 Job 一起回滚；
- 达到最大尝试次数后标记 `failed`。

每个领域流程还必须覆盖自己的失败注入矩阵：资源缺失、payload version 不支持、认证失败、
provider 网络失败、非成功响应和正常成功。不能只依赖公共状态机 happy-path 测试。

## 9. 门禁

`pnpm check:backend-context-v2` 检查：

- Outbox 写入只能来自 Effects；
- delivery state 只能由 Outbox Workflow 修改；
- Worker 必须位于 `jobs/`，且不能直接访问 Repo/provider；
- Job payload 不得持久化不稳定的执行细节；
- 外部 caller 不得穿透 CMS internal capability。

运行级正确性仍由 ExUnit integration tests 负责；lint 不能证明 provider 失败一定返回错误，也不能证明
部署环境已经配置 endpoint、resource 和 scope。
