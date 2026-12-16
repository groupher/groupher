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

## 集中静态资源

Gallery Worker 从静态绑定读取 Gallery 页面和预览，从 R2 读取公开根路径资源。Gallery 构建不会写入资源桶。可选目录由 MarkerPicker 打开后从同源 `/icons/manifest.json` 读取。已保存值继续使用稳定的 `/icons/<provider>/<name>.svg`。

在仓库根目录生成隔离产物。输出目录应为新目录。

```sh
node frontend/icons/distribution/build.mjs .playwright/icons-release
pnpm --filter @groupher/import exec wrangler deploy --dry-run --env preview --config "$PWD/frontend/icons/app/wrangler.jsonc"
```

发布任务先校验内容哈希并上传对象，随后使用 R2 的条件写入切换 `current.json`。稳定 URL 按 ETag 重新验证，带哈希的 Sprite 可长期缓存。线上探测失败时，发布器用本次提交的 ETag 恢复旧清单和旧稳定 URL，并保留发布窗口内可能已经保存的新 SVG 地址。保留桶中的历史对象，即可继续为旧会话提供此前的哈希 URL。

隔离预览使用 `groupher-icons-preview`。正式工作流的 `icons-production` 环境需要 Cloudflare Worker 发布权限，以及只对 `groupher-icons` 资源桶生效的 S3 凭据。宿主发布前核对 `/release-ready.json` 的输入摘要、线上稳定 Logo Sprite 的内容和清单。资源探测期间该接口返回 503，探测通过才更新就绪记录。如果发布进程在两分钟内未完成，Worker 自动恢复最近已验证的清单和就绪记录，保留新建的 Marker 稳定地址及许可。工作流对比最新 dev 和线上发布摘要，静态资源验证成功后才激活新版 Gallery。首次发布时，如果正式域名尚未提供就绪接口，工作流先在 `icons-release-probe.groupher.workers.dev` 对正式桶做公网探测，随后激活正式 Gallery 并复核正式域名。

正式资源桶和凭据就绪后，首发工作流自动创建或更新独立探针 Worker。探针只绑定公开图标资源所在的桶，不上传 Gallery 静态文件，不接管正式域名，保留该入口用于首发重试。每次发布任务结束前都会复核正式首页、Gallery 摘要、审计页屏蔽和资源就绪记录。资源失败回滚时保留可能已被保存的 Provider SVG 和对应许可，新版独立 Logo 路径随对应发布回滚。

仅改 Gallery 界面时更新 Gallery 摘要。仅供 CDN 分发的生成 SVG 改动只更新资源摘要。Gallery 构建也读取的输入会同时影响两个摘要，例如 Gallery 自带的 Logo Sprite 和用于预览的 Provider 素材。只改 Gallery 或 CDN 专用 SVG 时，四个业务宿主的构建及部署路径过滤器会跳过该改动。
