# Post 话题订阅

本地实现与联合验证入口见[订阅指南](README.md)和[匹配合同](roadmap/matching.md)。部署须显式启用 Post 订阅及话题。全文还需 Search 接管写入并追平原实例。

[本人管理](../../../frontend/core/unit/CommunitySubscription/TopicManager.tsx)通过[GraphQL 操作](../../../frontend/core/schemas/pages/postTopics.ts)读取当前社区的条件。首次创建使用三个零值，后续操作传当前容器修订。暂停仍占用额度，取消再创建产生新条件。请求由[解析器](../../../backend/api/lib/groupher_server_web/resolvers/cms/topics.ex)绑定当前账号、社区和 Post 类型。重试复用命令身份，返回原回执及当前条件。

[选版事件](../../../backend/api/lib/groupher_server/subs/topic_events.ex)在发布事务中记录原实例、域边界、选版序号和三维修订。[扫描](../../../backend/api/lib/groupher_server/subs/topic_scan.ex)以条件 ID 分页，未就绪条件单独续查。[历史核验](../../../backend/api/lib/groupher_server/subs/topic_history.ex)从原首发开始按正式选版顺序校验，缺失版本保留待查。每版调用 Search 批量匹配，取当前连续命中后缀中的最早合格触发。已有 Match 按条件、实例与目标防重。站内投影和邮件冻结前须重新核验原依据。

[规则测试](../../../backend/api/test/groupher_server/cms/communities/subscribe/topic_rules_test.exs)覆盖乱序、缺证和渠道边界。[管理测试](../../../backend/api/test/groupher_server/cms/communities/subscribe/topic_commands_test.exs)覆盖读回、重放及跨账号隔离。正式选版事务、索引追平、编辑提及合并及私有成员撤权依赖联合版本验收。

## 永久下线

按社区执行 `mix subs.retire_topics COMMUNITY_REF 0`，用返回的 `next` 继续，直到为空。每页最多检查 32 条。仅 Search 显式声明为 `retired` 的字段会结束原条件，保存下线时间，关闭原渠道并在同一事务登记撤权重查。临时不可用或缺少声明时保留条件。失败可重试原页，已结束条件不会再次变更。当前权威字段表没有永久下线项。
