import * as Icon from '@groupher/icons/site'

import useSalon from './salon/dialog_close_button'

type TProps = { label: string; onClose: () => void }

/** Renders the shared close action for sign-in and registration dialogs. */
export default function DialogCloseButton({ label, onClose }: TProps) {
  const s = useSalon()
  return (
    <button type='button' aria-label={label} className={s.button} onClick={onClose}>
      <Icon.Close className={s.icon} />
    </button>
  )
}
