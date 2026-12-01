# CmdIntent 与写接口幂等性分批实施方案

状态：提案；批 0、批 1、批 2a、批 2b、批 3 的服务端与浏览器实现已完成。2026-11-30 两轮评审提出的 6 项 P1/P2 与后续 6 项规则缺口（同目标旧记录、分页与壁纸入口、恢复入口实时性、接管后的原因保留、Docs 本地失败、未发送记录过期）均已修复并有回归测试（前端 core 全量 1565 用例、后端命令与 Receipt 定向套件 49 用例均通过；`frontend/e2e/playwright-config.test.ts` 为既有 node:test 与 vitest 收集冲突，非本方案改动）；待端到端验收、staging CDN 验收与部署。服务端现有合同见 [CMS Command](../architecture/cms-command.md) 和 [Command Confirmation](../architecture/cms-command-confirmation.md)。

本次处理三个问题：浏览器在结果未知时重新提交可能生成新 commandId；部分公开 mutation 虽然接收 commandId，实际走 direct_pipeline，迟到的重试可能再次写入；这些入口用同一 commandId 重试时，业务写入会提交，Outbox 却复用已完成的展示事件，消费方收不到失效通知。首个端到端验收场景为创建评论成功后丢失响应，刷新并重试，数据库仍只有一条评论。

批 0 的 [公开写接口逐项清单](cmd-intent-write-inventory.md) 记录当前服务端路径、身份用途和超时处理。

## 调用链

首次提交：评论编辑器 → 校验并固定目标、正文 → createCmdIntent → 等待 IndexedDB 事务提交 → sendCmdIntent(commandId) → 评论业务执行器 → 现有 Content Publisher → Phoenix 评论 Command → Receipt 与评论在同一事务提交 → 确认并更新评论列表。

重试：待确认评论的重试按钮 → retryCmdIntent(commandId) → 读取原记录，校验账号、状态、期限 → sendCmdIntent(commandId) → 原业务执行器。业务模块负责具体请求和结果展示，公共层保存身份和输入。发送函数必须显式接收 commandId，不得在发送时默认生成。用户继续编辑的草稿与已提交输入分别保存。批 2b 的四个 Dashboard 与标签入口复用同一层，只是 operation、target 与 input 不同。

## 批 1：评论提交与恢复

创建评论和回复共用状态机。业务执行器按 operation 选择固定的 Publisher 动作，回复还需固定父评论。浏览器保存可序列化的原始输入，执行时使用当前账号的认证信息。以下 A、B 均代表独立的 commandId。

### 本地记录和查找

使用独立的 IndexedDB 数据库及 `cmdIntents` 对象仓库。主键为 commandId，建立账号与状态、账号与 targetKey 两个复合索引。例如 Alice 在文章 P 上连续提交两条评论，A、B 各占一行；刷新 P 时用账号与文章索引取回两行，每个“重试确认”按钮绑定自己的主键。正文相同也使用各自的记录。批 1 采用现有 getAccountScope(user) 的 user:<编码后的 login>。SessionState 当前未选择 user.id，暂不扩展。前提是 login 在账号存续期内不可变、本地记录不会因清理或登录状态变化转给其他账号；getAccountScope 已按不可变 login 隔离浏览器状态；本轮核对了 helper 合同，未独立审计账号回收流程，回收策略变化时另行处理。

| 记录字段                                                             | 用途                                                     |
| -------------------------------------------------------------------- | -------------------------------------------------------- |
| commandId、accountScope、operation、targetKey                        | 精确定位提交及其所属账号                                 |
| target、input、适用的 expected revision、记录格式版本                | 重建原请求；用户随后编辑的草稿独立于这份输入             |
| status、createdAt、firstAttemptAt、attemptId、attemptedAt、expiredAt | 区分从未发送和可能已提交，控制期限与并发更新             |
| reason                                                               | 显示停止重试或待核对的原因；确认后的评论引用不单独持久化 |

### 状态与错误合同

