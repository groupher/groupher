import { LOCALE } from '~/const/i18n'
import authDialog from '~/i18n/en/auth-dialog'
import LocaleStoreProvider from '~/stores/locale/provider'
import SharedAuthLoginModal from '~/ui/AuthLoginModal'

const locale = { locale: LOCALE.EN, localeData: JSON.stringify(authDialog) }

export default function AuthLoginModal() {
  return (
    <LocaleStoreProvider initData={locale}>
      <SharedAuthLoginModal />
    </LocaleStoreProvider>
  )
}
