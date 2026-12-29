# E0.B 定向工作身份与恢复清单

基线 572f83b90b445325b1764fe94a11b0d73ffeb95c。07 负责来源盘点和独立故障验证。现役调用、候选合同与放行条件分列。五类均处于设计与隔离验证阶段，生产入口、队列及供应商未切换。业务归属见[执行合同](../architecture/roadmap/event-hub-execution.md#定向工作的执行入口)和[实施计划](event-hub.md#e0-盘点报告与可比基线)。

## 审计口径

[E6.1 管理复核证据](evidence/event-hub-e6-1-recovery.md)记录隔离管理入口、受控重投、CDN 冷却与未覆盖项。

按领域记录源事实及稳定目标、操作引用、队列、领取代次、外部尝试与对账结果。操作引用用于追溯，Job ID 用于调度，业务键用于防重。每项核对原资格、当前守卫、未知结果、重提、超期和清理。只记录脱敏身份，禁止把凭据、邮件地址、私有正文、签名 URL 或供应商原始响应放进通用日志。下文源码路径相对 backend/api/lib/groupher_server，测试路径相对 backend/api/test/groupher_server。

### 现役共享协议

- [CMS Outbox](../../backend/api/lib/groupher_server/cms/outbox.ex) 60–129 行要求调用方事务，唯一维度为 event、resource_type、resource_id、dedupe_key。版本、worker 和业务投影另核验。Oban 以 event_id 唤醒，四类 CMS worker 的未完成唯一窗口均为 86400 秒。该窗口只限制重复排队。
- Outbox.execute 在短事务领取，租约 120 秒，外部调用后以 locked_by 条件确认。过期接管能拒绝迟到写回，但无法阻止旧进程的外部请求。普通未分类错误进入重试，明确不可重试错误或耗尽转 failed。Cloudflare 有效限流等待走 snooze。现役状态缺少独立的供应商受理未知冻结。
- [ScheduleCheck](../../backend/api/lib/groupher_server/cms/outbox/schedule_check.ex) 每分钟检查到期工作和缺失唤醒。等待或重试从 available_at、运行中从租约截止起算，默认宽限 300 秒。活跃 Job、有效租约及终态不补发。见 config/config.exs 280–307 行。补扫不能证明外部请求未受理。
- [人工重投](../../backend/api/lib/groupher_server/cms/outbox/manual_retry.ex) 要求当前 root、理由和原失败代次。[Recovery](../../backend/api/lib/groupher_server/cms/outbox/recovery.ex) 在锁内校验合同和目标，排除活跃 Job，以 event_id 和 failure_generation 记一次重投，保留原操作及新重提引用。重置、审计和唤醒同事务。Asset 另有受限自动修复。普通重提不能解除外部未知。

## 逐目标现状与缺口

### Asset · CMS.Assets 与 Assets Hub

- [删除命令](../../backend/api/lib/groupher_server/cms/assets/commands/delete.ex) 在 Gate 和 Receipt 事务内软删除并登记 asset.provider_delete。[Effects](../../backend/api/lib/groupher_server/cms/assets/effects.ex) 另有 asset.application_upload_provider_delete。两类按资源种类、行 ID、public_ref、storage、storage_key 识别，分别使用 asset_id 和 id。生成资源清理的删除和事件同事务，step 完成在外层。过期申请上传由 run/step 领取，登记和 step 完成同事务。
- [ProviderDeletion](../../backend/api/lib/groupher_server/cms/assets/provider_deletion.ex) 36–98 行重读 deleted 且有 deleted_at 的资产或 expired 上传，核对 worker、原对象和去重键。CMSOutboxAsset 在 cms_outbox 最多 8 次，向 Assets Hub 提交 R2 删除。2xx 只表示入队，物理删除须另核。408、425、429、5xx 及已知临时传输错误归 5603。永久拒绝及未知分类不可按此自动恢复。现役请求体未见稳定供应商幂等键，断连后不能推定未入队。
- [对账](../../backend/api/lib/groupher_server/cms/assets/provider_reconciliation.ex) 按社区扫描已删除普通资产，默认年龄 15 分钟。补缺失意图或对 5603 失败事件校验 run、step、operation_ref 和当前租约，默认租约 120 秒。过期上传缺同等补扫证据。孤儿扫描不能直接授权删除。另须核对 ProviderDeletion.enqueue 的尽力调用是否仍有活跃入口。
- **候选键与期限**。以资源类型、行身份、原对象和删除实例为一份意图，冻结供应商账户和实际存储域。保留删除证明、映射、run/step、受理引用与最终对象对账，直到全部重投及迟到请求结清。对象被重新占用或证据不匹配即停止，禁止改投。最大自动重试时窗及远端防重保证待 Assets Hub 签认，缺证暂停。用 [provider_failure_test](../../backend/api/test/groupher_server/cms/assets/provider_failure_test.exs)、[恢复合同](../../backend/api/test/groupher_server/cms/outbox_recovery_contract_test.exs) 及 assets_test.exs 2168–2313 行核对错误、租约和对象保护。

### Press · CMS.Press 与 Press 服务

以下为 E0.B 基线。后续配置事件拆分、去重及冻结验证见 [E6.1 Press](evidence/event-hub-e6-1-press.md)。

- [配置命令](../../backend/api/lib/groupher_server/cms/press/commands/update_config.ex) 事务登记 press.cache_invalidation，键为社区和 operation_ref。present 用 command_id 调 ensure_invalidation，需核对两个引用是否一致，防止补登第二条。[文章派生](../../backend/api/lib/groupher_server/cms/articles/effects/outbox.ex) 249–309 行另按父事件 ID 登记，和 Search、CDN 一起提交。旧失败子项由各自 owner 恢复，重放父项不重置。
- [Press 工作](../../backend/api/lib/groupher_server/cms/outbox/workflow/press.ex) 按社区 ID 重读当前 slug，CMSOutboxPress 在 press 最多 8 次。[HTTP 调用](../../backend/api/lib/groupher_server/cms/press/invalidation.ex) 读内部服务配置，接收超时 5 秒，2xx 作为成功。缺社区或无端点可直接返回通过。非成功响应、鉴权和传输失败进入通用错误路径。当前未见旧 slug、服务接收水位、限流截止或未知对账证明。
- **候选键与期限**。区分配置变更和父事实，按稳定社区、来源实例、目标服务与冻结路由范围认领。若按目标合并，保存覆盖的来源和失效水位。旧路径改名、删除或重建须独立证明原缓存清除。保留配置版本、原 slug、目标部署和清理回执至旧缓存和迟到写均可排除。缺服务需显式区分禁用与故障。最大重试期和旧缓存存活时间待 Press 确认。用 [本地端点测试](../../backend/api/test/groupher_server/cms/press/invalidation_test.exs) 复核失败子项隔离、三路登记回滚和命令重放。

### CDN · CMS 文章与 PublicCache

- 文章派生 article.cdn_purge 使用父事件 ID 和文章资源，携带来源动作、原社区、thread、inner_id、选版和可选 release。[文章工作](../../backend/api/lib/groupher_server/cms/outbox/workflow/article.ex) 100–118 行按原动作计算 tags，CMSOutboxCDN 在 cloudflare_purge 最多 8 次。评论、社区等还有各自直接清理路径，须保留独立责任。
- [Cloudflare](../../backend/api/lib/groupher_server/public_cache/cloudflare.ex) 校验 tags，关闭 HTTP 自动重试，2xx 且 success=true 才确认。429 解析 Retry-After，加入抖动，上限 86400 秒。无有效等待值及其它拒绝走错误路径。若供应商等待超过上限，目标合同须停到完整期限或隔离，不能提前发送。
- [独立 PublicCache 行](../../backend/api/lib/groupher_server/public_cache/persist.ex) 与 [Workflow](../../backend/api/lib/groupher_server/public_cache/workflow.ex) 另以 invalidation_id 领取，PublicCachePurge 使用同队列。默认超时 5 秒、租约 120 秒、最多 8 次、每请求 100 个 tags，见 [DeliveryConfig](../../backend/api/lib/groupher_server/public_cache/delivery_config.ex)。该路径的 dead、delivered 和陈旧锁处理独立，CMS Recovery 不负责重置。需分别核对原子入队、缺失唤醒及死信处理。
- **候选键与期限**。按父事实或独立失效行、原 zone、范围及规范 tag 集合认领。多批保留每批次身份及结果，未清批次不能被其它成功覆盖。保留旧路径、版本、zone、标签和受理证据至缓存与迟到填充可核实。供应商接受清理不证明边缘可见性。最长重试和防重窗口待 CDN owner 核实，结果未知先对账。用 [限流测试](../../backend/api/test/groupher_server/public_cache/cloudflare_rate_limit_test.exs) 与 [评论清理重放](../../backend/api/test/groupher_server/cms/comments/review_blocks_test.exs) 检查等待和检查点。

### Review · CMS.Review、ReviewBot 与 AI

- [请求](../../backend/api/lib/groupher_server/cms/review/requests.ex) 在资源事务替换旧请求并登记 cms.artiment_review，键为 request_id。Post 评论另从冻结的 comment.post_created 检查点生成请求及子任务。CMSArtimentReview 在 cms_review 最多 3 次。当前请求完成时直接确认，过期或替代返回 stale。人工恢复核对原请求、操作、当前目标及私有输入，已完成结果不恢复正文。
- Requests.run_current 领取后签发媒体 URL，再经 [ReviewBot](../../backend/api/lib/groupher_server/review_bot.ex) 85–120 行按系统及可选社区层调用 AI，最后 [Results](../../backend/api/lib/groupher_server/cms/review/results.ex) 锁定当前版本再应用。运行中请求可再次进入处理。供应商调用成功后本地确认丢失，或系统层成功后社区层失败，都可能重复提交。旧结果被拒绝只能保护本地应用。
- **候选键与期限**。请求实例、原范围、选版、策略和具体层次分别核对，冻结模型配置及尝试引用。只保存允许保留的最小结果和对账证据。私有 payload 现有 86400 秒期限，日常清理针对未替代的 queued/running 请求，不能据此推断全部历史已清除。超过期限禁止新调用或恢复正文，迟到结果按持续授权重新核验。供应商幂等期与可查询能力待 AI owner 确认，缺证冻结。用 [恢复测试](../../backend/api/test/groupher_server/cms/review_recovery_test.exs) 和 [请求测试](../../backend/api/test/groupher_server/cms/artiment_review_test.exs) 检查旧版本、过期及回滚。

### Email · Messaging 与 DeliveryMan

- 当前 [Notice 投递键](../../backend/api/lib/groupher_server/messaging/notices/delivery.ex) 保护站内消息事务。未在本次路径找到可接管的通知邮件生产、冻结包、供应商受理或恢复入口。按 [MSG5 目标](messaging.md) 单独验证。
- **候选键与期限**。Messaging 在原消息事务登记收件人、原 Notice、渠道和投递范围。仅邮件也可存在，不增加未读。冻结前复验授权实例、偏好、地址和排期，固定 Attempt、包项及供应商请求键。DeliveryMan 只执行冻结尝试。全局关闭、撤权、退订和地址变更分别核验。未知或已受理包不能拆发，回调按供应商账户和事件身份去重。
- 供应商幂等、查询期限及已受理防重保存期由 04 与渠道 owner 确认。超出有效期终止未提交项，未知保留最小防重及受理核对证据，禁止自动清除或重发。回档须先核对回档域外受理、未知及撤权记录。见[渠道合同](../feature/messaging/roadmap/inbox-and-delivery.md#供应商回调与对账)。

## 实施与静态检查

沿用现有 [v2 清单](event-hub-inventory.json) 的事件、调用和队列映射，E0.B 补目标级判断。根目录 `pnpm report:event-hub` 在该基线列出 28 条路由、49 条路径，漏登、未知、重复及未归属均为空。它只核对已知调用和路由，不能证明直接 HTTP、动态调用和供应商端结果。Email 尚无现役行。后续逐来源核对 [WorkerRegistry](../../backend/api/lib/groupher_server/cms/outbox/worker_registry.ex)、事件投影、恢复分支、调度和清理入口。退役时同步调整清单、模块边界、测试、检查豁免及运维查询。

## 隔离验证与放行

从仓库根目录执行：

```bash
python3 scripts/experiments/event-hub/e0b_directed.py
```

[独立验证](../../scripts/experiments/event-hub/e0b_directed.py) 仅用 Python 标准库、可回收的临时 SQLite 和内存替身。每次重开连接模拟提交后的读取。八项测试通过，覆盖七类合成目标、交接回滚和丢唤醒、过期接管、目标变更、冻结后退出、受理响应丢失、精确尝试对账、越权与重提代次、延期、兄弟工作隔离和邮件包部分撤权后的冻结保留。时钟和期限均为夹具。未编译后端、访问项目数据库或真实外发。此结果只证明模型反例，不能签收真实恢复。

1. E6.1 前各 owner 提交真实事务与队列证据，核对源记录、持久工作、唤醒、尝试与最终结果。模拟提交前后进程退出，确认已交接后只由领域恢复。逐项验收真实入口、原键、重试期限、状态守卫、未知冻结、凭据清理和授权重提。
2. 外部调用在短事务外。先持久化冻结尝试，断连或本地确认丢失时保留原键及未知状态。只在原请求一致、授权成立且幂等保障有效时允许同键重试。查无记录、旧执行者退出或租约超时均不足以解冻。人工重提也须核对原始尝试与失败代次。
3. 生产前按 worker、事件类型、目标和失败代次核对待执行、领取中、重试、终态、未知、人工补偿和历史重投。停旧生产、保留混合工作并逐项核对未结证据，禁止清空共享队列。现有最长重试期、供应商受理能力、生产在途及清理期限未签认，五类目标均暂停接管。
