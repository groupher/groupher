export type ThemeSeedRole = 'editor' | 'limited'

/** 始终准备 owner；CLI 未指定角色时保留完整权限 case。 */
export function themeSeedRoles(value?: string): ThemeSeedRole[] {
  if (value === undefined) return ['editor', 'limited']
  const roles = value.split(',')
  if (
    roles[0] !== 'owner' ||
    new Set(roles).size !== roles.length ||
    roles.some((role) => !['owner', 'editor', 'limited'].includes(role))
  )
    throw new Error(
      '--roles must start with owner and contain unique owner, editor or limited roles.',
    )
  return roles.slice(1) as ThemeSeedRole[]
}

/** 创建浏览器或请求登录前，拒绝未声明的权限角色。 */
export function assertPreparedRole(role: string, roles: ThemeSeedRole[]) {
  if (role !== 'owner' && role !== 'member' && !roles.includes(role as ThemeSeedRole))
    throw new Error(`Seed role ${role} was not declared in seedRoles.`)
}
