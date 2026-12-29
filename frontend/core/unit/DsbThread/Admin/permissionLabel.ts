import type useTrans from '~/hooks/useTrans'
import type { TTransKey } from '~/spec'

/** 使用管理员与凭据共用的权限文案，缺少翻译时展示动作名。 */
export function permissionLabel(t: ReturnType<typeof useTrans>['t'], action: string) {
  const label = t(`passport.${action}` as TTransKey)
  return label === '--' ? action : label
}
