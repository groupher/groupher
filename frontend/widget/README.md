# Groupher Widget

`frontend/widget` builds the framework-neutral embeddable Groupher Widget. A
small classic-script loader boots a hashed ES-module runtime, registers the
`<groupher-widget>` custom element, and renders an isolated Lit UI inside Shadow
DOM.

## Position in the system

```text
External host page -> stable /widget/v1.js loader
                              |
                              v
                     hashed Widget runtime
                              |
                              v
                 <groupher-widget> ShadowRoot
                              |
                              +-> Widget API/DTO boundary
```

Widget owns its loader/runtime protocol, custom element, Shadow DOM lifecycle,
styles, compact content views, and installation demo. It must not import Main or
Dashboard route trees, stores, page layouts, or host CSS. Production API and
persistent feedback work remain separate milestones where the design says so.

## Local development and validation

```sh
pnpm --filter @groupher/widget run dev
pnpm --filter @groupher/widget run test
pnpm --filter @groupher/widget run type-check
pnpm --filter @groupher/widget run format:check
pnpm --filter @groupher/widget run build
```

Runtime CSS is loaded only with the Widget route/runtime and is injected into
the ShadowRoot. The stable loader must remain classic-script compatible.

## Related documentation

- [Current module guide](../../docs/widget/README.md)
- [`docs/widget/roadmap/embedded-runtime.md`](../../docs/widget/roadmap/embedded-runtime.md)
- [`docs/infra/contracts/health.md`](../../docs/infra/contracts/health.md)

## 图标

Lit 将已校验的生成 SVG 内联到组件。使用 `@groupher/icons/svg/site/Close.svg?raw` 等路径读取 SVG 文本，参见 [Launcher 示例](src/components/Launcher.ts)。运行 `pnpm --filter @groupher/widget run test` 和 `pnpm --filter @groupher/widget run build`。构建会验证本次产物，图标随 Widget 运行时一同发布。

[图标维护与发布指南](../../docs/icon/README.md)
