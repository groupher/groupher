import useTrans from '~/hooks/useTrans'

type TProps = {
  labels?: Record<string, string>
  permissions: string[]
  grantablePermissions: string[]
  requirements?: Record<string, string[]>
  onChange: (permission: string, checked: boolean) => void
}

export default function PermissionChecklist({
  labels,
  permissions,
  grantablePermissions,
  requirements = {},
  onChange,
}: TProps) {
  const { t } = useTrans()

  const toggle = (permission: string, checked: boolean) => {
    if (checked) {
      const required = requirements[permission] || []
      if (required.some((item) => !grantablePermissions.includes(item))) return

      required.forEach((item) => {
        if (!permissions.includes(item)) onChange(item, true)
      })
      onChange(permission, true)
      return
    }

    const removed = new Set([permission])
    let changed = true
    while (changed) {
      changed = false
      Object.entries(requirements).forEach(([action, required]) => {
        if (!removed.has(action) && required.some((item) => removed.has(item))) {
          removed.add(action)
          changed = true
        }
      })
    }
    removed.forEach((item) => onChange(item, false))
  }

  return (
    <div
      className='grid max-h-96 grid-cols-1 gap-3 overflow-y-auto sm:grid-cols-2'
      role='group'
      aria-label='权限细则'
    >
      {grantablePermissions.map((permission) => {
        const unavailable = (requirements[permission] || []).some(
          (item) => !grantablePermissions.includes(item),
        )

        return (
          <label className='flex items-center gap-2 text-sm' key={permission}>
            <input
              type='checkbox'
              checked={permissions.includes(permission)}
              disabled={unavailable}
              title={unavailable ? t('dsb.mcp.locked_permission') : permission}
              onChange={(event) => toggle(permission, event.target.checked)}
            />
            {labels?.[permission] ??
              (permission === 'logger.read'
                ? t('passport.logger.read')
                : permission === 'logger.user.read'
                  ? t('passport.logger.user.read')
                  : permission)}
          </label>
        )
      })}
    </div>
  )
}
