# A0.3 数据合同与消费者确认

状态：A0合同v1冻结，用于本次可行性决策与后续批次交接，不是上线批准。冻结依据见 [冻结登记](evidence/contract-freeze-v1.json)。性能验收以05-comparison及冻结预算为准；恢复预算失败等负面结果不改变已明确的数据/确认合同。下列是目标行为，不能表述为当前产品能力；简化原型不等于最终物理模型，也没有验证全部正式载荷与消费者成本。

## 关系与命令

| 数据 | 键、字段及约束 | 事务与冲突行为 |
| --- | --- | --- |
| ArticleUpvote / CommentUpvote | 目标真实 FK、user_id；目标与用户唯一；撤销 DELETE RETURNING 原 fact_id | Gate 条件下 INSERT ON CONFLICT DO NOTHING / DELETE；零行区分已符合期望与准入失败。最终原型不保留 active=false 墓碑关系 |
| Emotion Fact | 目标、user_id、非空 emotion 唯一；固定操作不可借表情名绕过 | 同一用户不同 emotion 是不同事实；只对本次有效变化产事件 |
| Collection Fact | 规范 Article、user_id 唯一；收藏夹关联独立 | 移动收藏夹不重复发 add；实际关系移除才发 remove；私人字段不发布 |
| Receipt | 沿用 initiator_type、initiator_key、command_id 唯一；intent、operation_ref、confirmation 和现行过期/未决字段 | 原 claim 分支 recovery 先于过载判断；new 在 Fact 前检查本地过载状态，拒绝时回滚认领，不留空回执 |

锁顺序：现行身份和目标定位 → 最外层事务 → Receipt 认领 → Gate/Binding 保护 → 本人 Fact 唯一键/事实行 → InteractionEvent → Receipt finalize → 提交。保留现行 Command 日志可靠性合同，不因实验自行移出事务。同步事务不锁目标级 Stats、Preview、Analysis 或合并待办。

并发例：甲乙不同用户同篇文章，各自锁本人关系，均不争抢共享统计行。同一用户先后 add/remove 以数据库事实变更线性化；重叠操作允许任一合法顺序，Receipt 必须准确记录各次 CHANGED/UNCHANGED，不用 commandId 字典序充当业务顺序。真实 GraphQL 的物理 INSERT/DELETE 并发已补证，见 A0.4-a；原 active 行实验单独仍不足以证明该合同。

## 唯一业务事件

`InteractionEvent` 为单份 Outbox 载荷，字段为：

```text
id UUID PK
operation_ref UUID NOT NULL
suboperation_ref TEXT NOT NULL
target_type TEXT NOT NULL          # article / comment
stable_target_ref TEXT NOT NULL    # Article规范UUID文本；Comment规范十进制ID，与target_type共同定位
article_thread TEXT NOT NULL       # 实际Article或Comment父文章的thread，受理时冻结
article_ref UUID NULL              # Comment 的历史父目标依据
binding_ref BIGINT NULL
community_ref BIGINT NULL
type TEXT NOT NULL                 # upvote / emotion / collect / maintenance
emotion TEXT NOT NULL              # 固定互动为明确的空维度标签 fixed
action TEXT NOT NULL               # add / remove / reconcile / terminate
fact_ref TEXT NOT NULL             # 普通变化为Fact类别/真实主键；范围维护为明确的scope/规范目标
identity_ref BIGINT NULL           # 当前user_id引用；脱离时清除，不放入不可删除去重键
author_user_ref BIGINT NULL        # 受理时作者对应user_id；不是Author表主键
rule_version INTEGER NOT NULL      # 已选择的订阅/奖励/通知规则版本
identity_erased_at UTC timestamptz NULL
occurred_at UTC timestamptz NOT NULL
payload_version INTEGER NOT NULL
wakeup_pending BOOLEAN NOT NULL
available_at UTC timestamptz NOT NULL
UNIQUE(operation_ref, suboperation_ref)
```

suboperation_ref 由规范目标、互动类型、表情、动作与原关系身份/必要序号生成，不可使用可空列拼唯一约束。相同键不同业务内容必须报冲突并保留失败依据，不允许 ON CONFLICT 后无条件视为成功。

这里按实际模型类型定稿：Article 主键为 UUID，Comment、User、ArticleBinding、Community 及现行 Fact 主键为整数；不能将其统一假设为 UUID。规范目标键为 `(target_type,stable_target_ref)`，Article 使用小写标准 UUID 文本，Comment 使用无前导零的十进制主键文本，只在类型校验后从真实主键生成，不保存备用别名。`fact_ref` 例如 `article_upvote/123`、`comment_emotion/456`，类别白名单与不可复用的原 Fact 主键一起确定，不含用户 ID；撤销保存 DELETE RETURNING 的原身份。历史引用不通过 CASCADE 丢弃；当前身份关联清除后不得从载荷或日志反向恢复用户。内容身份禁止重用，手工维护也不得复用已有删除凭证的目标键。

