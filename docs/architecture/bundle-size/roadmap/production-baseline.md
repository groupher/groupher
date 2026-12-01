# Frontend Bundle Size V2：2026-08-27 Production Snapshot

> 本文记录该阶段的设计与验收范围。当前入口见[模块说明](../README.md)。

> 记录日期：2026-08-27。以下数据来自当前提交 `79d795a94` 重跑的 production build，
> 应用均已使用 TanStack Start/Vite。

> 当前 React 与 Redact 的同源码对比见 [`redact-comparison.md`](redact-comparison.md)。本页是历史快照，
> 不能直接作为 Redact 切换前的对照组。

## 当前数值

主表统计各应用 `dist/client/assets` 下的前端产物，不包含 wallpaper、icon sprite、
图片等静态部署资产，也不包含 server bundle。

| 应用      | 产物文件数 |                      raw |        per-file gzip sum |      per-file Brotli sum |
| --------- | ---------: | -----------------------: | -----------------------: | -----------------------: |
| Landing   |         21 | 1,531,223 B / 1,531.2 KB |     452,181 B / 452.2 KB |     378,180 B / 378.2 KB |
| Community |        100 | 3,461,695 B / 3,461.7 KB |     966,381 B / 966.4 KB |     784,037 B / 784.0 KB |
| Dash      |        308 | 6,016,668 B / 6,016.7 KB | 1,698,103 B / 1,698.1 KB | 1,398,378 B / 1,398.4 KB |

因此，当前可以直接回答为：

- Landing：`452.2 KB gzip`
- Community：`966.4 KB gzip`
- Dash：`1,698.1 KB gzip`

这里的 KB 使用十进制换算，验收以精确字节数为准。

## Revision worker

Community 和 Dash 都会额外部署 revision worker。它不是首屏浏览器 bundle，因此从主表
中拆出：

| 应用      |       raw |     gzip |   Brotli |
| --------- | --------: | -------: | -------: |
| Community | 266,019 B | 68,754 B | 54,639 B |
| Dash      | 266,019 B | 68,754 B | 54,639 B |

如果只做“所有 client 交付文件”的加总，则 Community 为 `1,035,135 B gzip`，Dash 为
`1,766,857 B gzip`；这不是首屏加载量，日常 bundle 对比仍使用主表。

## Landing 首页首屏

Landing 有静态首页，可以从 `dist/client/index.html` 提取真实引用资源。当前首页引用
7 个 JS 文件和 1 个 CSS 文件：

| 范围            |         raw |      gzip |    Brotli |
| --------------- | ----------: | --------: | --------: |
| JS              | 1,140,270 B | 364,576 B | 307,629 B |
| CSS             |   191,902 B |  30,013 B |  23,415 B |
| JS + CSS        | 1,332,172 B | 394,589 B | 331,044 B |
| 首页 HTML       |   359,581 B |  69,861 B |  47,225 B |
| HTML + JS + CSS | 1,691,753 B | 464,450 B | 378,269 B |

所以 Landing 的两个指标要区分：

- 整个应用 client assets：`452,181 B gzip`；
- 首页首次引用的 JS + CSS：`394,589 B gzip`。

Community 和 Dash 当前没有同样形式的静态 `index.html`，主表使用整个 client assets
目录作为稳定的应用级比较口径，不将其误称为某一个页面的首屏传输量。

## Community `/home/post` 首屏

通过当前 production Worker 请求 `/home/post`，统计 SSR HTML 实际引用的 JS 与 CSS
资源。该页面引用 41 个 JS 文件和 1 个 CSS 文件：

| 范围            |         raw |      gzip |    Brotli |
| --------------- | ----------: | --------: | --------: |
| JS              | 1,508,654 B | 361,615 B | 305,193 B |
| CSS             |   188,803 B |  29,199 B |  22,748 B |
| JS + CSS        | 1,697,457 B | 390,814 B | 327,941 B |
| 页面 HTML       |    87,386 B |  23,179 B |  18,475 B |
| HTML + JS + CSS | 1,784,843 B | 413,993 B | 346,416 B |

因此 Community 的两个指标要区分：

- 整个应用 client assets：`966,381 B gzip`；
- `/home/post` 首次引用的 JS + CSS：`390,814 B gzip`。

## Dash `/home/overview` 首屏

通过当前 production Worker 请求 `/home/overview`，统计 SSR HTML 实际引用的 JS 与 CSS
资源。该页面引用 68 个 JS 文件和 1 个 CSS 文件：

| 范围            |         raw |      gzip |    Brotli |
| --------------- | ----------: | --------: | --------: |
| JS              | 1,388,983 B | 322,436 B | 276,778 B |
| CSS             |   188,803 B |  29,199 B |  22,748 B |
| JS + CSS        | 1,577,786 B | 351,635 B | 299,526 B |
| 页面 HTML       |   231,786 B |  54,361 B |  27,906 B |
| HTML + JS + CSS | 1,809,572 B | 405,996 B | 327,432 B |

因此 Dash 的两个指标要区分：

- 整个应用 client assets：`1,698,103 B gzip`；
- `/home/overview` 首次引用的 JS + CSS：`351,635 B gzip`。

## 最大产物

以下是各应用 client assets 中 raw 最大的几个文件，用于定位后续优化方向：

| 应用      | 产物                    |         raw |      gzip |
| --------- | ----------------------- | ----------: | --------: |
| Landing   | `index-Djsn3-AQ.js`     |   603,427 B | 197,445 B |
| Landing   | `routes-Ck5F3Tkv.js`    |   501,606 B | 153,218 B |
| Community | `DocThread-BmWR_wnT.js` |   932,010 B | 281,140 B |
| Community | `query-CYv0flyC.js`     |   652,807 B |  72,896 B |
| Dash      | `editor-BNW__M8u.js`    | 1,331,149 B | 353,822 B |
| Dash      | `constant-_yahMB80.js`  |   837,130 B | 263,802 B |

## 测量方法

每次更新 bundle 时执行对应的 production build：

```bash
pnpm run build:prod:landing
pnpm run build:prod:community
pnpm run build:prod:dash
```

然后统计 `frontend/<app>/dist/client/assets` 下的文件，分别计算 raw、逐文件 gzip 和
逐文件 Brotli 的字节数总和。Community 与 Dash 的
`dist/client/worker-revision-diff.js` 单独记录。该方法适合稳定比较构建产物，不等同于
线上 CDN response size、浏览器缓存后的请求量或浏览器实际完成的首屏 waterfall。
页面首屏数据则来自 production Worker 返回的 SSR HTML，只统计 HTML 中实际引用的 JS/CSS
文件，并将 HTML 自身单独列出。