| 事件                                                                    | 本地状态与下一步                                                                                                                                                                                                  |
| ----------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 输入通过校验                                                            | createCmdIntent 先写入 pending，事务成功后才插入乐观评论。配额不足、数据库打不开或升级受阻时保留编辑器输入，提示保存失败，本次不发请求。                                                                          |
| 开始发送                                                                | 在读写事务内确认账号和可发送状态，写入 sending、新 attemptId 和 attemptedAt；仅首次设置 firstAttemptAt。事务提交后才调用 Publisher。                                                                              |
| 收到成功确认                                                            | 先按 operation 完成结果协调（评论写 commentReceipt、协调列表与统计；Dashboard 入口刷新当前查询），随后删除 intent。协调完成前崩溃会留下 sending，与未收到响应不可区分，一律按下一行处理；不持久化单独的确认引用。 |
| 超时、断网、取消等待、响应不可解析、上游故障且无法排除已提交            | 转 unknown，显示“结果待确认”。command_resolution_pending 同样保留记录，允许稍后复用原 ID 和输入。                                                                                                                 |
| 首次发送满 24 小时                                                      | 停止发送，记录保留为 unknown 并写 expiredAt；界面只提供查看与放弃追踪，重试入口拒绝发送。                                                                                                                         |
| 能确定本次意图未提交的校验或权限拒绝                                    | 转 rejected，撤销乐观行，保留可编辑内容。如果先前尝试结果未知，后一次请求在入口被拒绝不能证明先前未提交，应保留待核对状态。                                                                                       |
| command_id_conflict、command_result_unavailable、command_result_expired | 停止发送，保存原因并转为待核对。可查看当前评论或结束本地追踪。“结束追踪”只清除本地记录。                                                                                                                          |

Publisher 到浏览器的验收按**领域错误码和提交阶段**断言。例如 result_unavailable 即便返回 HTTP 422，也不能按普通输入错误删除记录；普通 502 无法证明写入已回滚。此前 4531 会落为 upstream_graphql_error / 422；批 1 已显式映射 command_resolution_pending、command_id_required、command_id_invalid，从 Phoenix 错误测到浏览器 code。pending 保留身份；required/invalid 停止发送。此前已有未知尝试时，后一次身份错误不能证明之前未提交。

### 刷新、并发与保留期限

- 重进页面先读取当前账号的记录。刷新或重新登录遇到 pending 时显示为“尚未发送”，由本人选择发送（重试）或放弃（丢弃），不自动发送旧正文；sending 一律按 unknown 恢复，不自动发送，24 小时内允许用户用原 ID、原参数手动恢复。没有与 A 匹配的确认凭据时，不得把列表中的某条评论当作 A 的确认。活跃标签页用 IndexedDB 读写事务做认领，配合有界租约处理接管（CAS：attemptId + attemptedAt），不引入额外锁服务；过期接管仍使用同一 commandId。失败回调只可更新匹配的 attemptId；到达 24 小时或 rejected 的记录不再发送。迟到回调不得重建已清理的记录。
- 首批由用户手动重试。未确认项单独显示，避免服务端真实评论已出现在列表时又插入一条普通评论。成功后按评论身份协调；统计继续使用现有 commentsRevision 单调合并规则。
- 同一次保存（同一账号、同一 targetKey、同一 section）的新写入只在**写入变量覆盖旧记录**时作废旧记录：旧记录转为 superseded 且不再重试，重试入口只发送最新一条。覆盖判据是"新写入键集合 ⊇ 旧写入键集合"（例如 base-info 的 BASIC 与 LOGOS 子页共用字段名但写不同变量，互不作废）。标签重排要求新标签集合 ⊇ 旧集合。新增记录与作废必须在同一 IndexedDB 读写事务内完成，否则并发保存会互相淘汰；认领事务同样拒绝 superseded 记录，避免"检查后可发送、认领前被作废"的竞态把旧值发出去。失败回调也拒绝 superseded 记录，迟到的超时不能把它恢复成可重试。
- 成功回调只按自己的 attemptId 完成清理，不扫描、也不作废其他记录：A 在途时新建的 B 比 A 新，A 的迟到成功不得让 B 失效。此前由创建 B 的事务负责作废被覆盖的在途 A，这条规则已足够。
- 「保存自定义配色」与「选择主题」写的是不同字段，互不作废，必须按创建顺序重放（先保存配色、后选择主题）：只选内置主题不会保存自定义配置，若先重放选择，切回自定义时就会看到旧配色。
- 同一社区里，选择主题依赖更早的自定义配色保存：保存会同时把活动主题切回 custom。前序保存在本地仍为 pending/unknown/sending 时，新的选择只落库、不发送（`sendCmdIntent` 返回 `command_resolution_pending` 并带 `blockedBy`），等保存确认后再发；恢复循环在保存失败后必须跳过同一社区的选择并提示仍有未确认项，不能继续发送依赖项。普通提交与恢复按钮都走这一条门禁。
- 通知只覆盖同页模块内订阅。空闲标签页可能在别的页新建命令时收不到通知，因此页面重新获得焦点或可见性恢复时要补扫一次；两个同时可见的标签页之间不要求实时同步。
- 未发送的 pending 不计入 24 小时窗口：窗口从首次发送（firstAttemptAt）起算，一直未发送的草稿不会因时间流逝而失去发送机会；一旦发送过，满 24 小时即按下一行处理。
- 待核对记录（unknown 且原因不可重试）不在“重试”按钮里发送，而是在同一提示区单独显示数量并引导核对当前值，避免把已知不可核对的命令重新发出。
- 对已经尝试发送的命令，从 firstAttemptAt 起满 24 小时即停止写请求，记录保留为 unknown 并写 expiredAt，只允许查看业务状态或放弃追踪。首次请求可能根本没到服务端，因此不能假设迟到的请求一定会被 Receipt 拒绝。
- 服务端身份记录保留 30 天，过期后可能把同一 commandId 当作新命令；清理本地输入不等于可以重新提交，也不得把旧记录转成新发送。从未发送的 pending 走首次发送流程。
- 清理已协调和已放弃的记录；到期只禁发，用户放弃追踪后再删除。达到本地容量上限且清理后仍无法保存时，阻止新发送并保留编辑器输入。容量耗尽不能静默驱逐仍可恢复的提交。

