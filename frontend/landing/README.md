# Groupher Landing

`frontend/landing` is Groupher's public marketing and product-information site.
It owns landing-page routing, metadata, static/public assets, and its deployment
adapter; it does not own authenticated community product behavior.

## Position in the system

```text
Visitor -> Edge Router -> Landing/TanStack Start static output -> marketing pages
                              |
                              +-> narrow Core UI/platform reuse
                              +-> explicit product links to Main/Auth/Apply
```

Landing should remain independent of heavy Dashboard, editor, Widget runtime,
and authenticated store graphs. Shared assets are synchronized through the
repository asset scripts rather than imported from another app's build output.

## Local development and validation

```sh
pnpm --filter @groupher/frontend-landing run dev
pnpm --filter @groupher/frontend-landing run type-check
pnpm --filter @groupher/frontend-landing run format:check
pnpm --filter @groupher/frontend-landing run build
pnpm --filter @groupher/frontend-landing run deploy:worker:dry-run
```

TanStack Start 在构建时预渲染 `/`、`/pricing`、`/book-demo` 和 `/brand`。

The deployable boundary is the default Worker's assets directory under
`.cloudflare/output`; the generated prerender Worker exists only for the build
and is not deployed. Public Vite assets use `/landing/assets/*`, which the Edge
Router and local Gateway map to the static bundle's `/assets/*` path.

The target deployment is the `landing` Worker Static Assets project configured
by `cloudflare.config.ts` and built through the Cloudflare Vite plugin. Local
development also exposes `/health` for Dev Hub and local Status checks;
production availability is covered by Edge Router health and Gatus page probes.

## Related documentation

- [`docs/deploy/README.md`](../../docs/deploy/README.md)
- [`docs/architecture/platform/links.md`](../../docs/architecture/platform/links.md)
- [`docs/architecture/ssr-theme.md`](../../docs/architecture/ssr-theme.md)
- [`docs/migrations/tanstack/landing-rewrite.md`](../../docs/migrations/tanstack/landing-rewrite.md)

## 图标

[品牌素材页](src/widgets/Brand/index.tsx)在 `/brand` 并排展示 Groupher 和 Groupher Lite 的浅底与深底效果。两个版本的 SVG 预览和下载均使用 `@groupher/icons` 的资产。

React 控件使用 `Icon.*` 渲染系统图标，使用 `Logo.*` 渲染品牌图形。Edge Router 在 Landing 域名的 `/icons/*` 提供已发布资源。改动后从仓库根目录运行 `pnpm check:icons` 和 `pnpm build:prod:landing`。

[图标维护与发布指南](../../docs/icon/README.md)
