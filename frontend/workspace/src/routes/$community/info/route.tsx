import { Outlet, createFileRoute } from '@tanstack/react-router'
import InfoLayout from '@workspace/components/layouts/InfoLayout'

export const Route = createFileRoute('/$community/info')({
  component: InfoPage,
})

function InfoPage() {
  return (
    <InfoLayout>
      <Outlet />
    </InfoLayout>
  )
}
