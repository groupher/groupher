# Icons Gallery

> 状态：current

Gallery 浏览站点图标、固定品牌与 IconHub 素材，可按用途和分类筛选、调整尺寸和主题、复制
`Icon.*`、`Logo.*` 业务示例、原生 HTML、Lit 或稳定 CDN 地址，并在 Compare 检查 Provider 覆盖。默认 Provider 的选择由共享包配置控制。

```sh
pnpm dev:icons
pnpm devhub url icons-gallery
pnpm --filter @groupher/icons-gallery run build
```

在当前 checkout 启动 Dev Hub 后，使用 `pnpm devhub url icons-gallery` 返回的本地地址。
主工作区默认地址为 `https://icons.groupher.localhost/`，独立 worktree 的域名由 Dev Hub 分配。
系统图标随各宿主构建，Gallery 提供预览、浏览和验收入口。

## 公网静态发布

公网入口为 [icons.groupher.com](https://icons.groupher.com/)，使用本目录的
[Workers 静态资源配置](wrangler.jsonc)。从仓库根目录构建并部署 Gallery。

```sh
pnpm --filter @groupher/icons-gallery run build
pnpm --filter @groupher/import exec wrangler deploy --config "$PWD/frontend/icons/app/wrangler.jsonc"
GALLERY_URL=https://icons.groupher.com pnpm exec playwright test -c frontend/icons/app/e2e/playwright.config.mts
```

公网产物提供图标浏览、搜索、复制及对比。稳定资源由[集中分发](../../../docs/icon/roadmap/target.md#公网路径与独立发布)提供，Gallery 保留自身预览资源。调用位置、重复项、未解析引用与 Bundle 证据
通过内部开发 Gallery 的 Audit 使用[本地报告](../README.md#生成报告)查看。
缺少或已失效的报告会标为待测。

```sh
pnpm exec playwright test -c frontend/icons/app/e2e/playwright.config.mts
```
