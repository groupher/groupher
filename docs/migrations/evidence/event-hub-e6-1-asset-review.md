# E6.1 Asset 与 Review 领域交接

基线 0c0ab2057。b496 独立测试库 groupher_groupher_cb917718_cb917718ca377113_test，127.0.0.1:5432。每轮先核对实际 Repo.config 与本树登记，显式 MIX_ENV=test，使用 02 后端调度额度。场景按原生业务事务验证，手动 Oban，测试端点限定本地。无新表、队列、定时任务或生产装配。

## 交接与证据

[原 Outbox](../../../backend/api/lib/groupher_server/cms/outbox/directed.ex)核对原操作、业务键、版本、Worker、全部投影和对应队列在途任务。领域 Effects 在调用方事务写入现有事件，定向合同用 directed=v1 区分，复核必须通过才可确认。缺任务时仅通过原 Worker 重新登记。原业务入口与候选交接不可并行登记。提交前出错须由事务所有者回滚。已交接后由领域调度负责，普通待办不重新执行已完成的 WorkItem。

- [Asset](../../../backend/api/test/groupher_server/cms/assets/provider_failure_test.exs)使用原注册、用量补齐及软删除事务。核对原社区、删除时刻、存储、对象键、公开引用和删除端点摘要。软删除和意图一起回滚。同一操作重登保留一行和一条任务，操作变更、目标变化或唤醒缺失拒绝确认。供应商 503 经本地替身返回，保留原尝试身份与失败代次，重复 Worker 不再发送。原命令仍由现役 Effects 负责，候选入口为 CMS.Assets.handoff_delete/2 与 verify_delete/2。
- [Review](../../../backend/api/test/groupher_server/cms/review_recovery_test.exs)在原请求事务使用 directed: true，私有输入仅留在审核请求。确认时复核请求身份、原操作、当前内容、范围、策略和有效期。回滚撤销原请求及意图，同请求重复登记保持同一任务。已领取且结果未知时禁止再次调用。候选入口为 CMS.Review.handoff_review/1 与 verify_review/1，禁止与延迟唤醒合用。
- 两路分别移除本次任务，模拟超过宽限期，连续两次调用原 ScheduleCheck，仅补一条任务。未知结果冻结为 external_unknown，保留尝试及代次，拒绝普通重投。已领取超时按未知处理，不能凭租约到期推断供应商未受理。

## 原生验证与 SQL

从 backend/api 运行：

```sh
MIX_ENV=test mix test ./test/groupher_server/cms/assets/provider_failure_test.exs ./test/groupher_server/cms/review_recovery_test.exs --seed 101730
```

单次 SqlCapture 窗口，排除事务控制，含首次准备开销。首次交接运行发现 Outbox 将布尔值转换为字符串，改用版本标记。边界检查要求写入由各领域 Effects 持有，已调整。采样时两组共 17 项通过，4.3 秒。所有窗口 collected，未归属为零。移除临时采样后，同种子合跑上述两组和 Press、ScheduleCheck 共 44 项，4.2 秒，全部通过。

| 窗口                     | 业务 SQL |   μs |
| ------------------------ | -------: | ---: |
| Asset 软删除、登记与复核 |       15 | 5586 |
| Asset 补缺唤醒           |        5 | 2867 |
| Review 创建、登记与复核  |       13 | 8563 |
| Review 补缺唤醒          |        5 | 7655 |

## #730 复核

交接复核按严格 JSON 规范化请求和策略，接受图片身份的 atom 键及持久化字符串键，拒绝重复键和实际内容变化。唤醒仍限定原两个 Worker，使用 Jobs.Workflow.outbox_new/2 构建任务。dev 静态命令图通过，306 个入口、25645 条边、149 条管线，未解析调用为零。

仅明确发生在供应商调用前的准备失败按原原因处理。Asset 端点漂移保留 5605，恢复原地址并重新校验后才可重投。Review 图片签名失败保留 7503，回滚领取并保留原请求。已在途及外部结果不确定的尝试仍冻结。

四组回归含 Press 和 ScheduleCheck，种子 101730，46 项通过，7.4 秒。专属空库 groupher_meh02_cb917718ca377113_730_test 中对三项定向用例单次采样，2.0 秒，五个窗口均 collected，未归属为零。排除事务控制，包含首次准备开销。

| 窗口                      | 业务 SQL |    μs |
| ------------------------- | -------: | ----: |
| Review 有图交接           |       13 |  5470 |
| Review 签名失败及领取回滚 |        8 |  6661 |
| Review 重投               |       12 | 10353 |
| Asset 地址漂移拒绝        |        4 |  2819 |
| Asset 恢复地址后重投      |       10 |  3425 |

## 放行边界

本轮只验证受控事务及领域调度。真实来源和 EventHub 监听接线由 07 另验。还需核对生产在途、Asset 过期上传、供应商账户与存储归属、对象重新占用竞态、外部幂等期和物理删除对账。Review 仍需逐层冻结模型、策略与供应商尝试，验证替代请求、迟到结果和期限清理。未知结果和历史凭据保留至对账完成。外部受理、长期防重、清理期限和真实权限仍待签认，未放行生产切换。
