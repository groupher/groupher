import * as Logo from '@groupher/icons/logos'

import useTrans from '~/hooks/useTrans'

import useSalon from '../salon/tech_stacks/github_card'

const repo = 'https://github.com/groupher/groupher'

export default function GithubCard() {
  const s = useSalon()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <Logo.GitHub className={s.githubIcon} />

      <div className={s.topping}>
        <div className={s.githubTitle} style={s.gradientTextStyle}>
          {t('landing.tech.github.title')}
        </div>
        <div className={s.desc}>{t('landing.tech.github.desc')}</div>
      </div>

      <dl className='oss-repo'>
        <div>
          <dt>{t('landing.tech.github.language')}</dt>
          <dd>Elixir · TypeScript</dd>
        </div>
        <div>
          <dt>{t('landing.tech.github.license')}</dt>
          <dd>
            <a href={repo + '/blob/HEAD/LICENSE'}>GPL-3.0 ↗</a>
          </dd>
        </div>
      </dl>
      <div className='oss-links'>
        <a href={repo + '/issues'}>Issues ↗</a>
        <a href={repo + '/pulls'}>Pull requests ↗</a>
        <a href={repo + '/graphs/contributors'}>{t('landing.tech.teams.title')} ↗</a>
      </div>
      <a className='oss-anchor mt-auto' href={repo}>
        {t('landing.tech.github.home')} ↗
      </a>
    </div>
  )
}
