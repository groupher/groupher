# Interaction 与 Monitor V3 迁移集成

> 状态：current

上游 `5996cf69d` 已占用 `20261220000100`（Monitor scheduler cursor）。Interaction 在实验分支曾以相同版本创建可靠来源、Todo、统计及消费代次。正式分支保留上游 migration 原文件，将 Interaction 前置 migration 移至 `20261220000101`，位于下一项 `20261220000200` Analysis 之前；DDL 内容保持一致。

## 迁移目标与旧实验库处置

- 新空库和仅应用上游的数据库走普通 Ecto migration，无须修改账本。版本 `20261220000100` 对应 Monitor，`20261220000101` 对应 Interaction。
- 已应用旧 Interaction 版本且未执行 Monitor V3 的实验库，其 `20261220000100` 是 Interaction DDL。先停该隔离库的所有写入、备份并复制到独立目标。在副本确认旧 schema、`cms.interaction_events` 等完整表及后续版本存在、Monitor scheduler 列尚未创建、`20261220000101` 尚无记录。仅此条件下，在独占事务将旧账本一行 `20261220000100` 改为 `20261220000101`，保留 `inserted_at`，再走正常 Ecto 迁移补齐 Monitor。迁移完成后比较 Interaction 来源/Todo 行数与身份指纹、Monitor scheduler 列、两个版本及再迁移无待执行项。
- 上游数据库已具有 `monitor.detector_states.scheduler_until`，即使没有 Interaction 表，亦不得调整其上游账本。如果出现两份结构均存在、部分结构、或两份账本身份不明，先在副本核对实际 DDL 与数据归属，不能仅凭版本号推定。

既有实验原库保留原记录和数据，本次演练使用副本；正式生产迁移需独立批准。旧 A0 版本冻结报告中的历史 migration 编号保留原语义。
