# CMS Command

> 状态：current

本文定义同步 CMS 用户写命令的长期 API 与所有权边界。它不定义具体领域的
Gate、Lifecycle 或 version 规则，也不记录迁移步骤。

- 业务一致性与 action matrix 见
  [Groupher Action Matrix 与 Transition Contract](../feature/lifecycle/roadmap/transition-contract-improvement.md)。
- 从历史 `CMS.CommandReceipt.run_user_command/8` 迁移到本文目标的步骤见
  [CMS Command Receipt 重构](../migrations/cms-command-receipt-refactor.md)。
- Command、Writer、事务和 effect 的通用领域边界见
  [Command：复杂领域操作的组织边界](../feature/artiment/command.md)。
- GraphQL、CLI、MCP 与 Plugin 如何共同调用领域 Command，见
  [CMS 多入口与领域用例边界](./cms-multi-entry-boundary.md)。
- 事务内 effect intent、统一 Outbox 与消费幂等见
  [CMS Domain Outbox](./cms-outbox.md)。
- 成功结果的 Confirmation codec 与 Receipt JSON 合同见
  [CMS Command Confirmation](./cms-command-confirmation.md)。
- Confirmation 与提交后 result builder 的历史实施过程见
  [CMS Command V3](roadmap/command-confirmation.md)；它不覆盖本文的当前合同。

发生冲突时，领域行为以 Transition Contract 为准，长期模块与 API 边界以本文为准，
阶段顺序和临时状态以迁移文档为准。

当前 Confirmation 协议已经完成收敛：生产调用点只使用 `action/confirmation`，首次执行与 recovery
都返回 typed Confirmation，领域 Command 在 Receipt transaction 提交后显式构造 canonical result。
首次执行可以携带 owner 声明的临时内存结果，复用刚完成的写入；临时字段不进入 Receipt JSON，
恢复仍按持久锚点读取。具体合同见 [Confirmation](./cms-command-confirmation.md)。

## 1. 目标

`CMS.Command` 为需要抵抗 ambiguous commit 的同步用户写命令提供事务性幂等边界：
数据库已经提交而响应丢失时，相同用户使用同一个 `commandId` 重试，服务端返回同一份
canonical business result，不重复执行领域写入或 effect。

调用方表达的是“执行 Command”，不是“操作 Receipt”。目标模块层级为：

```text
CMS.Command
├── execute
├── Receipt
└── Store
```

`Receipt` 和 `Store` 是 `Command` 的内部实现，不是领域 facade 的公共协作对象。

本文不建立全局 Command Bus、通用 CRUD framework 或跨领域状态机。

## 2. 术语

```text
actor       已完成认证的 User
operation   固定的服务端操作类型，例如 :comment_update
commandId   一次逻辑用户意图的 UUID；transport retry 必须复用
target      已加载的领域资源，或 create/batch 命令的稳定逻辑 scope
params      影响本次意图的业务参数和 expected version/revision
action      仅首次执行的领域写入函数
confirmation 首次执行与已完成重试共用的不可变领域确认值
receipt     有限窗口内证明该 commandId 已提交并可恢复结果的内部记录
```

`commandId` 不包含 `post:123` 一类资源坐标。资源身份由领域对象或具体 Command
内部派生，不能要求普通调用方重复传递 `"comment"` 与 `comment.id`。

数据库继续使用稳定文本字段 `command` 保存 operation，并使用 `resource_type/resource_id`
保存 target 坐标；领域 API 使用受控 atom、struct
和领域参数。operation 编码与 IntentCodec policy 必须集中在 `CMS.Command` 边界，不能散落在调用点。

