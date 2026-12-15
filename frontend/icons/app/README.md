# Icons Gallery

> 状态：current

Gallery 浏览站点图标、固定品牌与 IconHub 素材，可按用途和分类筛选、调整尺寸和主题、复制
业务导入示例，并在 Compare 检查 Provider 覆盖。默认 Provider 的选择由共享包配置控制。

```sh
pnpm dev:icons
pnpm devhub url icons-gallery
pnpm --filter @groupher/icons-gallery run build
```

在内部开发服务读取 [报告](../README.md#生成报告)可以查看调用位置、重复项、未解析引用与
Bundle 证据。缺少或已失效的报告会标为待测。静态产物不包含内部报告和源码路径，可以独立
验证图标浏览功能。

```sh
pnpm exec playwright test -c frontend/icons/app/e2e/playwright.config.mts
```
