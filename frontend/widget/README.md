# Groupher Widget

The Widget runs inside a customer page. Dash supplies the public installation ID and the fixed script URL. 每页粘贴一次脚本，Widget 会自行显示悬浮球。

```html
<script
  defer
  src="https://groupher.com/widget/v1.js"
  data-widget-id="w_AAECAwQFBgcICQoLDA0ODw"
></script>
```

The floating button loads the hashed module on first use. The runtime mounts a Shadow DOM panel under the Widget host, fetches WidgetBootstrap from the loader origin and reads enabled views on demand. API requests use the installation ID, omit credentials and execute registered GraphQL operations. Links open community details in a new tab. For SPA teardown, dispose the installation using `window.__groupherWidgetLoaderState?.dispose()`.

The Dev Hub widget sandbox demonstration accepts a real installation ID and loader URL. Register the page origin in Dash before testing. E2E evidence requires a browser outside the Groupher origin.

```sh
pnpm --filter @groupher/widget run dev
pnpm --filter @groupher/widget run test
pnpm --filter @groupher/widget run type-check
pnpm --filter @groupher/widget run format:check
pnpm --filter @groupher/widget run build
pnpm --filter @groupher/widget accept:external <https-platform-origin> <public-widget-id>
```

[Integration and acceptance](../../docs/widget/roadmap/landing-integration.md)

For the external acceptance command, register `https://customer.localhost:44483` on an installation with four enabled views and a published Post. The harness serves one temporary TLS customer page, loads the platform assets and makes real GraphQL requests. It checks preflight, mixed credentials and an unregistered second origin. Set WIDGET_TEST_PORT for a different registered port or PLAYWRIGHT_USE_SYSTEM_CHROME=1 to use installed Chrome.

## Related documentation

- [Current module guide](../../docs/widget/README.md)
- [`docs/widget/roadmap/embedded-runtime.md`](../../docs/widget/roadmap/embedded-runtime.md)
- [`docs/infra/contracts/health.md`](../../docs/infra/contracts/health.md)

## 图标

Lit 将已校验的生成 SVG 内联到组件。使用 `@groupher/icons/svg/site/Close.svg?raw` 等路径读取 SVG 文本，参见 [悬浮入口](src/loader/launcher.ts)。运行 `pnpm --filter @groupher/widget run test` 和 `pnpm --filter @groupher/widget run build`。构建会验证本次产物，图标随 Widget 运行时一同发布。

[图标维护与发布指南](../../docs/icon/README.md)
