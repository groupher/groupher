import { bindings, defineConfig, triggers } from 'cf/config'

export default defineConfig(({ mode }) => ({
  worker: {
    name: 'status',
    entrypoint: 'src/index.ts',
    compatibilityDate: '2026-10-27',
    workersDev: true,
    observability: { enabled: true, logs: { headSamplingRate: 1 } },
    triggers: [
      triggers.scheduled({ schedule: '*/2 * * * *' }),
      ...(mode === 'production'
        ? [
            triggers.fetch({
              pattern: 'status.groupher.com/*',
              zone: 'bd0b41b1b0c3775bd45228dda8567d93',
            }),
          ]
        : []),
    ],
    env: {
      ENVIRONMENT: bindings.text(mode === 'production' ? 'production' : 'development'),
      CF_VERSION_METADATA: bindings.versionMetadata(),
      EDGE_ROUTER: bindings.worker({ worker: 'edge-router' }),
      LANDING: bindings.worker({ worker: 'landing' }),
      COMMUNITY: bindings.worker({ worker: 'community' }),
      WORKSPACE: bindings.worker({ worker: 'workspace' }),
      APPLY: bindings.worker({ worker: 'apply' }),
      INSPIRE_ME: bindings.worker({ worker: 'inspire-me' }),
      DB: bindings.d1({ id: 'ebdea705-7332-47d4-b2ca-c1c631231a63', name: 'groupher-status' }),
    },
  },
}))
