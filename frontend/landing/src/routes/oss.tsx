import { createFileRoute } from '@tanstack/react-router'

import useTrans from '~/hooks/useTrans'

import TechStacks from '../widgets/Landing/TechStacks'

import styles from '../widgets/Landing/TechStacks/oss.css?url'

export const Route = createFileRoute('/oss')({
  head: () => ({
    meta: [{ title: 'Open Source · Groupher' }],
    links: [{ rel: 'stylesheet', href: styles }],
  }),
  component: OpenSourcePage,
})

const layers = [
  ['React · TanStack Start', 'web', 'frontend'],
  ['Elixir · Phoenix', 'api', 'backend/api'],
  ['Ecto · PostgreSQL', 'data', 'backend/api/priv/repo'],
] as const

function OpenSourcePage() {
  const { t } = useTrans()
  return (
    <div className='landing-scene oss-page' data-testid='oss-page'>
      <TechStacks />
      <section id='architecture'>
        <h2>{t('landing.oss.architecture')}</h2>
        <ol>
          {layers.map(([name, id, path], index) => (
            <li key={id}>
              <small>
                0{index + 1} / {t(`landing.oss.${id}` as const)}
              </small>
              <h3>{name}</h3>
              <p>{t(`landing.oss.${id}.desc` as const)}</p>
              <a href={`https://github.com/groupher/groupher/tree/HEAD/${path}`}>{path} ↗</a>
            </li>
          ))}
        </ol>
      </section>
    </div>
  )
}
