# Groupher Dash

`frontend/dash` is the TanStack Start implementation of Groupher's community
administration UI. It is the canonical replacement for the retired Next.js
Dashboard application.

## Position in the system

```text
Admin -> Gateway -> Dash/TanStack Start
                       |
                       +-> Core TanStack Router navigation
                       +-> Auth Session contract
                       +-> Phoenix GraphQL
                       +-> Import server proxy
```

Dash owns its native file routes, SSR loaders, request-scoped setup,
document shell, and Cloudflare deployment adapter. Product widgets, stores, and
GraphQL contracts remain in Core when they are genuinely framework-neutral.

Docs bulk import remains same-origin in the browser. TanStack server routes under
`/api/docs/import/*` validate the Phoenix browser token, acquire the scoped Dash
service identity, and proxy to `backend/import`. Production must provide
`PHX_JWT_SECRET` for browser-token verification plus `SERVICE_AUTH_CLIENT_ID` and
`SERVICE_AUTH_CLIENT_SECRET` for a registered `service:dash` client with
`import:internal-api` access.

## Local development and validation

```sh
pnpm --filter @groupher/frontend-dash run dev
pnpm --filter @groupher/frontend-dash run type-check
pnpm --filter @groupher/frontend-dash run format:check
pnpm --filter @groupher/frontend-dash run build
```

Use `/home` for local UI and Playwright verification because other communities
may not contain representative data. Route-tree output is generated and must
not be edited by hand.

## Related documentation

- [`docs/migrations/tanstack/dash/v2.md`](../../docs/migrations/tanstack/dash/v2.md)
- [Current module guide](../../docs/dash/README.md)
- [`docs/dash/roadmap/routes.md`](../../docs/dash/roadmap/routes.md)
- [`docs/architecture/platform/links.md`](../../docs/architecture/platform/links.md)
- [`docs/auth/browser-session.md`](../../docs/auth/browser-session.md)

## Icons

Use `Icon.*` for built-in controls and `Logo.*` for brand graphics. Persisted Marker choices use IconHub paths under the same-origin `/icons/*` proxy. Run `pnpm check:icons` and `pnpm build:prod:dash` from the repository root. Dash deployment checks the required resource release before publishing the Worker.

[Icon authoring and release guide](../../docs/icon/README.md)
