import { mkdirSync, writeFileSync } from 'node:fs'
import { isAbsolute, relative, resolve } from 'node:path'

import type { Plugin } from 'vite'

/** Captures the production output graph outside the deployment directory. */
export function observeScenarioBundle(output: string, repoRoot: string, app: string): Plugin {
  const configByEnvironment = new Map<
    string,
    { mode: string; plugins: string[]; minify: unknown; base: string }
  >()
  const moduleName = (id: string) => {
    const normalized = id.replaceAll(repoRoot + '/', '')
    return isAbsolute(normalized) ? relative(repoRoot, normalized) : normalized
  }

  return {
    name: 'groupher-scenario-bundle',
    apply: 'build',
    applyToEnvironment(environment) {
      configByEnvironment.set(environment.name, {
        mode: environment.config.mode,
        plugins: [],
        minify: environment.config.build.minify,
        base: environment.config.base,
      })
      return true
    },
    configResolved(config) {
      for (const environment of configByEnvironment.values()) {
        environment.plugins = config.plugins.map(({ name }) => name)
      }
    },
    writeBundle(options, bundle) {
      const name = this.environment.name
      const config = configByEnvironment.get(name)
      if (!config || !options.dir) return
      if (!config.plugins.length)
        config.plugins = this.environment.getTopLevelConfig().plugins.map(({ name }) => name)
      const chunks = Object.values(bundle).flatMap((entry) => {
        if (entry.type !== 'chunk') return []
        const css = (entry as typeof entry & { viteMetadata?: { importedCss: Set<string> } })
          .viteMetadata?.importedCss
        return [
          {
            file: entry.fileName,
            entry: entry.isEntry,
            facade: entry.facadeModuleId && moduleName(entry.facadeModuleId),
            imports: entry.imports,
            dynamic: entry.dynamicImports,
            css: [...(css ?? [])],
            modules: Object.keys(entry.modules).map((id) => ({
              id: moduleName(id),
              imports: (this.getModuleInfo(id)?.importedIds ?? []).map(moduleName),
              dynamic: (this.getModuleInfo(id)?.dynamicallyImportedIds ?? []).map(moduleName),
            })),
          },
        ]
      })
      mkdirSync(output, { recursive: true })
      writeFileSync(
        resolve(output, name + '.json'),
        JSON.stringify({
          config: {
            ...config,
            app,
            cloudflareEnvironment: process.env.CLOUDFLARE_ENV,
            nodeEnvironment: process.env.NODE_ENV,
            authEndpointConfigured: !!process.env.NEXT_PUBLIC_AUTH_ENDPOINT,
          },
          e2eAuthStack: process.env.E2E_AUTH_STACK === '1',
          dir: resolve(options.dir),
          chunks,
          files: Object.keys(bundle).sort(),
        }),
      )
    },
  }
}
