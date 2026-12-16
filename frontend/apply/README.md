# Groupher Apply

`frontend/apply` is the standalone TanStack Start application for community
application and creation flows. It provides the low-frequency, resumable UI
without mounting Main or Dashboard as a fake community.

## Position in the system

```text
User -> Gateway -> Apply
                    |
                    +-> Auth Session
                    +-> Phoenix CommunityApplications GraphQL
                    +-> Assets Hub logo intent/upload
```

Apply owns routes, SSR loading, form steps, local draft recovery, and error
presentation. Phoenix owns eligibility, slug claims, application transitions,
review, and community creation. Assets Hub executes file storage only.

## Local development and validation

```sh
pnpm --filter @groupher/frontend-apply run dev
pnpm --filter @groupher/frontend-apply run type-check
pnpm --filter @groupher/frontend-apply run format:check
pnpm --filter @groupher/frontend-apply run build
```

Route changes require regenerating the TanStack route tree through the package
script; generated route output is not hand-maintained.

## Related documentation

- [`docs/apply/roadmap/application-review.md`](../../docs/apply/roadmap/application-review.md)
- [`docs/apply/README.md`](../../docs/apply/README.md)
- [`docs/auth/browser-session.md`](../../docs/auth/browser-session.md)

## 图标

系统图标使用 `Icon.*`，品牌图形使用 `Logo.*`。已发布资源通过同源 `/icons/*` 代理读取。从仓库根目录运行 `pnpm check:icons` 和 `pnpm build:prod:apply`。Apply 发布 Worker 前会验证所需的图标资源版本。

[图标维护与发布指南](../../docs/icon/README.md)
