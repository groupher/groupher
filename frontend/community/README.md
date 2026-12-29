# Community

`frontend/community` 是 Groupher 公共社区的 TanStack Start host。

```text
浏览器请求
  -> Community TanStack route tree
  -> request-local QueryClient / SSR integration
  -> frontend/core reader UI with TanStack Router navigation
  -> frontend/core 公共 reader UI
```

当前 vertical slice 覆盖：

- `/:community/about`
- `/:community/post`
- `/:community/post/:id`
- post masked preview
- `/:community/changelog` and canonical/preview routes
- `/:community/kanban` and Kanban → Post preview
- `/:community/doc` and canonical doc routes
- root health、not-found 和保留路径处理

## 读取身份与缓存

[服务端加载器](src/server/community.ts)通过 [getPrivateRequestToken](src/server/graphql.ts) 获取当前成员凭据。读取到凭据时，响应设置为 `private, no-store`。后续加载器追加缓存标签时必须保留该限制。匿名社区页面按 Cookie 区分缓存，Blog、Changelog 和公开文档导航树使用匿名投影。登录成员能读取获授权的私有文档正文，不代表导航树可以携带凭据。

修改加载器时同步核对[允许读取成员身份的入口](../../scripts/check-community-contract.mjs)，从仓库根目录运行 `pnpm --filter @groupher/frontend-community run check:contract` 和 `pnpm test frontend/community/src/server`，检查匿名、成员、撤权及跨会话读取。

## 本地开发

```bash
pnpm run dev:community
```

默认地址是 `http://127.0.0.1:3007`。生成 route tree、类型检查、格式检查和生产构建
均由该 workspace 自己负责；`routeTree.gen.ts` 是生成产物，不手工编辑。

## 图标

系统图标使用 `Icon.*`，固定品牌图形使用 `Logo.*`。读取已保存的 Marker 时，`IconNode` 用保存的 `src` 解析 Devicon 图片地址，并以 `<img>` 显示。一般图标交给 `IconHub`，按 `provider` 和 `name` 生成同源 `/icons/*` 的 SVG 路径。Phosphor 为当前系统 Provider 且 Marker 匹配默认 `file-text` 时，直接渲染 `Icon.FileText`。改动后从仓库根目录运行 `pnpm check:icons` 和 `pnpm build:prod:community`。发布 Worker 前会校验依赖的图标资源版本。

[图标维护与发布指南](../../docs/icon/README.md)
