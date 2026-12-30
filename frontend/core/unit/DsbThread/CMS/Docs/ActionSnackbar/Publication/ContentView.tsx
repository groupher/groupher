import type { FC } from 'react'

import useTrans from '~/hooks/useTrans'
import useCommunity from '~/stores/community/hooks'

import { splitBody } from '../../Editor/Article/Body/images'
import StaticBody from '../../Editor/Article/Body/StaticBody'
import useCollectionId from '../../Editor/collection'
import useSalon from './salon'
import type { Content } from './types'

const ContentView: FC<{ content: Content | null }> = ({ content }) => {
  const s = useSalon()
  const { t } = useTrans()
  const { slug: community } = useCommunity()
  const collectionId = useCollectionId()
  if (!content) return <p>{t('dsb.doc.publication.no_content')}</p>
  let value
  try {
    value = JSON.parse(content.body.json)
  } catch {
    value = null
  }
  const parts = Array.isArray(value) ? splitBody(value) : null
  const hasImages = parts?.some((part) => part.type === 'image')
  return (
    <article className={s.panel}>
      {(content.cover_url || content.cover_url_dark) && (
        <>
          <img
            className={s.lightImage}
            src={content.cover_url || content.cover_url_dark || undefined}
            alt=''
          />
          <img
            className={s.darkImage}
            src={content.cover_url_dark || content.cover_url || undefined}
            alt=''
          />
        </>
      )}
      <h2 className={s.title}>{content.title}</h2>
      {content.subtitle && <p>{content.subtitle}</p>}
      {hasImages ? (
        <div className={s.article}>
          <StaticBody
            value={value}
            imageScope={{
              source: 'version',
              articleId: content.article_id,
              versionId: content.id,
              community,
              collectionId,
            }}
          />
        </div>
      ) : !parts &&
        (Array.isArray(value) || content.body.html?.includes('data-asset-public-ref')) ? (
        <div role='alert'>正文图片无法显示</div>
      ) : (
        <div
          className={s.article}
          // oxlint-disable-next-line react/no-danger -- Saved BodyBag HTML comes from the trusted content converter.
          dangerouslySetInnerHTML={{ __html: content.body.html || '' }}
        />
      )}
    </article>
  )
}
export default ContentView
