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

本地开发：

```bash
pnpm run dev:community
```

默认地址是 `http://127.0.0.1:3007`。生成 route tree、类型检查、格式检查和生产构建
均由该 workspace 自己负责；`routeTree.gen.ts` 是生成产物，不手工编辑。

## 图标

系统图标使用 `Icon.*`，固定品牌图形使用 `Logo.*`。已保存的 Marker 通过 IconHub 按原路径显示，公开资源由同源 `/icons/*` 提供。改动后从仓库根目录运行 `pnpm check:icons` 和 `pnpm build:prod:community`。发布 Worker 前会校验依赖的图标资源版本。

[图标维护与发布指南](../../docs/icon/README.md)
