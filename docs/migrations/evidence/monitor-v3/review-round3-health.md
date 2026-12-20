# 第三轮 Logs 恢复基线与 MCP 部分留存

基线 `c736180f4`。本组负责两项合同，不改变采集资格或检测器参数。

## 先红

- `r3-health-red.log`：真实 Command Receipt/Logs/Detector/Workflow 连续 W1 命中、W2 明确恢复、W3 样本不足后，W4 新异常 B 发布；B 确认后旧 A 因过留存/回执过期被错误复活，最终 active 仍 true。
- MCP 初次缺 duration_ms 的夹具错误不算产品红。修正后 `r3-retention-red.log` 确认完整20成员快照中4个过留存、16个仍可读时 evidence_expired 错误返回 false。

## 修复边界

Logs 读取当前已持久化 Lifecycle 分组 active=false，持续保留已经确认恢复的语义，不因最近一次 evaluation_status 变成 insufficient 而重新加载旧未决身份。同窗口修订仍从窗口前 group_baseline 恢复，归档证据不删除。

MCP 当快照发生窗口跨过留存边界时，核对固定成员在当前授权范围、入库截止及留存范围内的实际可读数。任何成员被留存裁掉均提示 evidence_expired；evidence_complete 仍表示检测时成员集合是否完整，二者独立。普通未跨留存的15分钟窗口无新增SQL；跨留存读取增加一次有界成员计数。

验证同时覆盖 original 与 recurrence，以及 group 首次出现时间很旧但20成员均可读时不能误报过期。GraphQL evidenceExpired/evidenceComplete 与领域结果一致。

## 专项结果

- Logs 连续窗口真实链在 `r3-health-green.log` 通过，1/1。
- MCP 原始快照领域及 GraphQL、recurrence部分过期、20成员全可读反向校验在 `r3-retention-green.log` 通过，1/1、1.5秒、max_cases2。
- 新增recurrence夹具起初遗漏recurrence_release导致数据库成对字段约束失败；仅补齐与Call相同的release，保留全部断言，不把夹具错误当成产品红。

域专项阶段未启动服务或重置数据库。后续成熟Monitor172/0、完整空库3610/0及原生9/9均已通过，运行恢复与本地提交统一见[第三轮验收](review-r3-fixes.md)。

### 最终夹具真实性收紧

复核发现首个MCP专项用例将4条31天前、16条近期记录放在31天宽窗口，未准确模拟15分钟计算窗口跨留存边界。最终夹具已收紧为900秒：发生窗口为当前30天留存边界前后各450秒，4成员在边界前300秒，16成员在边界后300秒；发生窗口、入库截止、计算时间与recurrence边界一致。反向校验的20条成员也全部位于同一900秒窗内。产品未变；上述首次1/1绿色属于收紧前夹具，收紧后的900秒夹具已进入最终Monitor172项专项及3610项完整回归并全部通过，区别于首个宽窗专项结果。