`article_thread` 从已授权真实目标读取，不从外部字符串推测，保证删除后仍有历史类型依据。对整目标 reconcile/terminate，使用 `type=maintenance` 与 `fact_ref=scope/<target_type>/<stable_target_ref>`，不捏造一条用户Fact；其稳定operation_ref和scope一起构成子操作身份，仍不产生用户动作通知/奖励。逐关系维护则保留原Fact身份。普通add/remove不得使用scope标记绕过事实唯一性。

作者受益人/主通知接收人由 `author_user_ref` 与 `rule_version` 冻结，不在消费时改配给新作者。身份脱离可清除 actor/author 引用并登记 identity_erased_at；不可变的事件去重核心不含这些可擦除身份。重试不得用原始载荷恢复已擦除字段；若必要身份已擦除，消费者按终止/重建合同确认，不默认为一次新的有效动作。当前隔离 G4 使用精简 payload，未测得完整正式载荷的最终存储/序列化成本，不能把该原型成本宣称为全字段全消费者成本。

同一次加赞后撤赞是两份事件；重放同一命令是零份新增事件。批量维护使用稳定维护 operation_ref 与原关系身份，失败重试不重复产效果。Fact 与事件任一写入失败则最外层事务回滚。事件 ID 的顺序不代表提交顺序，派发通过 pending 标记发现，不依赖最大 ID 水位。

## 订阅与确认单位

| 消费者 | 输入与待办 | 确认单位 | 可靠交接后仍需完成的工作 |
| --- | --- | --- | --- |
| Stats | 逐事件待办保留受影响用户；按目标/type/emotion 运行时组批 | 本目标本批选中 event_id 集合 | Bitmap、Count、revision、发布凭证和发布事件原子提交 |
| Preview | 目标列表合并待办 | 捕获的 requested=G | 当前有效成员列表与独立 revision；即使列表未变也结清 G |
| Analysis | 逐事件待办 | 唯一事件或原子聚合组 | 动作、净值、参与身份、迟到修正意图同事务入账 |
| Ticket | 按 Ticket 与当前来源范围合并 | 本次目标代次 | 当前可见人数、来源变化和发布失效；不取历史参与人数 |
| Achievement | 事件、受益人、规则待办 | 三元唯一入账键 | 有效 Post add 按既定规则计入；remove/维护不伪造新增奖励 |
| Notification | 事件展开成收件人/渠道子项 | event_id、recipient_ref、channel | 解析清单可靠保存后才确认展开，实际投递逐项确认 |
| Search | 资源/索引范围合并待办 | 文档期望版本与内容 | 远端拒旧版本或可靠周期对账，不能只看本地任务完成 |
| Cache | 去重的资源/标签范围 | 提供方确认的范围 | 删除可重试；回填须原子比较范围代次 |

Report 使用既有审核合同，不产生公共 Stats/成员名单。Comment 订阅者按原业务效果独立登记，不能自动沿用 Post 的 Ticket、成就或通知规则。具体类型/动作规则以末尾订阅表和 A0.2 已核对入口为准；不支持的类型隔离失败，不能默默跳过。

## 公共派发及待办

逐事件键为 `(consumer, event_id, subitem_ref)` 唯一；字段含 partition、status、available_at、attempts、generation、lease_until。合并键为 `(consumer, target_type, target_ref, type, emotion, scope_ref)` 唯一，各维度非空；字段含 requested、applied、oldest_pending_at、available_at、attempts、failure_generation、failure_reason、claim_generation、lease_until。

源事件 FOR UPDATE SKIP LOCKED 领取 → 按固定消费者、分区、目标顺序批量登记全部去向 → 清源 pending → 同事务提交。任何去向失败则全部回滚。公共层只处理登记、唤醒、领取、退避和恢复，不解释领域事件。

数量触发按可执行单位计数，时间触发以首个未完成时间为准。持续追加不重置 deadline。公共发现合同选择待办部分索引＋目标游标轮转，不引入独立就绪目标表。两种候选真实 Oban 实验都已完成观察：轮转百万场景结清，就绪表180秒超限；小样本负载次数不同、百万各一轮，不能宣称统计显著的全局吞吐胜负。选择轮转是最小结构及当前恢复风险的工程取舍，依据见 A0.4-b，不是严格3秒可见性预算已通过。当前P3 G4的默认FIFO仍保持原样，其一小时恢复失败另列，不能将公平性原型结果移植为P3已采用轮转。

领取事务短暂锁待办、记 token/G 与租约后提交。领域确认事务重新锁有效待办，校验 token、状态、租约到提交，接管者不能中途夺权。G=10 领取后追加到 12，本次只确认 10，保留最早未完成时间，余下 11/12 自动可调度。新输入不能解除 Failed、重置累计 attempts 或绕过 available_at。重投推进 generation；清理先按固定 consumer/目标顺序锁消费者进度，再取发布凭证与已确认的来源/待办，详见下方已验证锁序。定向重投只取进度行，不先锁源事件后反向等待进度。

## Stats、修复及 Preview

