import * as Icon from '@groupher/icons/site'

import type { FeedbackPost } from '../../lib/feedback'

type Props = { post: FeedbackPost; rank: number }

export default function PostItem({ post, rank }: Props) {
  return (
    <article className='border-divider grid grid-cols-[minmax(0,1fr)_54px] gap-6 border-b bg-white py-[22px] max-md:grid-cols-[minmax(0,1fr)_46px] max-md:gap-4'>
      <div className='min-w-0'>
        <h2 className='text-title m-0 flex items-center gap-1.5 text-lg leading-[1.35] font-semibold max-md:text-base'>
          <span className='text-digest shrink-0 text-[13px] leading-[1.35] font-semibold tabular-nums max-md:text-[12px]'>
            No.{rank}
          </span>
          <button
            type='button'
            className='group font-inherit relative min-w-0 cursor-default border-0 bg-transparent p-0 text-left outline-none'
          >
            {post.titleZh}
            <span className='text-title pointer-events-none absolute bottom-[calc(100%+8px)] left-0 z-10 w-max max-w-[min(520px,70vw)] translate-y-1 rounded-md border border-[#e5e5e5] bg-white px-2.5 py-1.5 text-[13px] leading-[1.45] font-medium opacity-0 shadow-[0_10px_30px_rgb(0_0_0/10%)] transition duration-150 group-hover:translate-y-0 group-hover:opacity-100 group-focus-visible:translate-y-0 group-focus-visible:opacity-100'>
              {post.titleEn}
            </span>
          </button>
          <a
            className='text-link inline-flex size-4 shrink-0 items-center justify-center'
            href={post.sourceUrl}
            target='_blank'
            rel='noreferrer'
            aria-label='Open source post'
          >
            <Icon.OpenExternal />
          </a>
        </h2>
        <p className='text-digest mt-1.5 line-clamp-3 overflow-hidden text-base leading-[1.65] max-md:text-sm'>
          {post.digestZh}
        </p>
        <div className='mt-2 flex min-h-5 gap-3'>
          {post.comments !== null ? (
            <span className='text-digest inline-flex items-center gap-1.5 text-[13px]'>
              <Icon.ChatCircle size='sm' />
              {post.comments}
            </span>
          ) : null}
        </div>
      </div>
      <div
        className='border-outline text-title mt-0.5 flex h-14 w-12 flex-col items-center justify-center rounded-lg border text-[17px] leading-tight font-semibold max-md:h-[50px] max-md:w-[42px] max-md:text-[15px]'
        aria-label={`${post.upvotes} upvotes`}
      >
        <Icon.CaretUp className='size-[17px]' />
        <span>{post.upvotes.toLocaleString()}</span>
      </div>
    </article>
  )
}
