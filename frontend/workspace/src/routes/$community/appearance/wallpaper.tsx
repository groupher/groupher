import { createFileRoute } from '@tanstack/react-router'
import { loadWallpaperEditor } from '@workspace/server/community'

import useTheme from '~/hooks/useTheme'
import { wallpaperEditorQueries } from '~/query'
import { getAccountScope } from '~/stores/account/accountScope'
import { getWallpaperThemeSavablePatch } from '~/stores/wallpaper/helper'
import useWallpaperDomain from '~/stores/wallpaper/hooks'
import Wallpaper from '~/unit/DsbThread/Appearance/Wallpaper'
import useWorkspaceEditGuard from '~/unit/DsbThread/SideMenu/useWorkspaceEditGuard'

export const Route = createFileRoute('/$community/appearance/wallpaper')({
  loader: async ({ context, params }) => {
    const login = context.workspaceAccount.user?.login
    const accountScope = login ? getAccountScope({ login }) : null
    if (!accountScope) return
    const editorData = await loadWallpaperEditor({
      data: { community: params.community, accountScope },
    })
    await context.queryClient.ensureQueryData(
      wallpaperEditorQueries.slug(params.community, accountScope, () => editorData),
    )
  },
  component: AppearanceWallpaperPage,
})

function AppearanceWallpaperPage() {
  const wallpaper = useWallpaperDomain()
  const { isDarkTheme } = useTheme()
  const theme = isDarkTheme ? 'dark' : 'light'
  const isTouched = Object.keys(getWallpaperThemeSavablePatch(wallpaper, theme)).length > 0

  useWorkspaceEditGuard(isTouched)

  return <Wallpaper />
}
