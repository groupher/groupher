export const scenarioPorts = {
  auth: 3104,
  phoenix: 4001,
  community: 3107,
  workspace: 3103,
} as const

/** GitHub-hosted scenario jobs own a loopback API and a database named for the run. */
export function ciSeedDatabase(env: NodeJS.ProcessEnv = process.env) {
  const id = env.GITHUB_RUN_ID ?? ''
  if (
    env.CI !== 'true' ||
    env.GITHUB_ACTIONS !== 'true' ||
    !/^\d+$/.test(id) ||
    env.DB_HOST !== '127.0.0.1' ||
    env.DB_NAME !== `groupher_e2e_${id}` ||
    env.GROUPHER_E2E_SEED !== '1'
  )
    throw new Error('CI seed requires the scenario job and its disposable loopback database.')
  return env.DB_NAME
}

export async function ciSeedServices() {
  ciSeedDatabase()
  return Promise.all(
    (['phoenix', 'community', 'auth'] as const).map(async (id) => {
      const port = scenarioPorts[id]
      const localUrl = `http://127.0.0.1:${port}`
      const healthy = await fetch(`${localUrl}/health`, {
        signal: AbortSignal.timeout(5000),
        redirect: 'error',
      }).then(
        (response) => response.ok,
        () => false,
      )
      return { id, localUrl, status: healthy ? 'running' : 'stopped' }
    }),
  )
}
