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
pnpm --filter @groupher/widget test
pnpm --filter @groupher/widget build
pnpm --filter @groupher/widget accept:external <https-platform-origin> <public-widget-id>
```

[Integration and acceptance](../../docs/widget/roadmap/landing-integration.md)

For the external acceptance command, register `https://customer.localhost:44483` on an installation with four enabled views and a published Post. The harness serves one temporary TLS customer page, loads the platform assets and makes real GraphQL requests. It checks preflight, mixed credentials and an unregistered second origin. Set WIDGET_TEST_PORT for a different registered port or PLAYWRIGHT_USE_SYSTEM_CHROME=1 to use installed Chrome.
