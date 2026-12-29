# Review：范围与展示合同回归

基线：`8d4894542`。本轮按先红后绿执行，不改变原有验收结果的历史记录。

## P1-02：社区 MCP 检测时间

`monitor_review_scope_test.exs` 通过真正 GraphQL 嵌套字段读取两个社区、平台的不同成功时间，另验证未检测社区返回 null、无权身份拒绝。统一红跑 `review-all-red.log` 中社区收到平台时间而失败。修复后父级成功结果携带已授权范围，Resolver、Facade 与 Query 明确传递范围；缺少父级范围不读取平台。Overview 与 Findings 都沿用此合同。测试使用唯一环境身份避免其他夹具干扰。

## P2-04：API Evidence 检测时间

`api_detector_test.exs` 先断言候选证据绑定生成时间，再将 Finding 的 computed_at 推进十分钟，读取经过 JSON 持久化形式的原证据，要求 detected_at 保持不变。统一红跑同时发现时间缺失和十分钟错误覆盖。

当前证据成员 metadata 保存检测时 UTC 时间，读取直接使用该时间；computed_at 保持最近计算语义。此时间与 detected_record 一同进入修订前快照，保留或恢复旧证据时不会伪造新生成时间。没有增加历史版本表或旧格式兼容分支。

## P2-05：运行状态展示

`DetectorRunStatus.test.tsx` 新增后端 expired、valid、stale 三种状态；旧代码 3 失败 / 1 通过，修复后 4/4 通过。红绿日志分别为 `.playwright/monitor-v3/review-p205-red.log` 和 `review-p205-green.log`。补齐中英文文案；执行成功与结果过时分别显示，后端已判 expired 不再落入 unknown。

Dash TypeScript 检查通过（`review-contracts-dash-types.log`，仅现有依赖 registryRoutes 提示）。后端绿跑及综合回归由主代理统一登记，不以组件专项替代整体验收。

主代理第二轮 `review-round2.log` 中，本组 GraphQL 范围 1 项及 API Detector 4 项全部通过；该联合批次整体为 26/30，另外四项属于仍在修复的健康与锁期限问题，不能称联合验收已通过。本组最终综合结果以主代理最终登记为准。
