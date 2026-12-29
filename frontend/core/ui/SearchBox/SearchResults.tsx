import { useInfiniteQuery } from '@tanstack/react-query'
import { useState } from 'react'

import { ARTICLE_THREAD, THREAD_PATH } from '~/const/thread'
import Link from '~/platform/Link'
import { articleSearch } from '~/query/search'
import type { TArticleThread } from '~/spec'

import useSalon from './salon/search_results'

type TProps = {
  community: string
  accountScope: string | null
  onClose: () => void
}

export default function SearchResults({ community, accountScope, onClose }: TProps) {
  const s = useSalon()
  const [input, setInput] = useState('')
  const [text, setText] = useState('')
  const [previousScope, setPreviousScope] = useState(accountScope)

  // Session resolution may finish while the user is typing. Only reset the draft
  // when leaving a known account. The query key always includes the current scope.
  if (previousScope !== accountScope) {
    setPreviousScope(accountScope)
    setText('')
    if (previousScope) setInput('')
  }
  const [thread, setThread] = useState<TArticleThread>('POST')
  const query = useInfiniteQuery(articleSearch(community, thread, text, accountScope))
  const entries = query.isError ? [] : (query.data?.pages.flatMap((page) => page.entries) ?? [])

  return (
    <div className={s.wrapper}>
      <form
        className={s.form}
        onSubmit={(event) => {
          event.preventDefault()
          const keyword = input.trim()
          if (keyword && keyword === text) void query.refetch()
          setText(keyword)
        }}
      >
        <input
          autoFocus
          className={s.input}
          type='search'
          aria-label='搜索内容'
          placeholder='搜索内容'
          value={input}
          onChange={(event) => {
            setInput(event.target.value)
            setText('')
          }}
        />
        <select
          aria-label='内容类型'
          value={thread}
          onChange={(event) => setThread(event.target.value as TArticleThread)}
        >
          <option value='POST'>帖子</option>
          <option value='BLOG'>博客</option>
          <option value='CHANGELOG'>更新日志</option>
          <option value='DOC'>文档</option>
        </select>
        <button type='submit' disabled={!input.trim()}>
          搜索
        </button>
      </form>
      <div className={s.list} aria-live='polite'>
        {query.isFetching && <p>搜索中…</p>}
        {query.isError && <p>搜索暂不可用，请重新搜索</p>}
        {query.isSuccess && !entries.length && <p>没有匹配的内容</p>}
        {entries.map(({ id, title, digest, path, upvotesCount, commentsCount }) => (
          <Link
            navigation='router'
            className={s.result}
            key={id}
            href={`/${path.community}/${THREAD_PATH[path.thread]}/${path.innerId}${path.thread === ARTICLE_THREAD.DOC ? '/doc' : ''}`}
            onClick={onClose}
          >
            <strong>{title}</strong>
            <p className={s.digest}>{digest}</p>
            <span className={s.stats}>
              {upvotesCount} 票 · {commentsCount} 条评论
            </span>
          </Link>
        ))}
        {query.hasNextPage && !query.isError && (
          <button
            disabled={query.isFetching}
            type='button'
            onClick={() => void query.fetchNextPage()}
          >
            加载更多
          </button>
        )}
      </div>
    </div>
  )
}
