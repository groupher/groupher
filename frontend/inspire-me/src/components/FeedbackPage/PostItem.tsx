import * as Icon from '@groupher/icons/site'

import type { FeedbackPost } from '../../lib/feedback'

type Props = { post: FeedbackPost; rank: number }

export default function PostItem({ post, rank }: Props) {
  return (
    <article className='feedback-post-card'>
      <div className='feedback-post-content'>
        <h2 className='feedback-post-heading'>
          <span className='feedback-post-rank'>{`No.${rank}`}</span>
          <button type='button' className='feedback-post-title group'>
            {post.titleZh}
            <span className='feedback-tooltip'>{post.titleEn}</span>
          </button>
          <a
            className='feedback-post-source'
            href={post.sourceUrl}
            target='_blank'
            rel='noreferrer'
            aria-label='Open source post'
          >
            <Icon.OpenExternal />
          </a>
        </h2>
        <p className='feedback-post-digest'>{post.digestZh}</p>
        <div className='feedback-post-info'>
          {post.comments !== null && (
            <span className='feedback-comments'>
              <Icon.ChatCircle size='sm' />
              {post.comments}
            </span>
          )}
        </div>
      </div>
      <div className='feedback-post-votes' aria-label={`${post.upvotes} upvotes`}>
        <Icon.CaretUp className='size-[17px]' />
        <span>{post.upvotes.toLocaleString()}</span>
      </div>
    </article>
  )
}