Stats 唯一键为规范目标/type/emotion；目标类别各自使用真实 FK。固定互动与具体表情使用明确非空维度，避免 NULL 唯一语义产生重复行。字段含 roaringbitmap64、count、revision、published_at；count 等于 Bitmap 基数、非负。

字段约束为 `user_ids NOT NULL`、`count BIGINT NOT NULL`、`revision BIGINT NOT NULL CHECK(revision>0)`、`published_at timestamptz NOT NULL`。Stats行只在实际发布事务内形成；从未发布的初始0/revision0属于明确的读取状态，不靠一条伪发布时间的空行冒充已发布。CHECK基数约束不能依靠NULL值绕过。已发布的零人数行仍保留正版本。

范围维护不创建 `type=maintenance` 的Stats行。它按既有独立发布凭证键与当前Fact维度的并集展开重建，保证Stats缺行、某表情已无活跃Fact时仍能修复/清零；每个展开子项独立确认。terminate则登记对应维度的删除下界、终止待办，不让晚到任务重建目标。

`ReactionStats` 采用一个通用模型、两列真实目标 FK：`article_id UUID NULL REFERENCES cms.articles`、`comment_id BIGINT NULL REFERENCES cms.comments`。CHECK 要求恰有一列非空，且与 target_type 一致；公开投影随目标删除，独立凭证不级联。分别建立 `UNIQUE(article_id,type,emotion) WHERE article_id IS NOT NULL` 与 `UNIQUE(comment_id,type,emotion) WHERE comment_id IS NOT NULL`，type/emotion 均 NOT NULL，固定互动使用 `fixed`。type仅upvote/collect/emotion；前两者emotion必须fixed，emotion类型要求非空且不等于fixed；Comment禁止collect。再 CHECK `count >= 0 AND count=rb64_cardinality(user_ids)`。独立发布凭证以规范目标键/type/emotion 为主键，既不依赖已删除的业务 FK，也不新增文章级共享 revision。读取和锁排序都使用同一规范化规则，不能将整数 Comment ID 当 UUID cast。

独立发布凭证以同一目标键唯一，保留 latest_revision、repair_required、deleted 和删除版本下界，不能随 Stats 丢失而消失。Stats Worker 按消费者进度→发布凭证→选中待办/来源→Stats 的顺序加锁；在线重建从同一发布凭证开始；永久删除先取得生命周期保护，再按固定顺序取得相关消费者进度与发布凭证。领取事务如先锁待办，必须在进入发布事务前提交，不能持待办锁反向等待发布凭证。拿锁后再发新 SQL 读取已提交 Fact，禁止复用锁前成员列表。增量按受影响用户当前事实修正集合；身份缺失时交接完整重建，不把空身份误当作无变化。发布 Bitmap/Count、推进凭证、写发布事件、确认选中事件同事务完成。

版本 120 的 Stats 丢失后，读取返回待修复状态而非伪零。持发布凭证重建后至少发布 121。人数不变但成员替换仍推进 revision。Stats 的 revision 只对该目标/type/emotion 有意义，不能给整份搜索文档排序。

Preview 单独锁自己的列表进度，不锁 Stats。领取捕获 G；处理期间追加保留余量。读取当前有效事实生成最近五人，最后无新输入也要由扫描器唤醒。requested==applied 才结清 pending；列表内容未变仍确认本次范围，不能永久保留 pending。

## 外部写入顺序

Search 按远端文档键统一分配版本，标题、互动、可见性与修复都进入同一文档刷新。锁本地进度后读一致最新来源，保存版本与不可变内容，再锁外发送。v7 晚于 v8 到达时远端必须拒 v7；v9 删除后重放 v7/v8 不得复活。提供方若无条件写能力，保留期望状态并持续对账修复，同时所有展示经过当前 Gate。仅检查本地租约不能防远端乱序。

删除键集合具体保存为 `SearchDocumentKey(provider, index_name, document_key, resource_identity, latest_document_revision, deleted)`，`(provider,index_name,document_key)` 唯一，在登记外部写意图的同一事务中先登记键，保留所有已计划、在途及曾发布的 Binding/旧路径键；不能等远端成功才登记。该记录不随 Article/Binding 级联。删除事务在生命周期保护内，按键排序锁对应文档进度，冻结完整键集合并登记 `DeletionDelivery(deletion_id,provider,index_name,document_key,delete_revision,state,attempts,lease_token,last_error)`，唯一键为前四列，初始 pending；之后才删除业务目标。重试使用这份持久键集合，不从已经删除的 Binding 反查。保存删除意图即为可靠接管，远端完成另行确认；源事件清理不能把接管当成远端已删。

