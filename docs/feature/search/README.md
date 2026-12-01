# Search

> 状态：current

GraphQL 从 [Search resolver](../../../backend/api/lib/groupher_server_web/resolvers/cms/search.ex) 调用 `CMS.search_communities` 或 `CMS.search_artiments`，内容搜索接收 query 与分页参数。修改结果时核对 [GraphQL 查询测试](../../../backend/api/test/groupher_server_web/query/cms/search_test.exs)，修改索引更新时核对 [Outbox 测试](../../../backend/api/test/groupher_server/cms/search_artiments/outbox_test.exs)。

- [`roadmap/artiments-refactor.md`](roadmap/artiments-refactor.md)：Artiment 搜索链路重构方案。

- [Article 公开正文 R3](../../migrations/article-public-body-r3.md)：Indexer 沿 Gate / FrontDesk 读取 PublicBody；Article 容量统计不扫描历史正文。Comment 总容量接口的既有缺口另列。
