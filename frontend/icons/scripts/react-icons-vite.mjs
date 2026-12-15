import { transformReactIcons } from './react-icons.mjs'

const sourceFiles = /\.[cm]?[jt]sx?$/

/** Lower namespace syntax while imports are still visible to dependency discovery. */
export function reactIcons() {
  function transform(code, id) {
    const file = id.split('?')[0]
    if (!sourceFiles.test(file) || file.includes('/node_modules/')) return
    return transformReactIcons(code, file, {
      emptySystemIcons:
        Boolean(process.env.ICONS_BUNDLE_BUILD_DIR) &&
        process.env.ICONS_BUNDLE_ZERO_REFERENCE === '1',
    })
  }
  return {
    name: 'groupher-react-icons',
    enforce: 'pre',
    transform,
    configEnvironment() {
      return {
        optimizeDeps: {
          rolldownOptions: {
            plugins: [{ name: 'groupher-react-icons-scan', transform }],
          },
        },
      }
    },
  }
}
