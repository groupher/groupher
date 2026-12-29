import { useQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { communitySubscriptionQueries } from '~/query/communitySubscription'
import Button from '~/ui/Buttons/Button'
import Modal from '~/ui/Modal'

import Choice from './Choice'
import useSalon from './salon/panel'
import SubscriptionPage from './SubscriptionPage'
import TopicManager from './TopicManager'

type TPanel = 'choice' | 'mine' | 'members'

/** Opens private community preferences only when the current domain admits them. */
export default function Panel({
  scope,
  slug,
  title,
}: {
  scope: string
  slug: string
  title: string
}) {
  const choice = useQuery(communitySubscriptionQueries.choice(scope, slug))
  const [panel, setPanel] = useState<TPanel | null>(null)
  const [community, setCommunity] = useState(slug)
  const s = useSalon()

  if (!scope || !choice.data) return null

  const open = (next: string) => {
    setCommunity(next)
    setPanel('choice')
  }

  return (
    <>
      <Button ghost size='small' onClick={() => open(slug)}>
        {choice.data.current ? '管理订阅' : '订阅社区'}
      </Button>
      {panel && (
        <Modal show onClose={() => setPanel(null)}>
          <section className={s.dialog} aria-label='社区订阅'>
            <h2 className={s.title}>
              {panel === 'mine' ? '我的订阅' : community === slug ? title : community}
            </h2>
            {panel === 'choice' ? (
              <>
                <Choice key={community} accountScope={scope} community={community} />
                {choice.data.topicAvailable && (
                  <TopicManager key={community} accountScope={scope} community={community} />
                )}
              </>
            ) : (
              <SubscriptionPage
                key={panel}
                accountScope={scope}
                community={panel === 'members' ? community : null}
                onSelect={open}
              />
            )}
            <div className={s.actions}>
              <Button ghost onClick={() => setPanel('mine')}>
                我的订阅
              </Button>
              <Button ghost onClick={() => setPanel('members')}>
                订阅者
              </Button>
              <Button ghost onClick={() => setPanel(null)}>
                关闭
              </Button>
            </div>
          </section>
        </Modal>
      )}
    </>
  )
}
