# Subs S0.1 社区订阅入口与 E0.A 核查用例

基线 `fbffa5c2c8ac2827debabccf12e3b3d112804fec`。本页记录源码观察、隔离实测、切换条件和复验步骤。源码链接按模块定位，基线行为以该提交为准。按 [Subs 迁移](subs.md#s0-盘点与产品边界) 与 [业务场景](business-scenarios.md#互动与基线) 交付。07 负责 E0.A 切换，08 负责关系及投影对账。E0 清单取 `git show ab02bf743:docs/migrations/event-hub-inventory.json` 第 579～630 行。正式执行前核对实际施工 SHA、加载模块和环境。

## 隐式写入与切换范围

| E0 项                          | 生产者、授权条件与事务                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | 07 切换点及复验                                                                                                                      |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| comment.created.subscribe      | [评论 Outbox](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/outbox/workflow/comment.ex) 消费时按社区登记子任务。父事件重试可能再次进入此分支。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | 取消订阅入队。复验评论可见性、作者通知及其他子效果，核对父事件重放。                                                                 |
| comment.post_created.subscribe | [PostCreated](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/comments/post_created.ex) 以公开 Gate、文章、评论、作者、绑定社区及 visible 复核后入队。                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | 去掉专属查询与入队。保留其他效果的授权检查。覆盖发布后隐藏、解绑和迟到执行。                                                         |
| interaction.subscribe          | [通知组](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex) 在事务内汇总订阅对并批写。来源含[评论](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)、[表情](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)、[多人点赞](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)及[本人和普通点赞](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)。 | 移除订阅收集、批写及专属结果，保留通知、统计、领取与确认。按 InteractionConsume 的通知组回滚与重投核对，另查实际 B0 版本的批量路径。 |

前两项经 [Jobs.Workflow](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/jobs/workflow.ex) 进入 [Jobs.Comments](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/jobs/comments.ex)。[队列配置](../../backend/api/lib/groupher_server/jobs/config.ex) 指向 default，最多 3 次尝试。参数为 type=subscribe_community、version=1、payload.community_id 和 payload.actor_id。子任务经 [Comments.Effects](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/comments/effects.ex) 发出事件，[SubscribeCommunity](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/events/subscribe_community.ex) 还接受 Community 或 Comment 目标。两条来源共享子任务格式，无法从参数还原原 Binding 或区分父路径。E0 的社区与操作者组合只用于对账，不能据此合并任务或推断用户同意。

## 主动、默认与 Setup 边界

| 入口与责任方                | 基线行为                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | 批次与断言                                                                                                                                                                                                                                                                  |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| GraphQL、CMS                | [mutation](../../backend/api/lib/groupher_server_web/schema/cms/mutations/operation.ex) 需登录、community 和 commandId。[resolver](../../backend/api/lib/groupher_server_web/resolvers/cms/communities.ex) 用当前用户，经 [CMS](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms.ex) 进入 [Subscribe](../../backend/api/lib/groupher_server/cms/communities/subscriptions/commands/subscribe.ex) 或 [Unsubscribe](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/communities/subscriptions/commands/unsubscribe.ex)。事务内校验 read Gate，写关系和投影并确认 Receipt，展示阶段刷新用户缓存。 | E0.A 保留，S2 迁移。相同命令重放核对确认与写入次数。新命令重复订阅走冲突忽略，仍需核对投影写入。新命令退订缺失关系返回 community subscription not found。                                                                                                                   |
| Accounts 会话、CMS 默认社区 | [SessionState.bootstrap](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/accounts/profiles/session_state.ex) 尝试默认订阅并忽略结果。[Setup](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/communities/subscriptions/setup.ex) 查找 home 并跳过既有关系。基线命令和 Setup 都禁止退订 home。                                                                                                                                                                                                                                                                                                     | 按 contract-decisions.md 第 5 条追加 S0、E0 清单。B0/B2 固定会话预热，单列 Home 变化。[#678](https://github.com/groupher/groupher/pull/678) 已纳入取消 Home 退订限制，S2 复验读者与主动撤销。无主动选项时零订阅，禁止会话写入、计数增长、渠道授权及历史补发。旧关系不迁移。 |
| CMS Setup、测试与种子       | [Setup](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/communities/subscriptions/setup.ex) 自管事务，锁社区后更新关系和投影。直接调用未见命令 Gate 或 Receipt。单项 ifnot 先查关系，批量按精确组合预查后逐对处理，首个错误停止。                                                                                                                                                                                                                                                                                                                                                                                                                                    | E0.A 只切断隐式调用。S2 核对受控调用，S6 清理旧入口。直接退订缺失关系须测实际返回及投影，不能套用命令语义。批量独立调用和通知组外层事务分别测回滚。                                                                                                                         |

[Persist](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/communities/subscriptions/persist.ex) 在 [cms.communities_subscribers](../../backend/api/lib/groupher_server/cms/model/community_subscriber.ex) 按用户与社区插入或删除。历史行缺乏主动选择和渠道证明。切换时保留现存关系，禁止按旧任务参数反向删除。

## 读取与投影对账

| 责任方         | 读取依据与待验差异                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CMS            | [Count](../../backend/api/lib/groupher_server/cms/communities/count.ex) 更新去重后的 meta.subscribed_user_ids 和 subscribers_count。[社区 viewer](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/communities.ex) 从成员 ID 判定，[Subscriptions.Query](../../backend/api/lib/groupher_server/cms/communities/subscriptions/query.ex) 查关系。S2 写后本人状态以关系为准，单独记录投影追平时间。 |
| CMS 订阅者分页 | [resolver](../../backend/api/lib/groupher_server_web/resolvers/cms/communities.ex) 传入 Pagi、filter 与可选 viewer。[分页](../../backend/api/lib/groupher_server/cms/communities/subscribers/query.ex) 按关系筛用户，以 User.inserted_at 和 id 排序。核对匿名、本人和其他用户的授权范围、翻页及关注标记。                                                                                                                                                              |
| Accounts       | [资料重建](../../backend/api/lib/groupher_server/accounts/profiles/persist.ex) 从关系重算 subscribed_communities_count 和 subscribed_communities_ids。[个人分页](../../backend/api/lib/groupher_server/accounts/profiles/list.ex) 按关系查社区。核对默认推荐和实际订阅列表各自来源。                                                                                                                                                                                   |
| 前端           | [页面查询](../../frontend/core/schemas/pages/community.ts) 读取人数和登录态字段。[公共 Query](../../frontend/core/query/community.ts) 在初始化、刷新及 patch 时剔除 viewerHasSubscribed，缓存有效期 60 秒。两人同社区交替读取，检查公共缓存和个人状态隔离。                                                                                                                                                                                                            |

## Home、前端和维护入口

| 责任方与源码         | 当前路径和切换核查                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Accounts 会话与推荐  | [会话 resolver](../../backend/api/lib/groupher_server_web/resolvers/accounts/sessions.ex) 对有效用户调用 Accounts.session_state。[账户查询](../../backend/api/lib/groupher_server_web/schema/account/account_queries.ex) 分开提供 sessionState、subscribedCommunities、defaultCommunitySuggestions。[默认推荐](../../backend/api/lib/groupher_server/accounts/profiles/list.ex) 从公开社区查询独立追加 Home。保留推荐、可见性、isValid、user 和 delegationSubject。实际订阅列表只按关系取数。 |
| 前端账户             | [账户 Provider](../../frontend/core/stores/account/provider.tsx) 使用 [SessionState](../../frontend/core/schemas/pages/user.ts)，[Passport](../../frontend/core/schemas/pages/passport.ts) 也读取订阅计数。[PagedSubscribedCommunities](../../frontend/core/schemas/pages/community.ts) 按 login 读取。核查登录、刷新、换号后用户和计数，区分个人列表与推荐。                                                                                                                                 |
| 前端社区             | [路由](../../frontend/community/src/routes/$community/route.tsx) 以 slug 加载社区，[服务端](../../frontend/community/src/server/community.ts) 和[浏览器](../../frontend/core/query/communitySource.ts) 均传 userHasLogin=false。[默认链接](../../frontend/core/constant/route.ts) 直接指向 Home。核对无订阅时仍可按原权限访问。CommunityDigest 三种布局的简介、页面文档及 mutation 目录未定位主动写调用。S2 前从真实操作捕获请求及个人状态刷新入口，若无入口记录缺口。                        |
| CMS Seed             | [Communities.mock](../../backend/api/lib/groupher_server/cms/seeds/communities.ex) 经 [Domain](../../backend/api/lib/groupher_server/cms/seeds/domain.ex) 创建内置社区，普通类型走 [Helper.insert_community](../../backend/api/lib/groupher_server/cms/seeds/helper.ex)。[LiteHome](../../backend/api/lib/groupher_server/cms/seeds/lite_home.ex) 事务内配置社区与内容，提交后处理壁纸。创建社区、作者或管理员不能推导订阅。首建、重跑、reset 分别核对关系增量。                              |
| Accounts 维护        | [UpdateSubscribeState](../../backend/api/lib/groupher_server/accounts/profiles/commands/update_subscribe_state.ex) 调 Persist 重建，锁用户后按现存关系与社区连接计算数量和 ID。用受控错误投影执行两次，核对关系与社区投影无变化、资料收敛。S2 核查重建来源，S6 核对旧调用。                                                                                                                                                                                                                   |
| CMS 生命周期         | [请求销毁](../../backend/api/lib/groupher_server/cms/communities/lifecycle.ex) 与[最终销毁](../../backend/api/lib/groupher_server/cms/communities/lifecycle.ex) 分开。终态事务显式清理历史和管理员，未见订阅清理。分别核对宽限期、取消、终态的关系、可读范围、待发资格和账户投影。不得用 Seed 物理删除推断生产行为。                                                                                                                                                                          |
| Seed 删除与 Accounts | [CleanUp](../../backend/api/lib/groupher_server/cms/seeds/clean_up.ex) 和 LiteHome reset 调 [FullCommunity.delete](../../backend/api/lib/groupher_server/cms/seeds/full_community.ex)，生命周期转换后物理删除。显式清理列表未见订阅或资料重建。待核对实际外键动作及失败回滚。[用户物理删除守卫](../../backend/api/test/groupher_server/accounts/physical_delete_guard_test.exs) 拒绝删除，不能以删用户清理订阅。                                                                              |

**Home 切换**。[账户测试](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/test/groupher_server_web/query/accounts/account_test.exs) 明确要求会话创建 Home 关系。切换时改为零新增，保留同文件的默认推荐、登录、匿名和无效令牌断言。基线 Subscribe 允许按 read Gate 订阅 Home，Unsubscribe 却按 slug 拒绝。#678 候选移除命令和 Setup 的限制，主动退订仍校验 read Gate。S2 验证主动选项可全部撤销，导航和访问仍按原规则。

## 07 准入证据

在 be00 独立测试库，使用 SQL Sandbox、手动 Oban 和本地 Req.Test 缓存桩。普通 test 环境跳过入队，故样本仅在测试进程内将应用环境设为 test_jobs，手动执行父任务与子任务。无真实外发。每例独立夹具，事务结束回滚。观察结果只描述该基线。

- Blog 评论产生 comment.created，Post 评论产生 comment.post_created。分别执行父任务两次，均只登记一条 available 子任务。两条路径的队列、版本与参数一致。各自执行子任务两次，关系、社区人数和用户资料计数均为 1。Post 首次未配置缓存桩时返回 cloudflare_not_configured。[PostCreated](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/lib/groupher_server/cms/comments/post_created.ex) 先提交投影再清缓存，故失败父任务也须核对子任务。改用本地桩后两路均通过。
- Post 点赞通知组首次消费后作者 Notice 存在，订阅关系及双方投影各增一，第二次消费为空。另以主动订阅者点赞，原关系身份、人数、资料和直接通知均保留。切换时同步处理[点赞测试](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/test/groupher_server/cms/interactions/post_upvote_delivery_test.exs)、[镜像评论测试](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/test/groupher_server/cms/interactions/comment_outbox_context_test.exs)和[专属任务测试](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/test/groupher_server/jobs/comments_test.exs)中的旧预期。
- Home 初次会话建立关系，两次会话均有效，人数和资料计数保持 1。批量输入四对，其中一对已存在、另一对重复，最终 X、Y 各有 2、1 人，重放只读。物理删除社区后关系消失，用户资料仍有旧 ID，显式重建才清除。与[级联外键](../../backend/api/priv/repo/migrations/20180411032348_create_communities_subscribers.exs)一致。禁止靠反删旧关系清除隐式来源。
- [列表 viewer](../../backend/api/lib/groupher_server/cms/communities/query.ex) 读取用户 meta.subscribed_communities_ids，详情读取社区投影。另有 [Accounts Dataloader](../../backend/api/lib/groupher_server/accounts/query/dataloader.ex) 按关系过滤。[Seed 清理](../../backend/api/dev/seed/cleanup/run.ex) 经 [members_outside?](../../backend/api/lib/groupher_server/cms/communities/query.ex) 查外部管理员及订阅者，迁移时保持外部成员保护。
- 前端源码中订阅写调用定位到 [E2E 直接 GraphQL](../../frontend/e2e/scenarios/community/post/detail-ssr.live.spec.ts)，未定位产品按钮或退订调用。[Workspace 账户](../../frontend/workspace/src/server/account.ts) 剔除订阅计数。S2 接入前确认界面责任方和写后个人状态刷新方式。

### SQL 单次取样

采用 SqlCapture，单位微秒。SQL 计 SELECT、INSERT、UPDATE、DELETE、WITH，排除事务控制语句。行数为采集器累计返回行数，墙钟含应用处理。样本包含冷启动及本机调度开销，仅用于识别写入口和重放差异。

| 操作            | SQL | SELECT | 行数 | 查询耗时 |   墙钟 |
| --------------- | --: | -----: | ---: | -------: | -----: |
| GraphQL 订阅    |  28 |     19 |   25 |    22419 | 870024 |
| 订阅重放        |  12 |     10 |   11 |     7022 |  10433 |
| GraphQL 退订    |  28 |     20 |   24 |    18553 |  24523 |
| 退订重放        |  12 |     10 |   11 |    26101 |  29014 |
| Blog 评论父任务 |   8 |      5 |    8 |    12864 |  31728 |
| Post 评论父任务 |  25 |     15 |   20 |   363272 | 810164 |
| Post 子任务     |  15 |      9 |   14 |    47184 |  68383 |
| 子任务重放      |   3 |      3 |    3 |    14512 |  15401 |
| 点赞通知组      |  32 |     18 |   28 |   279993 | 473240 |
| Home 首次会话   |  14 |      8 |   13 |    16540 |  23634 |
| Home 再次会话   |   2 |      2 |    2 |      392 |    683 |
| Setup 单次订阅  |  10 |      5 |   11 |    34627 |  39561 |
| 批量四对        |  26 |     15 |   25 |    36541 |  44437 |
| 批量重放        |   1 |      1 |    4 |      186 |    541 |
| Seed 删除       |  72 |     24 |   35 |   639078 | 773565 |
| 资料重建        |   4 |      2 |    4 |     2492 |   3234 |

[原生回归](../../backend/api/test/groupher_server_web/mutation/cms/community_subscription_test.exs) 覆盖主动增删、同命令确认、重放无关系和投影写入、详情和列表、订阅者分页、另一身份及点赞通知。独立测试库迁移后在 backend/api 执行：

```bash
SCENARIO_SQL_ATTRIBUTION=1 MIX_ENV=test mix test --seed 8 test/groupher_server_web/mutation/cms/community_subscription_test.exs
```

同批定向测试 38 项通过，51 项按行号过滤。另以临时原生探针执行两条评论、点赞、批量、会话及删除重建，5 项通过。以下步骤用于切换后复验。

## 复验用例

在授权的隔离环境使用独立样本。每例记录社区 X、镜像 Y、作者 A、操作者 B 和已主动订阅的 C。B 初始未订阅 X、Y。先完成会话预热，分别留存 Home、X、Y 和三人快照。每次操作后、后台排空后和重放后重新读取关系、人数、成员 ID、资料、分页、viewer、消息与外发记录。对比同一夹具的 B0 和 B2，固定队列资源和其他效果。浏览器使用 /home/xx。

1. **主动正对照**。以 B 登录执行以下请求，变量 c 为可读非 Home 社区，id 为新 UUID。相同变量重放，再换 id 重复订阅。将字段改为 unsubscribeCommunity 并使用新 id，重放后再用另一 id 退订。首增和首删各改变一份关系及对应投影，重放无二次变化，最后一次返回缺失错误。匿名、无读权及事务中途失败均核对无新增关系或投影变化。另用 C 确认 B 的操作不改变 C。mutation 只取 slug，确认后用同一登录身份执行独立详情查询。命令结果通过内部读取重载社区，未计算当前 viewer 状态。以详情返回的 viewerHasSubscribed 与 subscribersCount 核对增删和重放。

   ```graphql
   mutation SubscribeCommunity($c: String!, $id: ID!) {
     subscribeCommunity(community: $c, commandId: $id) {
       slug
     }
   }
   ```

   详情查询的 slug 取返回的社区标识。订阅后 B 为 true，退订后为 false。C 的订阅状态保持不变，人数只随 B 的首次增删各变化一次。

   ```graphql
   query Community($slug: String!) {
     community(slug: $slug) {
       subscribersCount
       viewerHasSubscribed
     }
   }
   ```

2. **Home 与 Setup**。分别用缺少 home、已有 home 但无关系、已有关系三份夹具执行两次 bootstrap。基线记录首次写入及重复调用差值，切换后两次均零新增。对已有关系分别走命令和 Setup 退订，基线均拒绝。#678 候选按普通社区语义验证撤销及再次登录无新增。S2 用主动选择再取消最后一项验证人数回落、导航保留及无补发。批量输入重复的 X/B、已有 X/C、缺失 Y/C，核对组合过滤。注入末项失败，记录独立调用和通知组事务各自提交范围。
3. **互动**。执行 INT-01/02/06，补本人点赞、多人同组、评论点赞与表情。按 [上下文测试](https://github.com/groupher/groupher/blob/fbffa5c2c8ac2827debabccf12e3b3d112804fec/backend/api/test/groupher_server/cms/interactions/comment_outbox_context_test.exs) 在 Y 操作 X 的镜像评论，另测消费前删除 Y。基线测试要求 Y 有关系，B2 改为 X、Y 均无新增，保留原事件 community_ref、完成或终止状态及禁止改投 X 的断言。
4. **评论**。执行 CMT-01/02，分别覆盖两条父路径。暂停子任务后隐藏评论或解除原绑定，记录基线迟到效果。B2 断言无专属子任务、无隐式关系、人数或资料增量及订阅外发。07 在 #678 候选中实测，普通评论与回复完成创建、投影和回复消费后均未观察到对应 Notice，显式触发直接事件后各有一条。自动通知留待后续消息接入按 CMT-01/02 验收，届时核对作者或被回复者、定位与未读。对已订阅 C 重复操作，原关系保持。
5. **在途与恢复**。先停止专属生产并记录水位，按父事件、通知组及子任务分别核对待执行、运行、重试、失败隔离与人工恢复。保留任务 ID、参数版本、状态、尝试次数和处置结果。运行中的任务须确认终态，旧专属任务按授权终止并留证。混合父工作在新逻辑下重放，确认不再生成订阅意图。复核零在途及无旧入口后才移除专属 worker、事件路由和批量调用。不得清空共享队列。

6. **删除与重建**。让 B 同时订阅 X、Y，记录旧 X ID。分别执行销毁申请后取消、最终销毁和独立 Seed reset。物理删除前保存受影响用户清单，查外键删除动作，记录删除成功或事务回滚。成功后复核旧 ID、分页、资料 ID 和计数、缓存及 Y 关系。重建同 slug 后核对新 ID 无继承关系。若资料仍含旧 ID，先留证再单独验证重建，区分自动清理与人工修复。

以下仅用于后续隔离核查，绑定样本 ID 和实际 worker 全名。按状态汇总后另核对逐项处置，未知版本单列。

```sql
SELECT conname, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'cms.communities_subscribers'::regclass AND contype = 'f';

SELECT community_id, user_id, count(*) AS rows_per_pair
FROM cms.communities_subscribers
WHERE community_id = ANY($1::bigint[]) AND user_id = ANY($2::bigint[])
GROUP BY community_id, user_id;

SELECT state, args->>'version' AS version, count(*) AS jobs, min(inserted_at) AS oldest
FROM oban_jobs
WHERE worker = $1 AND args->>'type' = 'subscribe_community'
GROUP BY state, args->>'version';
```

## 放行前补证

- 08 按入口记录前台、后台和重放的 SQL 指纹、次数、行数、锁等待、事务耗时、最老积压和排空时间。对照 [Setup 测试](../../backend/api/test/groupher_server/cms/communities/subscribe/subscribe_test.exs) 与真实 GraphQL 回读，补独立命令、并发、缓存及资料核查。
- 07 补实际加载版本的生产者、恢复入口和在途明细。08 以 [GraphQL 增删测试](../../backend/api/test/groupher_server_web/mutation/cms/crud_test.exs)、[分页测试](../../backend/api/test/groupher_server/cms/communities/pagi_test.exs) 和 [公共缓存测试](../../frontend/core/query/community.test.ts) 为起点，补前端写调用、分页权限、完整 Seed 与维护调用方及删除实测。未分类写入口先登记责任方与批次，再决定切换。
- S0.1 已提供隔离基线。07 结合 B0 与 E0 清单核对实际在途及恢复入口，按 B2 同负载验证切换。隔离样本未测生产积压、锁等待、真实外发或浏览器交互。
