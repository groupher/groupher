# Docs

> 状态：current

成员实践如何进入官方指南，见[内容体系](../../product/content.md)与[待讨论的衍生关系](../../ideas/content-evolution.md)。

发布队列时，Docs resolver 调用 `CMS.release_docs_queue`，公开导航随后从 `CMS.public_doc_tree` 读取。修改发布要核对队列 revision、公开树与选定的 Article Snapshot，以及事务回滚后的 Outbox。[发布和读取调用](../../../backend/api/lib/groupher_server_web/resolvers/cms/docs.ex) · [DocTree](../../../backend/api/lib/groupher_server/cms/doc_tree.ex) · [发布、重放与回滚测试](../../../backend/api/test/groupher_server/cms/doc_tree/release_effects_test.exs)

本目录记录 Docs 产品特有的 Tree、Snapshot、Cover、ID 和编辑模型。

- [`nested-group.md`](./nested-group.md)：递归导航与 Nested Group。
- [CMS 展示快照](../display-snapshot/README.md)：共享展示数据的刷新合同。Doc 发布选用的内容版本见 [Article](../article/README.md)。

单篇队列发布时的重复加载、事务边界和分批验收见 [Doc 发布全链路 SQL 重构](roadmap/release-queue-sql.md)。

[演进记录索引](roadmap/README.md)
