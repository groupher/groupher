const packagePrefix = '@groupher/icons'
const publicEntry =
  /^@groupher\/icons\/(?:types|iconhub|site-provider|landing\/[A-Z][A-Za-z0-9]*|artwork\/(?:nation\/)?[A-Z][A-Za-z0-9]*|svg\/(?:site|logos)\/[A-Z][A-Za-z0-9]*\.svg\?raw|(?:site|logos)(?:\/[A-Z][A-Za-z0-9]*)?)$/
const isInternal = (file) =>
  file.startsWith('frontend/icons/') && !file.startsWith('frontend/icons/app/')

export function checkIconImport(file, source, resolved, target, use) {
  if (
    isInternal(file) &&
    resolved &&
    /^(?:frontend\/(?!icons\/)|frontend\/icons\/app\/)/.test(resolved)
  ) {
    return 'package-dependency'
  }
  if (file.startsWith('frontend/icons/app/') && resolved?.startsWith('frontend/core/')) {
    return 'gallery-core-dependency'
  }
  if (isInternal(file) || file.startsWith('frontend/icons/app/')) return undefined
  if (
    /^(?:frontend\/icons\/scripts\/(?:logo-assets|bundle-build-plugin|site-build))\.ts$/.test(
      resolved ?? '',
    ) &&
    /^frontend\/(?:apply|community|workspace|landing|widget|inspire-me)\/(?:app|vite)\.config\.ts$/.test(
      file,
    )
  ) {
    return undefined
  }
  if (
    resolved === 'frontend/icons/scripts/react-icons-vite.mjs' &&
    /^frontend\/(?:apply|community|workspace|landing|inspire-me|widget)\/(?:app|vite)\.config\.ts$|^frontend\/core\/vitest\.config\.mts$/.test(
      file,
    )
  )
    return undefined
  if (
    /^frontend\/widget\/src\//.test(file) &&
    /^(?:react(?:-dom)?(?:\/|$)|@groupher\/icons\/(?:site|logos|artwork|landing)(?:\/|$))/.test(
      source,
    )
  ) {
    return 'widget-react-dependency'
  }
  if (source === '@groupher/icons/distribution') {
    return /^frontend\/(?:apply|community|workspace)\/src\/server\.tsx$/.test(file) && use === 'import'
      ? undefined
      : 'private-icon-entry'
  }
  if (source === packagePrefix || source.startsWith(packagePrefix + '/')) {
    if (!publicEntry.test(source)) return 'private-icon-entry'
    if (use === 'dynamic' || use === 'reexport' || use === 'require')
      return 'icon-entry-indirection'
  }
  if (
    /^~\/ui\/IconHub\/(?:sprite|icons)$/.test(source) ||
    /^frontend\/core\/ui\/IconHub\/(?:sprite|icons)\.[jt]s$/.test(resolved ?? '')
  )
    return 'legacy-iconhub-import'
  if (target?.legacy || /^(?:~|@groupher\/frontend-core)\/icons(?:\/|$)/.test(source)) {
    return 'legacy-icon-import'
  }
  if (target?.external) return 'provider-import'
  if (resolved?.startsWith('frontend/icons/') && !source.startsWith(packagePrefix + '/'))
    return 'private-icon-entry'
  return undefined
}
