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

TanStack Start 在构建时预渲染 `/`、`/pricing`、`/book-demo` 、`/oss` 和 `/brand`。

The deployable boundary is the default Worker's assets directory under
`.cloudflare/output`; the generated prerender Worker exists only for the build
and is not deployed. Public Vite assets use `/landing/assets/*`, which the Edge
Router and local Gateway map to the static bundle's `/assets/*` path.

The target deployment is the `landing` Worker Static Assets project configured
by `cloudflare.config.ts` and built through the Cloudflare Vite plugin. Local
development also exposes `/health` for Dev Hub and local Status checks;
production availability is covered by Edge Router health and Gatus page probes.

## Embedded community updates

Set `VITE_GROUPHER_WIDGET_ID` to the public installation ID copied from Dash, then rebuild Landing. Add the Landing origin to that installation. Rotating the ID immediately invalidates existing snippets. Set the new public ID in the Landing build environment, then rebuild and redeploy Landing. For local development, update the managed Landing service environment and restart Landing through Dev Hub. 配置安装 ID 后，Landing 在右下角显示悬浮按钮，并加载 classic loader。 The hashed Widget module and its styles load on first click. Both local startup and the production build copy the public loader and its reachable assets to `/widget/`. See the [Widget installation guide](../../docs/widget/README.md).

## Related documentation

- [`docs/deploy/README.md`](../../docs/deploy/README.md)
- [`docs/architecture/platform/links.md`](../../docs/architecture/platform/links.md)
- [`docs/architecture/ssr-theme.md`](../../docs/architecture/ssr-theme.md)
- [`docs/migrations/tanstack/landing-rewrite.md`](../../docs/migrations/tanstack/landing-rewrite.md)

## 图标

[品牌素材页](src/widgets/Brand/index.tsx)在 `/brand` 并排展示 Groupher 和 Groupher Lite 的浅底与深底效果。两个版本的 SVG 预览和下载均使用 `@groupher/icons` 的资产。

React 控件使用 `Icon.*` 渲染系统图标，使用 `Logo.*` 渲染品牌图形。Edge Router 在 Landing 域名的 `/icons/*` 提供已发布资源。改动后从仓库根目录运行 `pnpm check:icons` 和 `pnpm build:prod:landing`。

[图标维护与发布指南](../../docs/icon/README.md)
