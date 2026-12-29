# 第二轮 Logs 未决身份与证据回归

基线 `324725cbe`。本组对应 P1-01（历史过留存压制独立新异常）和 P2-02（历史证据被当前计算窗口裁掉）。

## 先红证据

`r2-initial-red.log`确认四条真实 Repo→Detector→Lifecycle→Finding/Evidence 串联回归失败：未恢复A过留存后B不能发布；已经恢复A过留存后B仍不能发布；保留中A与B一起导致active时，A无法实际下钻；Command同样被过留存旧引用压制。另增加Command回执结果过期/保留中A实际下钻和真实迁移升级回归。

## 当前合同

- 原始 Evidence 成员、当前 outstanding 身份和当前窗口候选分开。`evidence_metadata.outstanding`按事件身份保存完整已验证事实；Command保留完整回执身份及operation_ref，Ticket保留change_id与ticket_id。
- 原始事件过留存不删除当前未知事实；也不阻止独立的新B发布。未知A仍需权威确认，不会因B恢复而自动消失。
- 明确恢复的旧状态不重新成为未决事实；同窗口修订从 DetectorState 的窗口前 baseline 恢复未决集合，人工Resolved/Ignored不视作业务恢复。
- Evidence由固定成员身份约束，保留社区/环境授权、发生上界、入库截止点及当前留存；当前计算window.from不再裁掉已发布的历史成员。返回独立 evidence_complete，未知anchor与留存缺失不能冒充完整证据。
- 新迁移 `20261219000200` 将存量 Logs Finding、recurrence及DetectorState两类快照初始化为canonical身份；原始成员不可还原时显式unknown，不做运行时旧身份猜测。

## 验证边界

真实迁移Runner回归构造旧格式已知/未知/明确恢复成员、嵌套状态与recurrence，升级后继续真实扫描B并检查未知历史不会被误恢复。最终专项、综合回归和SQL实测记录由主代理合并。

## 最终专项结果

- `r2-command-expired-red.log`：真实旧回执首次未确认、当前结果已过期，B确认后的下一窗口错误关闭A，0/1通过，最终active断言失败；未将初始夹具失败当作业务复现。
- `r2-logs-detected-red.log`：保留中A回执过期后随B发布，实际Evidence的detected_status丢失为nil，0/1通过。
- 修复后`r2-logs-frozen-green.log`：**24/24通过，5.8秒，max_cases2**。包含真实0002迁移Runner、存量known/unknown/明确恢复成员、recurrence和State嵌套初始化；原operation_ref断言保留。

Command仅将“此前已发布仍未被权威confirmed的事实”和“当前已证实候选”并入新快照，不把当前无关未知事件当作异常证据。outstanding同时保留原detected_status/operation_ref，回执结果过期、无法查证和身份不匹配不会静默丢弃旧未决身份，也不会猜测成新检测状态。