### 示例与验收

1. **提交成功但响应丢失。** Alice 在 P 下回复父评论 C，记录 A 持久化后发送。测试在 Phoenix 已提交后丢弃成功响应，再刷新页面。点击 A 的“重试确认”，断言 Publisher 接到相同父评论、原始正文和 ID；按本次 fixture 查询，数据库仅一条回复、一条对应的 comment.created Outbox 事件，两次成功执行或恢复指向同一评论，界面最终也仅一条。明确再发一条则生成 B。
2. **双标签页。** 页一发送 A 后挂起，页二接管 A 并收到成功；页一稍后收到超时。断言 A 不会重新变成 unknown，评论计数不回退。切换 Bob 后不能看到或发送 Alice 的记录。
3. **崩溃与过期。** 在收到成功响应但未写 commentReceipt 时关闭页面，重开只有发送状态、没有可匹配 A 的确认凭据，转 unknown 且不自动发送；用 A 的原 ID、原参数手动恢复后，数据库仍只有一条评论和一个创建事件。写入 commentReceipt 后关闭页面，重开直接按凭据协调，不产生新请求。冻结到首次发送后 24 小时和 30 天，点击恢复均不得产生写请求；到期记录在用户放弃追踪前保留。模拟 IndexedDB 写入失败时，断言没有 pending 评论、没有网络请求。

## 实施批次

| 批次          | 交付                                                                                                                                                                            | 验收                                                                                                |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| 0：接口清单   | 已交付，清单在 [cmd-intent-write-inventory.md](cmd-intent-write-inventory.md)；实现过程中按需更新每行的路径与验收。                                                             | 每个缺口有具体入口、责任层和验收用例；区分支持安全重放与仅接受 ID。                                 |
| 1：评论和回复 | 接入 createCmdIntent、sendCmdIntent、retryCmdIntent 和 IndexedDB。通过 Publisher、Receipt 确认评论，并协调列表。                                                                | 提交成功后丢响应，刷新重试只产生一条；两条并发命令分别恢复；换账号不会重放；明确再次创建生成新 ID。 |
| 2a：服务端    | 四个命令直接采用 receipt_pipeline，定义输入策略、Confirmation 与 GraphQL 结果。                                                                                                 | 每个 operation 通过下文三组重试测试、到期测试及适用的 revision 断言。                               |
| 2b：客户端    | 四入口统一使用 CmdIntent，固定输入与首次 revision，以当前查询刷新缓存并防止响应乱序。                                                                                           | 依赖 2a。刷新恢复、同 section 和跨 section 的迟到确认均不覆盖较新值。                               |
| 3：扩展与检查 | 按清单迁移文章创建等高风险入口，再接入已有内存重试的 Docs 自动保存。对已迁移路径禁止发送时隐式生成 ID；本地记录写不进去时保留编辑内容并停止发送（文章草稿与队列副本同一规则）。 | 每个入口验证成功后丢响应及重启恢复；重试保持原版本。服务端恢复合同验收后开放对应客户端重试。        |

