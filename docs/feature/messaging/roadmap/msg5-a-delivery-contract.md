# MSG5.a：供应商故障与未知受理合同

> MEH-10 首批隔离实现。覆盖 MSG5.2 的故障分类与冻结主路径；MSG5.a 整体验收仍未完成。

见 [DeliveryMan 目标合同](inbox-and-delivery.md)、[MSG5](../../../migrations/messaging.md#msg5-deliveryman-与渠道) 和 [REL-04/05](../../../migrations/business-scenarios.md#联合故障与恢复反例)。

## 隔离实现

[DeliveryAttempt](../../../../backend/api/lib/groupher_server/messaging/delivery_attempt.ex) 从冻结后的 `unknown` 开始，只允许在串行化边界领取一次首次调用。调用方须核对全包归属、原执行者、原请求、当前渠道和连续资格，并证明首次执行窗口仍有效。领取必须先提交。429 保留脱敏的 Retry-After 秒数；永久拒绝、凭据过期、断连与未分类故障分别记录。以上结果及查无记录均不解除冻结。仅按原尝试唯一关联的受理证据可确认整包；确证从未受理且原键永久封闭才释放。已确认状态不因迟到失败重开。

当前没有可信的供应商幂等、有效期及在途请求覆盖证明，原键重试一律关闭。429 不触发自动重试，Retry-After 也不构成发送授权。受理结果不代表送达。未分类故障不保存原始错误；生产适配器还须规范化供应商引用，并限制其长度和内容。

[测试](../../../../backend/api/test/groupher_server/messaging/delivery_attempt_test.exs) 将应用尝试与供应商账本放在独立 Agent 中，单独计数调用及受理。供应商不替应用去重。测试覆盖受理后断连、本地确认丢失、并发首次领取、人工竞争、独立请求继续、跨身份拒绝、封键释放与迟到失败。串行化和资格证据是测试边界，尚未证明真实持久化及授权并发。

从仓库根目录运行，无需启动应用、访问数据库或调用网络：

```sh
elixir -r backend/api/lib/groupher_server/messaging/delivery_attempt.ex \
  -e 'ExUnit.start()' \
  -r backend/api/test/groupher_server/messaging/delivery_attempt_test.exs
```

## 正式接入缺口

- 基准已具备站内持久化、防重、隔离事实和阅读路径，以及 Oban 依赖；现有 `notice_dedup` 只核对站内写入，不能作为外部受理证据。API 仅发现 Bamboo 测试配置，未发现可复用的正式邮件供应商接入。
- 仍须逐来源联验稳定身份、站内切换和 MSG4.4b，再接入邮件目标、偏好、地址版本及权威连续资格。须实现 Delivery/Attempt/AttemptItem 的事务归属、可靠意图和补扫，核实提交后至实际调用以及暂停恢复的执行边界。
- 须选定服务并核实账户范围、查询一致性、幂等窗口、最大在途时间、最终拒绝/封键能力和回调认证、事件去重与关联；然后验 Retry-After、预算、回调先到/重复/退信，以及自动与人工核对的生产串行化。证据不足的范围保持冻结。值守人员及升级路径尚未确定。
- MSG5.1、MSG5.3～5.7 的排期、合并、恢复、隐私及回档隔离尚待验收；生产放行另需回档域外的受理、未知请求和撤权/删除证据。未接入生产 Worker、路由、凭据或数据库。
