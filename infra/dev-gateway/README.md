# Dev Gateway

`infra/dev-gateway` is the local HTTP entry for Groupher's active applications.
It proxies local custom hosts to their Vite/TanStack services and handles the
small set of Phoenix, Auth, Press, and static routes that share that entry.

It is development infrastructure only. Production public routing belongs to
`infra/edge-router`.

## Active targets

- Landing
- Community
- Workspace
- Apply
- Auth, Phoenix, and Press

## Commands

```bash
pnpm --filter @groupher/dev-gateway run dev
pnpm --filter @groupher/dev-gateway run test
pnpm --filter @groupher/dev-gateway run type-check
pnpm --filter @groupher/dev-gateway run format:check
```

See [`infra/clean_up.md`](../clean_up.md) for the migration boundary and
[`infra/clean_up.md`](../clean_up.md) for the routing and cleanup contract.