依赖关系：第 1 批选用已有 Receipt 的入口。第 2 批以第 0 批清单为依据。第 3 批按各入口的服务端验收结果逐项推进。

## 批 2：按公开接口合同验收

批 0 清单每行对应一个公开 mutation，填写领域入口、实际 pipeline、ID 用途、结果未知时的处理、责任层及验收用例。以下分类以调用方能依赖的行为为准。[现有 set-style 决策](cms-command-gate-lifecycle-persist-boundary.md)允许普通字段覆盖保留 direct_pipeline；§79 的四个入口除外，其目标合同已由本方案取代。

| 接口合同            | 示例与验收                                                                                                                                                                                                                                                       |
| ------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Receipt 恢复原命令  | A 设置值甲并提交，B 设置值乙，重发原 A。恢复 A 的确认，不再执行业务写入或新增其事务内事件；批 2 的 Dashboard 响应读取当前值乙，标签重排响应为 done。复用 A 改写参数返回冲突。                                                                                    |
| 按 revision 写入    | 仅按 CAS 验收的入口：A 携带 revision 7 成功后版本前进，B 基于新版本成功。再发旧 A，返回版本冲突，保留 B。客户端加载当前版本供核对，不自动把 A 换成最新 revision 重发。若接口另外承诺恢复首次结果，再验收 Receipt。                                               |
| 普通 set-style 覆盖 | 以本批四入口之外的普通覆盖操作为例，A 写甲，B 随后写乙。A 响应丢失时客户端重新读取并展示乙。若用户明确再次写甲，按新写入处理。验收普通覆盖及当前值读取；存量接口在清单注明该 commandId 只关联 effect、不承诺重放，新增入口不再让仅关联失效的命令使用 commandId。 |
| 独立 workflow       | Docs 导入使用原 jobRef 再次 apply，已完成任务返回保存的结果，文档与映射不重复写入。清单记录实际恢复键与任务查询入口。                                                                                                                                            |

### 本次升级的四个命令入口与证据范围

这四个 direct_pipeline 都显式指定 `operation_ref: :command_id`。业务更新和 Outbox 入队处于同一事务。若事件唯一键与 projection 均匹配，Outbox 可以返回已完成的事件，第二次业务更新仍能提交，消费者收不到新的失效通知。

| 命令入口                        | 触发条件                                                                                         | 证据                                                                           |
| ------------------------------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------ |
| Dashboard UpdateSection         | 普通 section 的展示事件按社区及 operation_ref 去重。                                             | **已复现** contentShadow 同 ID 先 true 后 false；其他普通 section 为代码推导。 |
| Dashboard SaveCustomThemePreset | 同一社区、同 ID 保存自定义主题值；同 ID 同参恢复、同 ID 异参冲突、A→B→A 恢复不覆盖后续选择。     | **已复现**：见 `command_receipt_retry_test.exs` 的 theme preset receipts。     |
| Dashboard SelectThemePreset     | 同一社区、同 ID 选择同一主题恢复、不同主题冲突。                                                 | **已复现**：见 `command_receipt_retry_test.exs` 的 theme preset receipts。     |
| Tags ReindexTagsAcrossGroups    | 同一社区、同一 thread、同 ID 写入不同的合法排序；taxonomy 事件键含 thread，projection 不含排序。 | **代码推导**，未单独运行。不同 thread 不属于这个碰撞示例。                     |

`pagi_mode` 属于第一行，使用独立的 `community.pagi_mode_changed`。原样重放旧 revision 时，现有 CAS 会拒绝写入。同 ID 带上新的有效 revision 并成功写入时，社区与 operation_ref 仍相同，分页事件也可能复用。

### 目标合同与三组回归测试

四个领域命令共用 Receipt 身份合同，UpdateSection 对应多个公开 mutation。首次提交或恢复都由 Receipt 返回该命令的 Confirmation。事务结束后，Dashboard 展示层按当前读取权限查询并返回读取时的 `:dsb`；跨组标签重排返回 `:done`，界面用标签查询展示顺序。例如 A 写 true、B 写 false，B 提交后恢复 A，Receipt 确认 A 写过 true，Dashboard 响应为 false。

