import { type FC, memo } from 'react'

import useTrans from '~/hooks/useTrans'
import type { TComment, TSubmitState } from '~/spec'
import CustomScroller from '~/ui/CustomScroller'
import LavaLampLoading from '~/ui/Loading/LavaLampLoading'

import useActions from '../useLogic/useActions'
import BodyEditor from './BodyEditor'
import Footer from './Footer'
import useSalon from './salon/reply_editor'

type TProps = {
  body: string
  submitState: TSubmitState
  replyToComment: TComment | null
}

const ReplyEditor: FC<TProps> = ({ body, submitState, replyToComment }) => {
  const s = useSalon()
  const { commentOnChange, replyComment, closeReplyEditor } = useActions()
  const { t } = useTrans()

  return (
    <div className={s.wrapper}>
      <div className={s.header}>
        <div className={s.replyToHint}>
          {t('comment.reply.to')}{' '}
          <div className={s.replyToAuthor}>
            {replyToComment?.author?.nickname ?? replyToComment?.publicAuthor?.nickname}
          </div>
        </div>
        <div
          className={s.replyToContent}
          // oxlint-disable-next-line react/no-danger -- Reply preview renders server-sanitized HTML returned by the comments API.
          dangerouslySetInnerHTML={{
            __html: replyToComment?.body?.html ?? '',
          }}
        />
      </div>
      <CustomScroller direction='vertical' height='320px' showShadow={false} autoHide={false}>
        <div className={s.editorWrapper}>
          {replyToComment?.innerId ? (
            <BodyEditor
              body={body}
              placeholder={t('comment.reply.placeholder')}
              onChange={(v) => commentOnChange(v)}
            />
          ) : (
            <LavaLampLoading top={10} left={30} />
          )}
        </div>
      </CustomScroller>

      <div className={s.footer}>
        <Footer
          label={t('comment.submit.reply')}
          submitState={submitState}
          body={body}
          onPublish={replyComment}
          onCancel={closeReplyEditor}
        />
      </div>
    </div>
  )
}

export default memo(ReplyEditor)
