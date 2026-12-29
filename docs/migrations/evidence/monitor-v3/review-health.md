# Review 健康与业务事实回归

本轮覆盖 P1-01、P1-04、P2-02、P2-03。基准 `8d4894542`；先补失败回归，修复后专项与综合结果由最终审查报告归档。

## 失败证据

- `review-all-red.log`：真实 CommunityFindings Job 在 Collector 刚启动时没有产生 Ticket Finding；历史 A 未恢复但窗口内 B 恢复导致错误关闭；停调度仍显示 valid。
- `review-health-coverage-red.log`：历史窗口遇未来故障错误返回 `collection_failed`。首次夹具缺少 topology_reason 已修正，正式红证据为真实资格断言失败。
- Command 真实 Job 使用 CommandReceipt 权威回执，明确确认后下一轮恢复，不注入 coverage。

## 实现边界

Logs 的完整窗口覆盖仍用于无异常声明。具体持久化失败、逐项权威恢复可以独立于整段采集证明：Command 核对完整回执身份；Ticket 合并当前失败和历史证据引用，逐项核对 change_id 的 published/rebuilt。历史引用丢失、超留存或影响未知不当作恢复，也不使用其他工单的成功覆盖它。

采集健康每范围最多保存256个不同故障秒，同时保留截断下界。故障按 `[from, until)` 判断；超出健康历史范围保持不可用，不用最后一次故障覆盖之前的故障。未知归属故障单独保存时间资格，社区不获得平台故障计数。

Runs 保留真实 attempt_status，旧成功结果仅将 evaluation_status 呈现为 stale。期限以 completed_until 为基准，重试完成时间不延长旧窗口寿命。依据当前 Cron 间隔加120秒 Attempt 预算：Logs/API 420秒、MCP1020秒。没有改变持久化状态、自动恢复问题或篡改成功时间。

## 数据访问

Ticket 增加历史 Finding 证据引用读取；失败事件查询在现有留存范围内按当前窗口或历史引用取并集，恢复查询按这些 change_id 统一核对。没有按每条事件逐行查询。实际 SQL 次数及耗时以最终专项采样为准。

## 追加回归与计算窗合同更正

- `review-stale-attempt-red.log`：旧成功结果在 running/failed/expired 时未失效。修复后新鲜度独立执行状态；不会把失败或执行超期重命名为成功。
- `review-job-command-red.log`：Command A 滑窗、B 命中再确认错误关闭 A；MCP 受控启动年龄1900/1000秒分别应形成2/1问题，旧日窗均为0。300秒不足覆盖维持0。
- Command 将历史未确认引用与当前事件并集核对实际回执，保留缺失引用未知。sample_count 包含实际核验的历史输入，不能以当前窗口没有事件推作恢复。
- MCP 计算窗更正为按15分钟向下对齐的闭合窗口，入库截止使用本次Job实际now，支持同窗迟到修订。留存仍30天；授权率比较前一同长15分钟。两规则Lifecycle步长同步900秒，最低样本保持原值。完整当前窗口/前后两个窗口暖机期间显式不可用，不伪称日覆盖。再计入Cron等待，重启后最坏约30/45分钟才具备当前/基线覆盖，仍取决于真实投递前沿与样本是否充分。
- MCP 回归仅模拟独立 ProducerHealth HTTP 协议响应，真实运行 SourceHealth、Coverage、ProducerHealth.validate/qualify 与 Job，没有注入 qualification callback。Collector历史起点为显式受控夹具，不能当作真实部署覆盖证明。

最后的历史only Ticket回归在`review-history-samples-red.log`确认失败：有实际核验的历史失败输入，却返回insufficient/sample_count0。样本计数修正为当前窗口全部组件事件数，加当前窗外实际核验的历史事件数；Ticket按event_id去重，避免同一事件多输入重复计数。Command Query一次返回事件与此前已读取的refs，消费者复用，避免重复查询同一baseline。
