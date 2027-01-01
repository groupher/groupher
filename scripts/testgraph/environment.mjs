/** 只有显式 CI=false 或未设置 CI 才允许本地策略。GitHub Actions 始终走原生门禁。 */
export function localVerification(env = process.env) {
  return !env.GITHUB_ACTIONS && (!env.CI || env.CI === 'false')
}