提交后或恢复后的读取失败按两类处理，两类都不得返回成功态的空 `:dsb`，也不得把已确认的写入判为未提交；24 小时窗口只限制重试时长，不能替代这个区分。

| 读取失败             | 返回                                                                                          | 客户端                                                                                                                                                                             |
| -------------------- | --------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 连接、超时等临时故障 | `command_resolution_pending`（4531）                                                          | 保留原 ID 稍后恢复                                                                                                                                                                 |
| 明确的读取权限拒绝   | 授权错误（Dashboard 读取走 Gate，现有 `permission_denied` 为 4616；Passport 动作权限为 4353） | 停止发送、显示“当前无权查看”，保留“此前提交可能已成功”的事实，不转 rejected、不删除记录。不论第几次尝试都按待核对处理：该码可能来自提交后的展示读取（present），无法证明写入未发生 |

以下以同一账号、社区和布尔设置举例。每组从独立 fixture 开始，将首次失效事件消费至 done，再发后续请求。对主题用两个合法配置值，对标签用同一 thread 下的两种合法排序，复用同一组断言。

| 序列               | 预期响应                                                                                              | 数据与副作用                                                                                                                                                                                                                         |
| ------------------ | ----------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| A → A              | A 写 true，原 ID、原参数重发，从同一 Receipt 恢复；Dashboard 返回当前值 true。                        | 值为 true；失效事件与 purge 各一次；目标行未再次写入（见下）。                                                                                                                                                                       |
| 同 ID 异参         | A 写 true，再用 A 写 false，返回客户端可识别的 command_id_conflict。                                  | 值仍为 true，无第二次失效。分页用例即使带上新的有效 revision，也应识别为异参。                                                                                                                                                       |
| A → B → 原样重试 A | A 写 true，独立命令 B 写 false，原样重试 A 后查到 A 的首次 Confirmation，Dashboard 返回当前值 false。 | 最新数据库值仍为 false，只有 A、B 两次失效；恢复时目标行未再次写入（见下）、revision 未推进、无新事件；标签用例核对 A 的排序摘要、响应 done 和当前排序 B。分页原样重试应走 Receipt 恢复；独立新 ID 携带过时 revision 仍走 CAS 拒绝。 |

事件计数和 `xmin` 都不能单独证明恢复未执行：Outbox 去重会把错误的重新执行吞掉，事件数与 purge 次数仍是 1；同一事务内的多次更新也可以共享 `xmin`。主断言是“恢复请求期间目标业务表的写 SQL 为零”，用按请求隔离的 `[repo, :query]` telemetry 实现，并先用 A 的首次写入验证探针确实捕获到 UPDATE。`base_info` 查社区表与 Dashboard 表，标签重排查受影响的标签行，主题查配置行；`pagi_mode` 可另用 revision 是否推进判定。零写入仍不能排除重新进入后因值相同跳过写入，要用 change 回调计数证明没有进入。SQL Sandbox 下同一测试文件的两次请求可能落在同一事务（`backend/api/test/test_helper.exs:15` 的 `Sandbox.mode(Repo, :manual)`），异步用例需过滤事件或串行化该文件。

仅在 Outbox 比较写入值摘要无法通过第三组：最后一次 A 与第一次摘要相同，direct 写入会把 B 覆盖为 A，已完成事件仍会被复用。

### 2a 实现边界

