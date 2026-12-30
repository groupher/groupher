import Modal from '~/ui/Modal'

import useSalon from './salon/release_impact'
import type { TDocsImpact } from './usePublishQueue'

type TProps = {
  impact: TDocsImpact
  refreshed: boolean
  onCancel: () => void
  onConfirm: () => void
}

export default function ReleaseImpact({ impact, refreshed, onCancel, onConfirm }: TProps) {
  const s = useSalon()
  return (
    <Modal show width='480px' onClose={onCancel} showCloseBtn>
      <div className={s.wrapper} role='alertdialog' aria-label='确认发布范围'>
        <h2 className={s.title}>确认发布范围</h2>
        {refreshed && <p className={s.warning}>公开范围已变化，请重新确认。</p>}
        {impact.public && <p className={s.warning}>已镜像至公开社区</p>}
        {impact.willBePublic && <p className={s.warning}>发布后将公开</p>}
        <p>本次发布影响 {impact.articleIds.length} 篇文档。</p>
        <p>共享正文会同步更新。附件和嵌入资源仍按各自的访问权限展示。</p>
        {impact.locations.length > 0 && (
          <ul className={s.locations} aria-label='可查看的发布位置'>
            {impact.locations.map((location) => (
              <li key={location}>{location}</li>
            ))}
          </ul>
        )}
        <div className={s.actions}>
          <button type='button' className={s.cancel} onClick={onCancel}>
            取消
          </button>
          <button type='button' className={s.confirm} onClick={onConfirm}>
            确认发布
          </button>
        </div>
      </div>
    </Modal>
  )
}
