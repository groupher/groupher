# Wallpaper

> 状态：current

产品场景见[品牌外观与内容发现](../../product/community.md)。

编辑后的设置经 Wallpaper mutation 保存，发布版本供 SSR 与客户端恢复预览。修改 GPU 效果时同时检查预览和浏览器导出。 [GraphQL 入口](../../../backend/api/lib/groupher_server_web/resolvers/cms/wallpaper.ex) · [着色器专题](shader-preview.md) · [GraphQL 测试](../../../backend/api/test/groupher_server_web/wallpaper_graphql_test.exs)

本目录集中维护 Wallpaper 跨前后端的编辑、保存、预览、SSR、GPU 渲染、响应式构图和导出设计。

- [`save-pipeline-contract.md`](./save-pipeline-contract.md)：保存链路合同。
- [`preview-architecture.md`](./preview-architecture.md)：预览架构。
- [`publish-ssr-hydration.md`](./publish-ssr-hydration.md)：发布、SSR 与 hydration。
- [`browser-export-upload.md`](./browser-export-upload.md)：浏览器导出与上传。
- [`seed-fixture.md`](./seed-fixture.md)：本地与线上 Community seed 的 Wallpaper fixture 与资产边界。

[演进记录索引](roadmap/README.md)

[已发布静态背景空白的排查记录](../../issues/wallpaper-static-background-blank.md)