这一要求来自当前 `Trash → Repo.delete → enqueue_delete(thread,id) → Indexer.delete_article → current Binding SELECT` 的源码缺口：[证据](evidence/entry-review-cache-delete-keys.json)。以上结构是后续目标合同，尚未在生产实现。远端物理删除会丢失版本下界，旧写可能短暂复建。目标采用下节明确的物理删除＋可靠对账＋当前 Gate 合同，承诺即时公开撤权及最终远端清理，不宣称远端瞬时永不复建。A6.3/A7 必须用真实在途旧写验证该合同；若要求远端严格永不复建，还需受保护删除标记或其他可保持下界的提供方能力，当前适配器未证明这一点。该外部场景留 F11/F24 后续验收，不用本地 G4 成绩替代。

缓存读开始记录范围代次，回填时原子比较或使用带代次的缓存键。隐藏/删除立即撤权；远端失效尚在重试时不记为清理完成。Notification 超时沿用稳定投递键查询提供方回执，结果不明不能盲目重发。

## 永久删除与身份脱离

| 数据/去向 | 删除提交时 | 最终结清依据 |
| --- | --- | --- |
| Fact / Stats / Preview | 撤销访问，持目标互斥登记不可复用删除身份 | 无残留成员、人数与展示；旧领取及修复无法复建 |
| 源事件/待办 | 不级联丢失；保留最小协调身份，清除无关私人字段 | 每个消费者已终止或可靠接管，交接不冒充远端成功 |
| Analysis | 禁止新入账复建目标，登记范围清理 | 文章动作、参与映射、聚合、检查点和修正任务已清理 |
| Search/Cache/Ticket | 立即按当前可见性拒绝展示，可靠登记删除/来源重算 | 远端读回、旧请求重放和来源对账通过 |
| Notification/Achievement | 取消未发送，核对在途回执；已合法入账按规则处理 | 无重复投递、奖励或已删内容公开 |
| 删除凭证 | 保留版本下界 | 覆盖重投、在途请求和旧回填窗口；无法证明无复建可能则保留最小下界 |

账号注销先停止新写并等待在途操作，登记全部受影响目标与覆盖范围，再分页清关系、交接重建与匿名统计依据，最后解除可识别映射。覆盖现存关系、已撤但尚未消费的事件、未派发与已领取待办。Analysis 入账与注销采用账号生命周期→待办代次→报表归属→身份→聚合→进度→确认顺序，旧任务重新检查账号状态，禁止从日志/载荷复建 actor 映射。

Binding 普通解绑不迁移旧社区动作到其他社区；显式合并记录持久归属，入账与合并锁相同归属记录。稳定文章末值不按绑定复制。查询永远按当前 Gate 授权，历史来源不授予现时权限。

## Analysis 修正与前端合并

Analysis 事件入账、小时净值和修正意图同事务；首次计算先登记 calculating_until，迟到事件早于 published/calculating 上界时保留最早 dirty_from 并推进 generation。计算固定有界截止点，发布前锁进度核对 token。修完早段只推进脏范围游标，不能清掉后续失效；正常今天新增不反复作废昨天计算。

修正按相关积压阈值合并，连续冲突有限退避，到最长推迟保留执行份额；无新输入也必须自动唤醒。原型已实测 10 ms 轮询、500 ms 最长推迟和 20/40/80/160/200 ms 配置退避，见 A0.4-c；这些小样本不等于正式资源预算或日/周周期已冻结。查询完整度同时覆盖未派发、未入账、失败项、基准和修正进度，partial/unknown 返回 null，不把缺失写零。

前端私人状态以本命令确认与本账号请求序号合并；公共 Count 与 Bitmap 命中来自同版字段。公共版本相同不能覆盖较新的私人 active。没有完整公共计数+本人命中+私人状态组合时不自行加一；私人补读持续落后时采用有界补读和 TTL，禁止无限追赶。切号后旧响应丢弃，任何 Bitmap、私人身份或事件载荷不进入公共 GraphQL。

## 留存与恢复依据

消费者确认、源载荷可清理、远端效果完成分别记录。源载荷仅在所有必要消费者可靠交接且无需再读取时释放；业务去重凭证不能早于允许重投窗口。未决、可恢复失败、未完成修正或归档依据不足均阻止相关清理。沿主方案的 90 天原事件、13 个月小时与五年日窗口作为待验证保留边界，不把配置值当作存储预算通过证据。

具体默认规则：Receipt沿现行Store的结果24小时、命令身份30天，结果到期仅压缩confirmation，身份期届满才删除；新记录两个过期字段都必填，不引入旧空值兼容分支。InteractionEvent/消费者待办没有“过了Receipt TTL就可删”的规则；未配置消费者最大恢复/重投窗口时自动GC关闭。清理任务必须验证所有需要去向的可靠交接、无Failed/在途不明效果及历史依据已存储，再按目标/consumer进度锁序复查代次。失败项不按年龄抹除；身份脱离仍应及时清私人字段，只保留最小协调依据。Analysis的90天/13个月/五年是粒度保留边界，五年小时原型用于验证修正与查询，不批准线上保留五年小时行。

当前Receipt政策源码为 `cms/command/receipt/store.ex`；完整成本实验已实际调用其压缩/删除。新增字段或载荷的最终保留体积未由简化原型完全覆盖，留存规则冻结不等于存储预算通过。

