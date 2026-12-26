# Subs S1.2 公开 Post 首发证据合同

基线 `84885dbb81687f3a8dfd51b5c28bee39d9b6cc1a`。本文供 CMS、Subs 和 Messaging 确认对应来源的前置条件。真实双连接与授权实例证明仍待联验。依据 [Subs 计划](subs.md#s1-停止自动订阅与固定选项)、[匹配合同](../feature/subs/roadmap/matching.md#发布与规则变更的共同边界)、[提及合同](../feature/article/roadmap/mentions.md)及[命名约定](../rules/naming.md#分类字段统一使用-type)。首批样本是已选择「新的讨论」的 Bob，在原社区 X 的公开 Post 首次合法公开时收到同次直接 @。仅验站内，邮件代次用于模型反例。

## 真实来源与首次发生

[快速发布](../../backend/api/lib/groupher_server/cms/articles/commands/create_and_publish_article.ex)和[已有文章发布](../../backend/api/lib/groupher_server/cms/articles/commands/publish_article.ex)都调用 [Publication.publish_in_transaction](../../backend/api/lib/groupher_server/cms/articles/publication.ex)。选定 Snapshot 并捕获提及后才登记审核。快速发布还在外层同步标签。first_published_at 和当前 Public 头不足以证明首次合法公开。须在最终输入完整且原范围可公开时认领 P1。若有阻断，等[人工裁决](../../backend/api/lib/groupher_server/cms/review/decisions.ex)或[有效 AI 结果](../../backend/api/lib/groupher_server/cms/review/results.ex)事务解除最后一项限制，复验选版、绑定、模块、Gate 和 Lifecycle。过期判断、部分解除、回滚均无 P1。

CMS 来源方持有原操作、选版、原范围、发生时间、资格边界和旧新影响键。建议在来源事务按稳定目标、原逻辑实例与 publication 唯一认领首发，重放读回原事实。编辑按权威变化身份另取 edit。原事实不可由重复消费覆盖。选版、提及、审核、来源事实及可靠意图任一步失败均回滚。待审引用 R1 可先建立，只有仍连续且已证的 R1 在首次公开时关联 P1。

## 交接字段与连续实例

| 权威方    | 数据及规则                                                                                                                                                                                                                                                       |
| --------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CMS 来源  | target_type、target_ref、scope_type、scope_ref、occurrence_type、occurrence_ref、occurred_at、selection_ref、operation_ref、suboperation_ref、qualification_boundary、authorization_ref。Post 目标为稳定 Article UUID，publication 和 edit 为各自小写规范 UUID。 |
| CMS 范围  | scope_type=binding 时 scope_ref 为不可复用的正 bigint 逻辑实例，范围 1 至 9223372036854775807。跨文本边界采用无前导零的十进制。物理行 ID 只定位当前行。独立社区事实用 community 和社区内部 ID。明确共享或无范围分别为 shared/0 和 none/0。未知不落键。           |
| Subs      | 规则域用稳定社区 ref，保存关系、条件、连续区间和独立渠道代次及起点。按发生时的资格边界筛选，执行与交付前复核连续性。普通公开样本查当前可见性，必需私有授权另验所属领域实例。退出再加入 M2 不继承 M1。                                                            |
| Messaging | Notice 按收件人、scope_type/ref、occurrence_type/ref 唯一。直接依据引用 R1，订阅依据引用关系、条件和 Match。原范围及 P1 相同则合并展示，撤销独立。                                                                                                               |

[BindingPersist.move_binding](../../backend/api/lib/groupher_server/cms/articles/binding_persist.ex) 在目标为空时更新原物理行，在目标已有绑定时删除源行并沿用目标。独立逻辑实例必须由 CMS 同事务维护。X→Y→X 的物理行 17 分别对应 101、102、103。旧实例终止后，迟到撤销只按 101 命中。合并保留目标实例，隐藏恢复保留原实例。禁止将重返 X 当作旧资格恢复，禁止以迁入为新首发。历史凭据不可随物理行级联丢失。

CMS 范围存储方案为 cms.binding_instances，id 是 scope_ref，使用只增且不循环的正 bigint 标识。活动实例按 article_id、community_id、community_ref 和 physical_binding_id 共同核验，closed_at 为空。批量读取保留输入顺序。关闭一次写入 closed_at、close_operation_ref 和 close_reason，历史按 scope_ref 读取，无隐式补建。社区与物理行字段只用于核对，禁止按时间推断连续性。该表及事务接口属于待接入方案。

## 影响范围与恢复

- 每次变化给出旧新社区、逻辑实例、目标、相关字段或标签及权威修订。原键用于撤销及退出候选，新键用于发现。迁入或失效只触发合法复核。旧锚点保留原时间、原选版及变更覆盖证据。不能从首尾哈希或当前路径猜连续性。
- 同一父扫描触发 PA 和 PB 时，对各自目标分别认领发生。同一次 PA 的两个条件有两份 Match，共用一次展示。父操作、扫描、位置、版本与当前路由都不参与 Notice 唯一键。资源按条件、范围和发生去重，话题按条件、范围和目标唯一。
- 恢复事实用新扫描键引用原 P1。仅重新核查仍未结且可恢复的原资格，隐藏期间新增订阅不能补旧事实。Messaging 按原范围找未结暂停依据，Subs 按原锚点核对未覆盖的相关输入变化。已经确认的历史按当前授权读取。终局删除、解绑或连续资格中断终止旧工作。原证据缺失时保留可恢复待查，禁止猜测其他范围。
- EventHub 只传最小身份和证据引用。扫描游标与子项同事务保存，按领取代次确认。首次 Match 与第二次可靠交接同事务。重建、无变化保存、算法升级和改频本身不产生新触发。

## 复验与待签收条件

[原生测试](../../backend/api/test/groupher_server/cms/communities/subscribe/subs_s1_2_test.exs) 在独立测试库通过 12 项。1 项调用真实 BindingPersist 事务，确认 X→Y→X 复用同一物理行，源社区不再持有该绑定。11 项为独立模型，以符号标识代替实际 UUID，覆盖同秒反序提交、回滚、暂停再订、渠道、授权实例、缺证、移动合并及多目标去重。模型使用给定提交顺序，未执行真实并发、授权或生产 Match。

资格核验显式比较当前社区、目标及逻辑实例。原 P1 在 X1 可用，迁出和回迁后均失效。回迁时即使社区、目标、条件和渠道相同，原实例 101 也不能借 103 恢复。独立编辑按 103 重新判断。话题模型跨暂停保留首次命中记录。恢复换区间后，同目标的新编辑具备资格但不能再次认领。未命中目标可首次认领。移除条件再建立新条件后，以新的合格变化重新认领。

合并后源实例失去资格，目标实例保留原命中。隐藏时暂停，恢复后原命中仍在。邮件改频只调整同一依据的排期，保持原渠道代次。关闭再开更换代次，旧事实不能重新排期。邮件仅为模型样本。

编辑先到时，前序归属缺证则待查，不写首次命中。已证明前序与当前输入连续等价且原资格有效时取原发生。已证明编辑本身是首次有效触发时取该编辑，包含首发后才生效的条件。先确定归属，再分渠道，不能用处理顺序强制首发先命中。

用临时副本移除当前实例比对、把生效区间加入首次命中键，迁出资格和恢复后重复命中两项断言分别失败。

```bash
MIX_ENV=test mix test --seed 8 test/groupher_server/cms/communities/subscribe/subs_s1_2_test.exs
```

S2 准备使用已提交的独立夹具，两个独立连接在事务开始、取锁前及提交前设屏障。先启动发布后启动改选，交换实际提交顺序并分别回滚。记录两连接身份、实际阻塞链、锁等待、同秒锚点及捕获边界。锁域按社区准入顺序预先确定，发布共享、规则变更排他，锁后重读已提交边界。跨域按固定顺序，范围变化整事务重试。禁止在最终登记处反向补锁。若两次实际业务秒不同，另取样证明同秒。

发布先提交时后来规则不补发，规则先提交时 P1 与直接 @ 汇合。发布回滚无残留事实，规则回滚保留旧资格。重复命令和失唤醒恢复只认领一次。S2.1 真实规则入口复验，S2.4 复验私有授权，S2.5 核对恢复和旧撤销，MSG4.4b 核对展示及已读。未完成这些验证前，本页仅作为来源交接合同。
