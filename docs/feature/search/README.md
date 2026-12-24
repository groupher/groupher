# Search

> 状态：current

规划中（尚未实施） · [顶层 Search 与产品入口](roadmap/search-context.md) · [QueryBuilder 专题](../../migrations/query-builder.md) · [跨模块任务与验收](../../migrations/frontdesk-project-search.md)

GraphQL 从 [Search resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex) 调用 `CMS.search_communities` 或 `CMS.search_artiments`，内容搜索接收 query 与分页参数。修改结果时核对 [GraphQL 查询测试](../../../backend/api/test/groupher_server_web/query/cms/search_test.exs)，修改索引更新时核对 [Outbox 测试](../../../backend/api/test/groupher_server/cms/search_artiments/outbox_test.exs)。

- [`roadmap/artiments-refactor.md`](roadmap/artiments-refactor.md)：Artiment 搜索链路重构方案。

- [Article 公开正文 R3](../../migrations/article-public-body-r3.md)：Indexer 沿 Gate / FrontDesk 读取 PublicBody；Article 容量统计不扫描历史正文。Comment 容量的旧查询缺口也记录在该文档中。

## 源数据容量

运行 `mix search_artiments.capacity` 查看 Article 和 Comment 的记录数与正文大小。Comment 的总数覆盖全部评论。可搜索评论统计只纳入拥有正文且生命周期为 `visible` 的行，并排除未解除的全局审核限制和 Doc 任一当前绑定社区的审核限制。Article 正文大小按公开纯文本的字节计算，Comment 正文大小按原始 JSON 的字节计算。[查询实现](../../../backend/api/lib/groupher_server/cms/search_artiments/capacity.ex) · [回归用例](../../../backend/api/test/groupher_server/cms/comments/review_blocks_test.exs)