## 原型参数、选择依据与冻结边界

| 项 | 本次明确选择或实测值 | 证据与判定 |
| --- | --- | --- |
| 公共发现结构 | 待办部分索引＋目标游标轮转；不建独立ready表 | 两种实际Oban候选均已观察，百万就绪表超限保留；不宣称单轮差值是全局最优 |
| Stats批量 | 原型上限500、未满批按首个来源时间200ms触发 | 1/5/10/25/50/100/500全档及96个未满批样本已测；波动不足以选择统一增量/全量切换阈值，正常增量按本批用户当前Fact，修复/身份缺失走全量 |
| Preview | 最早待刷新时间500ms；内容未变仍确认捕获G；最近5人 | 真实追加、低频最后一条、失败隔离已测；不是靠新互动触发最终刷新 |
| 当前P3资源 | 普通池20、后台池2；dispatcher1/stats2/preview1；50ms扫描、单角色唯一Job | 这是冻结采样配置；一小时恢复未达120s，不能当成合格部署参数。队列2不自动代表两个活跃Stats任务 |
| 双Dispatcher公平性 | 两条dispatcher lane、两条Stats lane；20ms恢复扫描 | 独立候选实验已跑，不与P3默认FIFO混写；阶段游标锁会串行该阶段，不能假称并行吞吐已翻倍 |
| 公共租约 | 协议原型10s；领取提交后领域事务校验token/G及租约 | 双领取/过期旧Worker拒绝已测；不是所有生产消费者的租约时长承诺 |
| Analysis消费与修正 | 每次最多500；固定最长合并推迟500ms；20/40/80/160/200ms退避 | 从失败发布结束计时；实际执行还可能晚于配置。默认实验轮询10ms只用于原型，未批准为生产空转预算 |
| Analysis检查点 | 选择168小时周检查点作为本轮设计基线，单段最多重算168小时；24小时对照保留 | 日/周正确性及五年逻辑查询均已测。周检查点行数较少、读取最多回补一周；选择有界工作/存储取舍，不宣称单次时间比率证明更快。可按查询需求在后续独立变更周期 |
| 原始/小时/日保留 | 90天 / 13个月 / 五年，按对应粒度；不可清理项阻止删除 | 当前同结构热冷搬运增加物理分配，未证明压缩；远期预算不能由43,800行密集样本外推 |

这些值把原型复现配置、结构取舍和未达预算分开。当前没有一组已证明满足全部恢复/普通读取/成本门槛的生产参数；最终A0决策可以据此暂缓A1，不为获得绿色结论现场改动冻结P3实现或预算。结构和确认合同的冻结也不宣称A5～A7消费者已实现。

冻结依据覆盖：实际类型/动作订阅、180文件候选归属、20个编译模型、具体Job/维护/删除聚合、完整347FK/72触发器/44列类型取证、提供方官方能力边界、真实Fact并发、前端组合算例，以及批量/调度/保留期成本。先前181FK/19触发器是旧筛选范围，不作为最终全表覆盖数量。未实现或未验证项继续映射后续批次，不把缺测数据填成零；本冻结不要求先实现A5～A7，也不允许以G4性能代替这些验收。

## 与当前提供方适配器的差距

本次读取 `cms/search_artiments/algolia.ex` 发现当前 addObject、partialUpdateObjectNoCreate、deleteObject 请求构造不携带文档版本条件。本文远端拒旧是目标合同，当前尚未落实。后续必须以提供方官方合同和隔离验证决定条件写或周期对账方案；不能把本地 lease/token 当成远端顺序保证。

## 外部 Search 能力核实与删除边界

