# Lifecycle

> 状态：current

例如把社区设为 `read_only` 后，公共列表仍可读，写入能力随状态变化。状态、blocker 和转换由 Communities.Lifecycle 维护，Gate 负责将状态和 actor 条件应用到查询。[状态与能力](../../../backend/api/lib/groupher_server/cms/communities/lifecycle.ex) · [查询调用方](../../../backend/api/lib/groupher_server/cms/gate/scope/community.ex) · [转换与可见性测试](../../../backend/api/test/groupher_server/cms/communities/lifecycle_test.exs)

- [`contract.md`](./contract.md)：Community Lifecycle 当前状态与转换合同。
- [`roadmap/transition-contract-improvement.md`](roadmap/transition-contract-improvement.md)：Transition contract 改进方案。

Gate 的准入与读取范围合同位于 [`feature/gate/`](../gate)。