1. 在领域命令入口准备纯业务输入，再进入 Receipt claim。剔除 transport 字段；community 作为目标单独绑定，commandId 单独传递。base_info 同时更新社区身份字段和 Dashboard section，两部分写入的输入都必须参与身份计算。依赖数据库状态的合并和锁保留在首次执行事务中。
2. 在 IntentCodec 封闭表登记实际 operation。dashboard_update_section 以受控 key 和业务 args 的整值摘要识别；两项主题命令分别登记 dashboard_save_custom_theme_preset 和 dashboard_select_theme_preset，对各自规范化输入取摘要；tags_reindex_across_groups 绑定 thread 和规范化的 tags 摘要。对 ID 唯一的合法输入，按标签 ID 稳定排列后，对每项的 (id, group_id, index) 求整体摘要。用真实 bool、map、排序列表验证编码；等价包装生成相同身份，影响写入的差异必须冲突。
3. Confirmation 只保存该次提交的非敏感事实。UpdateSection 保存 key 和已提交值的摘要，小型标量可直接保存（如 contentShadow 布尔值），分页保存 mode、mobile_mode 和提交后的 revision。主题保存记录预设标识及配置摘要，主题选择记录所选预设标识。跨组重排的 claim 身份与 Confirmation 分开定义：claim 身份即上句的 (id, group_id, index) 整体摘要，同 ID 改动任一标签的 group_id 或 index 都返回身份冲突。Confirmation 在首次写入的同一事务内，按 tag_id 升序读取本次受影响标签行的 (tag_id, group_id, index)，计算 count 和 order_digest 保存；恢复时核对首次保存的摘要。该 mutation 的输入不含组自身的 index，组排序由另一项操作管理，不纳入本次摘要。测试既要交换组内标签（index 变化），也要把同一批标签在组间重新分配但展平顺序不变（group_id 变化），两者均应改变摘要。读取首次 receipt.confirmation 核对上述事实。现有 runner 默认以 64 KiB 作为编码后载荷的硬上限，超限返回 command_invalid_result，首次事务回滚。
4. UpdateSection 的 layout、doc_faq、enable 走 Presentation.write。队列锁、业务更新、public_presentation_revision 推进、Outbox 和 Receipt 必须同成同败。模拟首次事务失败并检查全部回滚；恢复成功命令时队列 revision 不再推进。只有响应合同需要恢复该 revision 时才将其纳入 Confirmation。
5. pagi_mode 将首次 expected_revision 固定为意图字段。以 revision 7 提交 A 成功后，原 A 携带 7 恢复；A 改传 8 返回身份冲突；独立新 ID 携带过时的 7 返回 CAS 冲突。四个入口均验证结果窗口已过、身份仍有效时返回 command_result_expired（4536），客户端进入核对。
   客户端保存分页设置前必须已有 accountScope：本地台账按账号隔离，账号未就绪时保存按钮保持禁用，不得退化成没有台账的直连请求；恢复时用持久化的 commandId 与首次 expectedRevision 重发，过时 revision 仍由服务端 CAS 拒绝并进入核对。

**claim 前的规范化验收**

| 同一操作的两种输入                                                                               | 预期                                                                                  |
| ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------- |
| 规范化入口接受的字符串键与对应 atom 键                                                           | 同一目标、同一业务值生成相同摘要                                                      |
| 缺失字段与显式 nil                                                                               | 按 section 的写入语义测试。两者都表示保留时摘要相同；保留与清空产生不同摘要           |
| 带 community、dsb_section、command_id 的入口包装与拆出这些字段后的领域参数                       | 同一账号、目标、key、ID 和业务值认领同一 Receipt；不同目标或 key 仍能区分             |
| 同一主题配置以不同 map 键顺序传入                                                                | 配置摘要相同；改变有效配置值时同 ID 返回冲突                                          |
| 保存自定义主题时省略 `themeOverwrite` 与显式传 `{}`                                              | 业务合并语义相同，claim 身份也相同（入口把 nil 归一为 `%{}`）：原 ID 重试恢复而非冲突 |
| A 首次提交 `[(甲, G, 1), (乙, G, 2)]`。同 ID 重试时仅调换数组元素，传 `[(乙, G, 2), (甲, G, 1)]` | 每个标签的组和组内位置均相同，恢复 A 的 Receipt                                       |
| 同一个 A 改传 `[(甲, G, 2), (乙, G, 1)]`                                                         | 两个标签的组内 index 已互换，返回 command_id_conflict，保留首次排序                   |

### 2b 与直接切换

2a 直接替换四个领域命令的写入路径。Receipt 对首次认领的 commandId 提供恢复保证。旧数据、旧接口、旧事件与旧执行逻辑均不纳入实现或验收。2b 在 2a 上线后接入 CmdIntent，恢复时发送首次记录的 ID、输入及 expected revision。

