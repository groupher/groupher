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

## Icons

Use `Icon.*` for system icons and `Logo.*` for brand graphics. Published resources are available through the same-origin `/icons/*` proxy. Run `pnpm check:icons` and `pnpm build:prod:apply` from the repository root. Apply deployment verifies the required icon release before publishing the Worker.

[Icon authoring and release guide](../../docs/icon/README.md)
