import { createFileRoute, redirect } from '@tanstack/react-router'

export const Route = createFileRoute('/$community/appearance/post')({
  beforeLoad: () => {
    throw redirect({
      to: '/$community/post/layout',
      params: true,
    })
  },
})
