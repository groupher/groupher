// 纯准入合同，调用前必须由openLocalEnvironment实证当前Hub及数据库身份。
export function localInboxTarget(checkout, environment, expectedRoot) {
  if (
    !expectedRoot ||
    checkout.isMainWorktree ||
    checkout.root !== expectedRoot ||
    environment.root !== checkout.root ||
    environment.head !== checkout.head ||
    !/^[0-9a-f]{40}$/.test(checkout.head) ||
    environment.worktreeId !== checkout.worktreeId ||
    !/^[0-9a-f]{16}$/.test(checkout.worktreeId) ||
    !environment.database.endsWith(`_${checkout.worktreeId}_dev`)
  )
    throw new Error('本地Inbox观测只允许本树隔离secondary dev库')
  return {
    root: checkout.root,
    head: checkout.head,
    worktreeId: checkout.worktreeId,
    database: environment.database,
  }
}

/** 本地共享登录必须与真实Auth清理域一致，且只覆盖本checkout。 */
export function localSharedAuthDomain(checkout, environment, sites, authDomain, expectedRoot) {
  localInboxTarget(checkout, environment, expectedRoot)
  const community = new URL(environment.origin)
  if (
    community.protocol !== 'https:' ||
    !/^community\.groupher-[a-z0-9-]+\.localhost$/.test(community.hostname)
  )
    throw new Error('本地共享登录入口不属于隔离secondary')
  const domain = community.hostname.replace(/^community\./, '.')
  if (authDomain !== domain) throw new Error('本地共享登录与实际Auth cookie域不符')
  for (const app of ['community', 'workspace']) {
    if (sites[app] !== `https://${app === 'workspace' ? 'ws' : app}${domain}`)
      throw new Error('本地共享登录不能覆盖其他checkout入口')
  }
  return domain
}
