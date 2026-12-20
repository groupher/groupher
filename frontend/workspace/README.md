# Groupher Workspace

Workspace 是产品团队的日常工作端。它沿用 Community 作为数据和权限作用域，提供 CMS、Analytics、Monitoring 与独立 Settings 菜单。

```text
Workspace → TanStack Start
             ├─ Core 导航、组件与状态
             ├─ Auth Session
             ├─ Phoenix GraphQL
             └─ Docs Import 服务代理
```

应用拥有文件路由、SSR loader、请求级初始化、页面 Shell 和 Cloudflare Worker。共享 UI、Store 与 GraphQL 合同继续归 Core。

## 本地开发

```sh
pnpm devhub start workspace
pnpm devhub url workspace
pnpm --filter @groupher/frontend-workspace run type-check
pnpm --filter @groupher/frontend-workspace run format:check
pnpm build:prod:workspace
```

本地默认地址为 `https://ws.groupher.localhost`，长名称 `https://workspace.groupher.localhost` 仅用于页面导航。生产对应 `ws.groupher.com` 和 `workspace.groupher.com`。本地验收使用 home/xx 社区。路由树由应用自动生成。

Docs Import 保持浏览器同源请求，由 `/api/docs/import/*` 验证当前 Phoenix 用户并获取 `service:workspace` 的限定服务授权，再调用 Import。初次发布的客户端 ID、密钥和权限按[切换手册](../../docs/migrations/dash-to-workspace/cutover.md)登记。

## 相关文档

- [Workspace 模块指南](../../docs/workspace/README.md)
- [完整迁移记录](../../docs/migrations/dash-to-workspace.md)
- [导航和准入合同](../../docs/migrations/dash-to-workspace/navigation-and-access.md)
- [共享链接](../../docs/architecture/platform/links.md)
- [浏览器会话](../../docs/auth/browser-session.md)

## 图标

内置控件使用 `Icon.*`，品牌使用 `Logo.*`，已保存的用户自选图标由 IconHub 解析同源 SVG。根目录执行 `pnpm check:icons` 与 `pnpm build:prod:workspace` 核对资源。

[图标维护与发布指南](../../docs/icon/README.md)
