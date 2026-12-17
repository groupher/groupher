import useSalon from '../../salon/dashboard_intros/layout_tab'
import ContentCard from './ContentCard'
import WallpaperCard from './WallpaperCard'

export default function LayoutTab() {
  const s = useSalon()

  return (
    <div className='dashboard-layout-preview'>
      <WallpaperCard />
      <div className='dashboard-intro-canvas'>
        <div className={s.wrapper}>
          <ContentCard />
        </div>
      </div>
    </div>
  )
}
