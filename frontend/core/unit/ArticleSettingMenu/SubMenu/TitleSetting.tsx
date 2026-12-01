import { useQuery } from '@tanstack/react-query'
import { type FC, useEffect, useState } from 'react'

import { browserGraphQLRequest } from '~/graphql/client'
import useViewingArticle from '~/hooks/useViewingArticle'
import { viewerQueryKeys } from '~/query/key'
import useAccount from '~/stores/account/hooks'
import Input from '~/ui/Input'
import { toast } from '~/ui/Toaster'

import { isWorkingCopyRevisionConflict } from '../helper'
import S from '../schema'
import Footer from './Footer'
import useSalon from './salon/title_setting'

type TProps = {
  onBack: () => void
}

const TitleSetting: FC<TProps> = ({ onBack }) => {
  const s = useSalon()
  const { accountScope } = useAccount()

  const { article, articlePath } = useViewingArticle()
  const [title, setTitle] = useState(article.title ?? '')
  const [revisionConflict, setRevisionConflict] = useState(false)
  const [conflictRefresh, setConflictRefresh] = useState<{
    baselineUpdatedAt: number
    succeeded: boolean
  } | null>(null)
  const [touched, setTouched] = useState(false)
  const workingCopiesQuery = useQuery({
    queryKey: viewerQueryKeys.articleWorkingCopies(
      accountScope || 'anonymous',
      String(article.id ?? ''),
      articlePath?.community ?? '',
    ),
    enabled: Boolean(accountScope && article.id && articlePath?.community),
    queryFn: () => {
      if (!article.id || !articlePath?.community)
        throw new Error('Article identity is unavailable.')
      return browserGraphQLRequest(S.articleWorkingCopies, {
        articleId: article.id,
        community: articlePath.community,
      })
    },
  })
  const workingCopy = workingCopiesQuery.data?.articleWorkingCopies?.find(
    (candidate) => candidate.scopeType === 'default',
  )
  const [result, saveWorkingCopy] = useArticleSettingMutation(S.saveWorkingCopy)

  useEffect(() => {
    setTitle(article.title ?? '')
    setTouched(false)
    setRevisionConflict(false)
    setConflictRefresh(null)
  }, [accountScope, article.id])

  useEffect(() => {
    if (workingCopy && !touched) setTitle(workingCopy.title)
  }, [touched, workingCopy?.title, workingCopy?.revision])

  const handleUpdate = () => {
    if (!article.id || !articlePath?.community || !workingCopy) {
      toast('默认编辑副本尚未加载', 'error')
      return
    }

    const params = {
      _articlePath: articlePath,
      articleId: article.id,
      community: articlePath.community,
      revision: workingCopy.revision,
      title,
      workingCopyId: workingCopy.id,
    }

    saveWorkingCopy(params).then(async (result) => {
      if (result.error) {
        if (isWorkingCopyRevisionConflict(result.error)) {
          setRevisionConflict(true)
          setConflictRefresh({
            baselineUpdatedAt: workingCopiesQuery.dataUpdatedAt,
            succeeded: false,
          })
          const refreshed = await workingCopiesQuery.refetch()
          setConflictRefresh((current) =>
            current ? { ...current, succeeded: refreshed.isSuccess } : current,
          )
          toast('检测到协作者已保存新版本。你的标题修改已保留，请核对后再保存。', 'error')
        } else {
          toast('修改失败', 'error')
        }
      } else if (result.data?.saveWorkingCopy?.title !== undefined) {
        toast('已保存到默认编辑副本；公开版本未变')
        setRevisionConflict(false)
        setConflictRefresh(null)
        const newTitle = result.data.saveWorkingCopy.title
        setTitle(newTitle)
        await workingCopiesQuery.refetch()
        setTouched(false)
      }
    })
  }

  return (
    <div className={s.wrapper}>
      <Input
        className={s.input}
        disabled={result.fetching || workingCopiesQuery.isRefetching}
        value={title}
        onChange={(e) => {
          setTitle(e.target.value)
          setTouched(e.target.value !== workingCopy?.title)
        }}
      />
      <div className={s.note}>
        标题保存到默认编辑副本；公开版本保持不变，需发布新 Snapshot 后才会更新。
      </div>
      {revisionConflict ? (
        <div role='alert' className='text-digest mt-2 text-xs'>
          最新服务端标题：
          {conflictRefresh &&
          (conflictRefresh.succeeded ||
            workingCopiesQuery.dataUpdatedAt > conflictRefresh.baselineUpdatedAt)
            ? (workingCopy?.title ?? '暂不可用')
            : '暂不可用'}
          。输入框中的本地标题仍保留；请先核对差异，再确认是否保存。
        </div>
      ) : null}
      <Footer
        onBack={onBack}
        disabled={!touched || !workingCopy || result.fetching || workingCopiesQuery.isFetching}
        top={10}
        loading={result.fetching || workingCopiesQuery.isFetching}
        onConfirm={() => handleUpdate()}
      />
    </div>
  )
}

export default TitleSetting
import useArticleSettingMutation from '~/query/mutation/useArticleSettingMutation'