Receipt identity、operation 编码与 intent policy 的具体合同见
[Confirmation](./cms-command-confirmation.md#4-intentcodec唯一身份输入)。

## 3. 接入条件

是否接入 `CMS.Command` 取决于业务写入是否需要处理“已经提交但响应丢失”的重试，
不取决于函数是否恰好叫 create、update 或 delete。

通常需要接入：

- 创建资源，重复执行会创建两份；
- update 会增加 revision 或触发其他事务写入；
- publish、trash、restore 等状态迁移；
- reaction、counter 等重复执行会改变结果；
- transport 会自动重试、且需要恢复原确认结果的用户写操作。

不应接入：

- read、纯计算；
- 不存在 transport retry 合同的内部一次性 helper；
- 由稳定领域约束自然幂等、且无需恢复原响应的简单写入；
- 仅仅因为属于 CRUD 而没有上述风险的操作。

Job 与 system command 不属于当前用户 API。未来出现真实需求时应设计独立入口，
只复用内部 Receipt primitives，不能把 `run_user` 泛化为含混的 initiator API。

## 4. 所有权边界

| 层                              | 负责                                                                                                                   | 不负责                                      |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------------------- | ------------------------------------------- |
| GraphQL / transport             | 认证、接收客户端 `commandId`、转发领域参数                                                                             | 服务端 Receipt 字段、首次/恢复分支          |
| 领域 Command                    | command 含义、Gate、version、Lifecycle、领域写入、提交后 result builder                                                | SQL claim、超时、retention                  |
| `CMS.Command`                   | transaction、首次执行或恢复、Confirmation encode/decode、统一结果返回、effect 调度边界                                 | 猜测 Comment/Article/DocTree 返回结构       |
| FrontDesk                       | 加载查询时刻的 current canonical projection、解析领域关系                                                              | Receipt claim、幂等判断、旧命令结果重建     |
| `CMS.Command.Receipt` / `Store` | canonical intent params、claim、finalize、冲突与两段 retention                                                         | Gate、Lifecycle、领域 Reader、产品响应形状  |
| 前端 mutation infrastructure    | 以 `commandId` 保存短期 Browser Receipt，跨刷新恢复 optimistic read-your-writes，并把成功结果 reconcile 到 Query cache | 服务端首次/恢复判断、`commandReplayed` 分支 |
| Audit / Activity                | 长期业务与审计事实                                                                                                     | 有限窗口的 transport retry                  |

Transport/UI 调用方、GraphQL 和前端业务代码不得感知服务端首次执行还是 Receipt 恢复。
领域 Command owner 可以声明恢复投影或 codec，因为如何重建 canonical result 属于领域知识；
但它不处理 replay 状态，也不直接操作 Receipt。正常公共返回保持领域原有形状：

`receipt_pipeline` 的 command-time 结果由领域 result builder 负责，例如
`CMS.Articles.RevisionResult.build/2` 或 `CMS.Docs.DraftResult.build/1`。它们以 decoded
Confirmation 中的 immutable revision/draft anchor 为根，不读取当前 `ArticlePublic` 或原始 transport
args；FrontDesk 仍只负责查询时刻的 current projection。

```elixir
{:ok, canonical_result}
{:error, reason}
```

`executed/recovered` 只允许用于 `CMS.Command` 内部控制、日志、Telemetry 和测试，不挂在
`%Comment{}`、`%Article{}` 等领域 struct 上，也不进入 GraphQL 产品合同。

## 5. 内部执行路径

```text
GraphQL / CMS facade
  -> authenticated domain Command
  -> CMS.Command
       -> BEGIN + timeout policy
       -> Receipt.claim(actor, command_id, command, resource/input identity)
            -> first execution: execute domain callback
                 -> Gate
                 -> canonical resource lock
                 -> expected version/revision
                 -> Lifecycle/precondition
                 -> domain writes + transaction-owned Audit/outbox
                 -> Confirmation.encode + persist confirmation JSON
            -> completed retry: skip domain callback and Confirmation.decode saved JSON
            -> incompatible intent params: command identity conflict
       -> finalize receipt in the same transaction
       -> COMMIT
       -> both branches return the same Confirmation; product projection stays outside Command
  -> domain result builder
  -> return the same business result shape
```

Claim、领域写入和 finalize 必须处于同一事务。失败时三者一起回滚；成功时一起提交。
`CMS.Command.execute/2` 把已解析的 command context 传给 `action` callback；context 中的 `target` 是调用方声明的
领域资源，canonical resource 仍由领域 Gate 在锁内解析。action context 包含
`actor/command_id/target/params/operation_ref`：前四项来自已解析命令，`operation_ref` 由
Receipt 在 claim 事务中生成并传入，只供服务端执行链使用。`action` 返回
`{:ok, %Confirmation{}} | {:error, reason}`；codec 只允许保存稳定的 Confirmation JSON。结果 projection
不在 Receipt transaction 内运行，由领域 owner 在 execute 成功后调用 result builder。异常继续按 Elixir
异常语义向外传播，不转换成领域错误。

回执事务从登记命令到提交共用一套期限。外层事务的超时参数为 30 秒。开启事务后，Runner 用一次数据库调用设置事务局部的 `lock_timeout = 4s` 和 `statement_timeout = 30s`，随后直接插入回执。每次等锁最多 4 秒，单条语句最多 30 秒。事务结束后连接恢复原设置，使用同一连接池的后台任务沿用各自的期限。

以点赞为例，新 `commandId` 在业务开始前有三次数据库往返：开启事务、设置期限、插入回执。只有同一发起人的命令 ID 冲突时才读取旧回执并核对意图。相同请求返回原确认结果，意图不同返回冲突。若第一次请求仍未提交，第二次可能在唯一键上等待；锁等待或语句执行超时返回 `command_resolution_pending`，客户端可用原 ID 重试。[回执事务](../../backend/api/lib/groupher_server/cms/command/receipt/runner.ex) · [回执登记和冲突恢复](../../backend/api/lib/groupher_server/cms/command/receipt/store.ex)

已完成重试不是调用方需要处理的 replay-status 分支。领域 owner 提供版本化 Confirmation codec，
`CMS.Command` 只保存和取回 opaque JSON。面向领域 Command 作者的 API 使用 `action` 与
`confirmation: Confirmation`：只有首次分支调用 `action`，恢复分支只 decode 已保存 Confirmation。
不使用容易被理解为事务补偿或失败修复的
`recovery`，也不暴露容易被误读为第三个顺序步骤的 `after_commit` callback。必须送达的 effect
由 `action` 同事务写入 Outbox，提交后异步消费。

Action 只通过领域 `Effects` 登记事务内 intent，不直接执行外部副作用。写入、投递、消费幂等及
`NoExternalEffectsInCommands` 静态护栏见 [Outbox 合同](./cms-outbox.md#3-写入合同)。

### 服务端 Receipt 与 Browser Receipt 的边界

本文中的 `Receipt` 默认指服务端 `cms.command_receipts`：它记录 command identity、受控 intent params
和已确认结果引用，服务端据此决定执行还是恢复。它不应作为领域结果字段暴露给 GraphQL。

前端另有独立的 Browser Receipt（见
[Optimistic Read Your Writes](../migrations/tanstack/optimistic-read-your-writes.md)）：它保存
短期的 canonical result 或 projection，用于 optimistic mutation 后跨刷新继续显示用户刚刚完成的
写入，并在 Query cache 可用时收敛。Browser Receipt 以 `commandId` 作为客户端幂等键，首次响应和
服务端恢复响应都走同一条写入/reconcile 路径；它绝不能读取或判断 `commandReplayed`。

因此，本次 Command 重构只删除服务端恢复状态的 GraphQL 字段和前端条件分支，不删除 Browser
Receipt、reconcile hook、account cleanup 或相关测试。`viewReceipt` 是浏览事件去重的第三种机制，
也不属于 Command Receipt。

## 6. API 形态约束

GraphQL/resolver 不构造 Command request。具体领域 Command 负责构造 `%CMS.Command{}`，可以共享
Receipt 算法，但公共业务入口必须表达真实差异。
Receipt 内部的 target 也不是 Artiment 专属字段：已存在实体可能是 Post、Blog、Changelog、Doc、Comment
或 Community；create、restore、DocTree 和 batch command 则使用 owner 或领域 scope。Article create
执行前没有 Article id，Trash restore 的 item ref 也可能只存在于业务 input。因此 `artiment_type/id`
不能作为所有 command 的通用身份；领域入口负责提供真实资源或 scope，Receipt Store 只保存统一的
`resource_type/resource_id` 索引。
以下示例冻结当前合同：`%CMS.Command{}` 只承载 command identity；`action/confirmation` 必须在同一个
`CMS.Command.execute/2` 调用中成对出现。`update_user/create_user` 构造器和公开
`resolve_command_id` 不属于当前 API。

### 6.1 更新已存在实体：Comment Update

调用方已经持有 `%Comment{}`，不能再次传 `"comment"` 和 `comment.id`：

```elixir
command = %Command{
  actor: actor,
  command_id: command_id,
  operation: :comment_update,
  target: comment,
  params: body
}

CMS.Command.execute(command,
  action: fn %{actor: actor, target: comment, params: body} ->
    Gate.Access.with_check(actor, :edit, comment, fn canonical, article ->
      with {:ok, updated} <- Comments.update(canonical, article, body) do
        {:ok, %CommentConfirmation{comment_id: updated.id}}
      end
    end)
  end,
  confirmation: CommentConfirmation
)
```

以上仅冻结信息形状，不冻结最终 Elixir 语法。最终 API 必须满足：

- 从 `target` 派生 receipt 资源身份；
- 首次成功保存 Comment 稳定引用；
- 首次和重试都取得 typed Confirmation，由领域 owner 在提交后构造同一产品结果；
- 调用方看不到 Receipt、result key、payload 或 replay。

### 6.2 创建实体：Article Create

创建前没有 `%Article{}`。API 应明确表达 create，而不是伪造 `article_collection` target：

```elixir
command = %Command{
  actor: actor,
  command_id: command_id,
  operation: :article_create,
  target: {:article, community.id},
  params: attrs
}

CMS.Command.execute(command,
  action: fn %{actor: actor, params: attrs} ->
    with {:ok, article} <- Articles.create(community, :post, attrs, actor, []) do
      {:ok, %RevisionConfirmation{article_id: article.id}}
    end
  end,
  confirmation: RevisionConfirmation
)
```

Command identity 由 actor、commandId、固定 command、真实 owner 和业务 input 绑定；成功后
Receipt 保存 typed Confirmation，领域 result builder 在提交后按 immutable revision anchor 构造 ArticleView。

### 6.3 成功后输入资源消失：Trash Restore

恢复成功会删除 Trash membership。响应丢失后的重试不能要求再次加载已经不存在的 Trash item：

```text
首次请求：stable trash ref -> restore -> save restored Article ref
重复请求：same commandId -> decode Confirmation -> domain result builder
```

这类差异由 `Articles.Commands.Trash` 与 `CMS.Command` 的专用组合处理。逻辑 scope tuple 只允许
出现在领域 Command 内部构造的 `%Command{target: ...}`，不得暴露为 GraphQL 参数。

### 6.4 无法重读当次结果：DocTree payload

部分 DocTree mutation 的 node、affected nodes 和 revision 无法从当前数据库状态精确重建。
DocTree owner 可以返回最小、版本化、JSON-safe result payload：

```text
DocTree execute
  -> DocTree result codec encode
  -> Receipt stores opaque payload
  -> first/retry both decode through the same owner codec
  -> same DocTree result
```

Confirmation 的内容限制与结果构造规则见
[Result builder 与 projection](./cms-command-confirmation.md#7-result-builder-与-projection)。

## 7. FrontDesk 与结果恢复

FrontDesk 负责查询时刻的 current projection；命令结果由领域 owner 在事务提交后构造：

```text
new execution -> Confirmation --+
                                +-> domain result builder -> canonical result
completed retry -> Confirmation +
```

结果锚点、可见性与无法恢复时的处理统一见
[Confirmation 的结果构造规则](./cms-command-confirmation.md#7-result-builder-与-projection)和
[恢复错误语义](./cms-command-confirmation.md#5-claim-与冲突语义)。

## 8. Retention

服务端 Receipt 的保留窗口、过期语义和清理索引以
[Confirmation 的两段 retention](./cms-command-confirmation.md#6-两段-retention)为准；
协议版本演进与发布顺序见其 [Schema version 与发布](./cms-command-confirmation.md#9-schema-version-与发布)。
服务端 Receipt 与前端 Browser Receipt 的有效期属于不同合同，不能相互替代。