浏览器分别验收三种时序。第一种，A 写布局、B 写主题，B 提交后刷新并恢复 A，Dashboard 响应包含当前主题 B。第二种，A 的首次响应已读出旧值但迟于 B 到达；客户端忽略该响应，不覆盖缓存。第三种，A 触发的当前查询读到旧值，B 触发的查询先返回，A 的查询响应最后到达；查询层按 queryKey 丢弃比已应用响应更旧的响应（例如单调请求序号），最终缓存仍是 B。统一规则：四个入口的 mutation 响应只更新命令状态（已确认或待核对），不作为 Dashboard 缓存写入源；Dashboard 缓存只由当前查询刷新，且查询响应本身也要有乱序保护。对同一 section 的连续写入和跨 section 写入都断言最终界面保留 B。标签收到 done 后重查当前分组和顺序。

Dashboard 使用 browserGraphQLRequest。端到端错误测试从 Phoenix 经过真实 GraphQL 响应，断言浏览器按 errors[].extensions 中的领域码更新 CmdIntent。

除 `useDsbFieldSave` 的字段保存外，分页设置与壁纸页的 contentShadow 也直接写 Dashboard，同样通过 CmdIntent 记录固定输入（含首次 expected revision），恢复入口据此重建请求；其 GraphQL schema 一并登记在恢复映射中，未知字段返回 null 而不是猜测。恢复入口在账号、社区或文章变化时扫描，并订阅本地记录变化、在最近一个租约到期时自动重扫，因此页内超时、另一标签页接管或另一次保存完成都会刷新待核对提示，无需手动刷新页面。

| 结果                                                                                   | 浏览器动作                                                                                                                                                                                 |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 4531 command_resolution_pending                                                        | 保留记录，稍后用原 ID 和原参数重试。Receipt 处理期间的锁等待超时、查询取消或数据库连接异常也可能返回 4531。对提交或恢复后的展示读取，仅临时读取故障映射到 4531；明确的权限拒绝按下一行处理 |
| 4616 permission_denied（读取权限被撤）                                                 | 停止发送并显示“当前无权查看”；保留记录与“可能已提交”的事实，不转 rejected                                                                                                                  |
| 4530 command_id_conflict、4534 command_result_unavailable、4536 command_result_expired | 停发并转待核对                                                                                                                                                                             |
| 4538 invalid_command_intent                                                            | 使用形状不匹配的领域输入验证 IntentCodec 在 claim 前拒绝，无新增 Receipt 或业务写入；在浏览器验证该码会停止发送。首次明确拒绝转 rejected，此前有未知尝试则保留待核对                       |
| 接管（另一标签页崩溃或租约过期）                                                       | 接管时写入 unknown 并保留原有 reason；接管后的权限或校验拒绝不得把该命令判为 rejected，只有从未尝试过的命令在入口被拒绝才是 rejected                                                       |
| 断网或响应不可解析                                                                     | 保存 unknown 与原请求                                                                                                                                                                      |

读取权限被撤时，走 GraphQL 的 Dashboard 查询会先被 FrontDesk 的公共读 scope 过滤为 5504 `community.not_exist`，到不了 Receipt 的 present 守卫；此时浏览器停发并提示社区不存在，而不是收到 4616。直接调用领域命令（facade）才会返回 4616。两条路径都保留“可能已提交”的记录。5504 目前不在 CmdIntent 的终态分类中，会按 transport_unknown 保留并允许重试，属已记录的观察项。

Profile 和其他 Article 入口的 CmdIntent 接入另行评估。

### 缓存验收环境

本地将下述探针随修复固化为回归测试，以计数回调观察 Outbox 投递。staging 有授权 Cloudflare 凭据时，再验证社区展示缓存：首次写甲并消费事件，等待 purge，访问带 community[slug] tag 且展示该字段的公开地址至缓存命中甲，再执行测试序列，从同一地址读取最终值。分页和标签重排分别走其对应的失效 scope。无凭据时只报告本地事件与回调断言。

### 2026-11-30 本地复现结果

在独立 PostgreSQL 测试库通过 GraphQL 调用 updateDashboardContentShadow。同一社区、同一 commandId 首次写 true，消费其 community.presentation_changed 事件至 done，再写 false。第二次 mutation 返回 false，重新查询数据库也是 false；按该 operation_ref 查询仍只有首次的事件，ID 相同且为 done。再次执行该事件没有调用消费回调。对照组换新 commandId 写 true，生成了不同的展示失效事件。

定向 ExUnit 探针 1 项通过，耗时 0.7 秒。探针使用真实 GraphQL、数据库和 Outbox，以计数回调替代 purge；本次复现覆盖失效通知遗漏，未测量公开 CDN 响应或陈旧时长。