2026-12-19 核对 Algolia 官方文档：`IncrementSet` 可以对单调整数版本执行条件更新，旧版本或相同版本会使整份 partial update 被忽略；同一版本控制的字段必须一起提供。版本应来自数据库发布凭证，不能使用发送进程的本地时间。[Algolia 并发与版本文档](https://www.algolia.com/doc/guides/sending-and-managing-data/send-and-update-your-data/in-depth/handling-concurrency-with-versioning)

官方批量 API 区分允许创建和 `partialUpdateObjectNoCreate`。因此目前代码中的 NoCreate 能避免缺失记录被该指标请求创建，但本身不能阻止旧指标覆盖新指标，也不能保护其他 addObject writer。[Algolia partial update API](https://www.algolia.com/doc/libraries/sdk/methods/search/partial-update-objects)

目标实现据此明确为：

1. `SearchDocumentProgress(index_ref, object_ref)` 是所有文档字段的唯一版本分配点，含 `desired_revision`、不可变 payload、`desired_deleted`、`acked_revision`、`task_id`、`reconcile_after`、失败代次。标题、可见性、计数和资料刷新均经过此行，不能留下绕过版本的 addObject 写入口。
2. 活记录以同一 partial update 发送完整的版本控制字段和 `documentRevision: {_operation: IncrementSet, value: V}`；不能只为计数分配一个与标题无关的版本。NoCreate 不承担首次建档；首次创建与后续发送也必须受文档协议和对账约束。
3. 物理 deleteObject 会删除远端版本依据。因此“先删 v9，晚到的旧建档 v7”不能仅靠本地租约或 IncrementSet 证明不复活；本次不把该情况记为已通过，也不声称官方提供了条件删除。
4. 若采用物理删除，选用主方案允许的可靠对账合同：本地长期保存不含正文/身份载荷的删除凭证；删除按 task 完成状态确认后仍定期核对远端，发现对象再次出现就重新删除。API 请求成功仅代表入队，必须等任务完成。[Algolia 删除任务说明](https://support.algolia.com/hc/en-us/articles/4406981947409-How-can-I-delete-my-user-s-data)
5. 对账期间公开搜索结果必须重新经过当前 Gate，不能直接展示远端正文、成员、命中总量或缓存内容；缺失和已撤权结果移除。这样才能区分即时公开撤权与远端最终清理。没有这一读取保护，周期对账不能代替删除正确性。

第 4/5 点是需要 A6.3/A7 实施和双进程故障验收的目标合同，尚未在本次真实远端运行。持续对账的周期、保留成本与提供方配额仍需预算；不能以本地模拟对象存储通过来宣称 Algolia 删除场景已验证。F11/F24 当前仍保留该覆盖缺口。

## 前端私人确认、同版人数及读回屏障的具体合同

现行 `articleReceipt.ts` 以 `receipt.interactionRevision > stats.interactionRevision` 决定是否保留私人确认；shared hook 要求公私版本同时追上才清除。它在现行同步版本合同下工作，不能直接套到独立发布版本的异步模型。本地 toggle 已按 QueryClient/账号/操作/entity 串行合并意图，不把同一 lane 的请求臆写为任意并发。以下是 A5 目标合同，尚未实现。

### 账号与本人状态

客户端每个 `(accountScope, sessionEpoch, entityKey, reactionDimension)` 保存递增的本地 `writeSeq`。entityKey 使用服务端规范稳定目标身份，同一 Article 的多个 Binding 映射到同一私人事实键；各公开路径仍按当前 Gate 授权。reactionDimension 包含 upvote/collect 或具体 emotion，不能让不同维度互相覆盖。创建命令时分配序号，并以 commandId 关联；网络重试/Receipt 重放沿用原序号，不能因晚到而变成更新的意图。该序号不是数据库 revision，不跨账号、会话或设备比较，也不需要文章共享写行。

- 私人确认携带真实 Fact 结果；接收端先核对账号/会话，再核对本地序号，仅当前最新有效确认可覆盖私人按钮。公版 Stats 即使相同或更大也不能据此撤销本人确认。
- 私人查询在开始时捕获 `confirmedWriteSeq` 与本查询序号；响应返回时，若期间已有更晚确认，或已有更晚查询被接受，丢弃该私人响应。公开模型字段仍按自己的发布 revision 合并，不因私人字段被丢弃而回退公开模型。
- 命令确认后安排一次有界私人 Fact 补读。补读开始于确认之后、期间无更新确认且身份一致时，可以清除本地确认；不等待公开 Stats/Preview 版本等于某个私人序号。补读失败保留至既定 TTL，失效重查，不无限循环。
- 切号/退出推进 sessionEpoch，丢弃旧 in-flight 私人响应及会话确认；公共 Stats 仍属于资源缓存。其他设备更新通过后续当前 Fact 读取收敛，本地 writeSeq 不假装提供跨设备全局版本。

具体反例：公开 Stats 仍为 revision=10，本人 add 已提交，但此前启动的私人查询返回 false。若把本次私人确认也标为公开 revision=10，现行比较式会判定 Receipt 不更新；这个迟到查询可压掉本人确认。目标屏障按查询开始时捕获的确认序号拒绝该私人结果，与 Stats 是否发布无关。这里是合同推演，不是声称已经在当前同步前端复现了故障。

### 公开人数与本人修正

公共缓存只保存模型的 `{count, publicationRevision}`。若需要展示本人刚操作后的修正人数，私人响应必须提供同一公开快照的 `publishedContainsViewer`、它的 `publicationRevision` 以及该统计维度可计入的当前 `factActive`；不能公开 Bitmap 或成员身份。服务端在同一读取快照中取本人 Fact 和公开模型依据，先沿现行 Gate 校验，不放松可见范围。

只有这三部分完整且版本与公共 Count 一致，界面局部人数才可计算：

```text
displayCount = publicCount + int(factActive) - int(publishedContainsViewer)
```

| publicCount | 本版含本人 | 本人 Fact | 局部 displayCount | 解释 |
| ---: | --- | --- | ---: | --- |
| 5 | false | true | 6 | add 已提交，公开版尚未含本人 |
| 5 | true | false | 4 | remove 已提交，公开版仍含本人 |
| 5 | true | true | 5 | 后台已含本人，不能再加一 |
| 5 | false | false | 5 | 公开版与私人事实一致 |
| 5 | 未知或版本不匹配 | true | 5 | 只显示当前公开数；按钮仍可按私人确认显示 true |

修正值仅属于该账号的即时界面，不能写回共享 ArticleStats 查询缓存或 SSR 公开结果。缺失模型返回待修复/未知，不能用 count=0 参与公式。同版 Count 与本人命中若违反 Bitmap 基数约束，进入修复而不是静默截断负值。Stats、Preview、Views、Comments/Replies 的版本独立合并。

A5 验收直接覆盖上述真实 normalize、shared hook、Receipt、toggle、Comment guard 以及 mutation/SSR 读写方；F07/F08/F23 仍属于后续集成验收，不用纸面算例标为通过。

## 当前真实失败进度原型及清理锁序

本次已把 Failed/generation 协议接入真实 Post upvote 的 Stats/Preview，而非只验证模拟效果。当前键为 `(consumer, article_id)`，仅对应这两个实验消费者；未来通用模型仍按前述目标类别、互动维度和范围键展开，不把这个缩减键当成完整正式模型。

当前字段为 generation、attempts、failed、reason_code、available_at、total_failures。后台执行代次在成功、失败登记和定向重投时单调推进；它与 Stats revision、Preview 内容 revision、Preview requested/applied 分开，不在前台维护共享版本。失败标记只在持有进度锁且代次仍匹配时写入；成功与业务确认同事务。追加只登记原有来源/待办，不改变失败进度。

数据库约束等明确永久错误立即 Failed；其他已登记错误前两次按 50/100 ms 到期重试，第三次 Failed，不能因为其 available_at 经过而自动复活。显式重投清本轮 attempts、推进代次；累计 total_failures 保留。唤醒 job 完成只说明本轮扫描完成，不说明 Failed 目标已确认。

实际 Worker 锁序是消费者进度 → 发布凭证/Preview 进度 → 目标选中来源或待办 → 模型与确认。Stats 修复从同一发布凭证开始，再选来源；不得先锁来源再等待发布凭证。F15 清理按 consumer 名排序锁住两项进度 → Stats 发布凭证 → Preview 进度 → 已派发的旧来源 → 待办，随后复核代次、确认及恢复窗口后删除。定向重投只锁自己的消费者进度并推进代次，不反向锁来源，不重建已清理来源。早期候选的“待办 → 发布凭证”不适用当前原型。

[在线交错证据](evidence/retirement-result.json)使用 3 个目标、5 次真实互动，3 项测试通过；`pg_blocking_pids` 确认清理先行时重投等待，前台新 Fact 在 35.182 ms 内提交，新来源高于清理水位且保留。Failed 或未确认、仍在恢复期的记录不得清除。这里只验证已接入的 Stats/Preview，不构成 Analysis 或其他消费者已交接、正式源载荷可清理的证明。

[真实 Stats/Preview 失败、追加、普通目标隔离及旧代次拒绝](evidence/consumer-progress-result.json)、[新增后台 SQL 边界](evidence/consumer-progress-cost-audit.json)。本轮没有改变正式业务消费者或现有生产 schema。

### 公共作者标识与跨目标账户聚合

Comment 的 `is_article_author_upvoted` 是公共作者关系标识，使用同次 Stats 发布的 Bitmap 与 revision；允许与公开 Count 一起短暂延迟，不能将它误列为当前查看者的私人事实。本人按钮仍从 Fact 读取。账户成就以作者为聚合键，异步消费者必须在账户串行保护内原子确认去重凭证与奖励；Article 级发布锁不能代替这项跨目标保护。Ticket repeatable-read 只固定数据库读快照，其 Stats 与参与人数继续携带独立的进度/版本，不以快照事务宣称跨模型同步。

### 来源完整度与截止范围

Analysis 读取完整度必须检查 cutoff 之前的未派发/未交接来源，以及入账、失败、脏段与检查点；今天尚未交接的来源不得让昨天已完成的区间变成 partial。交接去重按 event_id 校验目标、小时与动作内容；身份相同、内容冲突隔离失败，不能当作“已处理”。来源已超留存或覆盖证明缺失时返回 unknown，不从源表为空推断完整。真实小样本覆盖前两类错误与回滚，见 [来源交接](evidence/analysis-real-source-cutoff-result.json)；全消费者留存依据不在该测试中证明。

### 前端公开缓存与多个表情

现行 Article upvote 会暂时修补 active 公共 Count，Comment Receipt 会保留完整公开投影并叠加单个 viewerEmotion。这些是现行同步合同的实现，并非 A5 目标已经满足“canonical public 缓存不含某账号修正”。A5 将乐观与已确认的本人修正放在账号范围的局部展示层，公共缓存只接收公共发布模型；Collection 仍按账户 Fact 与文件夹 membership 分别确认。

公开版本按 `(targetRef, reactionType, emotion)` 比较，不能跨类型取 max 充当新的共享互动版本。目标响应的每项 reaction 明确携带 `{type, emotion, count, publicationRevision, publishedAt, state}`；upvote/collect 的 emotion 使用固定非空维度。Views/Comments/Replies 保留各自 owner 的版本。Comment 多表情私人状态使用每个 emotion 的 active 与本地确认序号，不能用第一个 active 表情的单字符串覆盖其他维度。原有 normalize、Receipt、reaction mutation 与 revisionGuard 都是 A5 必须改动和验收的消费者，不加旧字段别名或兼容分支。

## 按实际类型和动作确定订阅

本表是目标订阅合同，源代码差异单列；不表示全部消费者已经接入 G4。有效关系变化才进入表，UNCHANGED/Receipt 重放没有新派发。Article 普通 Reaction registry 为 Post/Blog/Changelog/Doc；Ticket 不自动视作普通 Article Reaction，Comment 不支持 collect。

| 有效变化 | Stats / Preview | Analysis | 成就、通知与其他去向 |
| --- | --- | --- | --- |
| Post upvote add/remove | upvote Stats + 独立 upvote Preview，均按当前 Fact 收敛 | 两次动作分别入账，净值按 +1/-1 | add 按受理时受益人 credit upvote；remove 不撤回既定 credit、不发送新增点赞通知。Ticket 当前参与者按来源关系变化刷新 |
| Blog/Changelog/Doc upvote add/remove | 各规范 Article 的 upvote 模型，不复制到每个 Binding | 保留受理时历史归属，分别记动作 | 既有 add-only upvote 成就保持；目标规则同样禁止 remove 发新增点赞通知。当前 generic Workflow 未按 operation 分流 notify_upvote，属于 A6.4/A7 必须修正和验收的现行差距 |
| Article emotion add/remove | 对具体 emotion 发布 Stats/Preview；保留社区启用检查 | Article 动作及身份参与去重独立记录 | 现行该路线不产生 upvote/collect 成就；不凭“都是 Reaction”给它追加通知或奖励 |
| Comment upvote / emotion | Comment 自己的 Stats/Preview，Gate 继续依父文章和原请求社区 | 不伪装成 Article metric；若将来新增 Comment 分析，必须有独立订阅和动作类型 | 无 Article 作者成就。upvote add 的当前可见作者通知与社区订阅保持；emotion 保留现行原社区订阅，不新增普通表情通知 |
| Article collect add/remove | 账户 Fact 改变才发布 collect Count；成员只延续明确授权的现有输出，未获授权不订阅公开名单 | add/remove 动作，文件夹移动不重复入账 | collect 成就遵循现行 inc/dec；add 通知、remove 撤销，稳定子项去重。不会因此增加 Ticket 参与者 |
| 收藏夹新增第二关联 / 移动 / 删除空夹 | 不改变账户级 Fact 时，不改变公开 collect Stats | 不制造第二次 collect 动作 | 仅账户文件夹 owner 的关联投影；最后关系消失才进入 collect remove |
| 维护、目标删除、注销脱离 | 受影响维度重建或终止，独立发布/删除凭证 | 显式修正或清理，绝不伪造用户主动 add/remove | 不新增成就或用户互动通知；保留外部删除/取消与不确定投递对账 |
| Report | 无公开 Stats 或公开名单 | 不放进普通互动动作指标 | 当前普通 Reaction registry 无 Report writer；实际入口经 AlertWall 举报提交及 ReportThreshold Job 校验当前版本、锁 Item 后执行 CMS 限制内容。继续私有审核确认与生命周期撤权，不凭 resolver 注释制造普通公开互动接口 |

Search 和公共缓存的计数字段订阅 **Stats publication event**，不能在 raw InteractionEvent 到达时读一次旧 Count 就永久确认。Ticket 的当前参与者订阅关系/来源/可见性变化；其公开计数若依赖 Stats，还需在发布后补刷。Stats 的事务内发布事件唯一键为 `(targetRef, reactionType, emotion, publicationRevision)`，需含 pending/available_at 与可靠下游交接；G4 当前只保存实验发布记录，没有把未实现的远端订阅写成已测成本。

通知收件人与成就受益人必须明确固定依据。Post 现行成就使用受理时 author_user_id，notification_context 则重新加载当前作者；这两者不能在最终实现中默认等价。目标以受理时冻结的接收身份/规则建立子项，投递时只重新核对当前目标、原社区可见性与接收资格，不把迟到事件重新分配给一个新作者。资料脱离、作者变更和终止事件的精确取消/跳过结论由 A6.4/A7 场景验收；A0 不将其记为真实远端已验证。

### 冷热分表不是压缩

实际归档原型只原子移动小时净值并用 UNION ALL 保持读回，物理分配在本轮增加，不能把它作为容量节省机制。冻结保留合同必须分别规定原事件恢复窗口、小时覆盖范围、日/周检查点依据及物理回收；超出小时范围只有在持久聚合/检查点完整且后续修正协议仍有依据时才可释放。没有压缩、降粒度或可验证回收的成本证据时，不宣称“归档省空间”。
