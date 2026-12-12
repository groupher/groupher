import useTrans from '~/hooks/useTrans'
import CommentSVG from '~/icons/Comment'
import UpvoteSVG from '~/icons/Upvote'
import { mockUsers } from '~/mock'
import Facepile from '~/ui/Facepile/LandingPage'

const users = mockUsers(10)
const posts = [
  {
    title: 'offline',
    body: 'offlineBody',
    tag: 'editorTag',
    votes: 124,
    replies: 38,
    people: users.slice(0, 5),
  },
  {
    title: 'search',
    body: 'searchBody',
    tag: 'searchTag',
    votes: 67,
    replies: 16,
    people: users.slice(5, 8),
  },
  {
    title: 'history',
    body: 'historyBody',
    tag: 'historyTag',
    votes: 42,
    replies: 9,
    people: users.slice(2, 6),
  },
] as const
const newPost = {
  title: 'test',
  body: 'invite',
  tag: 'betaTag',
  votes: 1,
  replies: 0,
  people: users.slice(8, 9),
} as const

export default function Forum({ writing, updated }: { writing: boolean; updated: boolean }) {
  const { t } = useTrans()
  const list: readonly ((typeof posts)[number] | typeof newPost)[] =
    writing && updated ? [newPost, ...posts.slice(0, 2)] : posts
  return (
    <div className='mcp-posts'>
      {list.map(({ title, body, tag, votes, replies, people }, i) => (
        <article key={title} className={updated && i === 0 ? 'mcp-result' : ''}>
          <div className='mcp-vote'>
            <UpvoteSVG />
            {votes}
          </div>
          <div className='mcp-thread'>
            <div className='mcp-subject'>
              <b>{t(`landing.mcp.${title}` as const)}</b>
              {replies > 0 && (
                <span aria-label={`${replies} ${t('landing.mcp.replies')}`}>
                  <CommentSVG />
                  {replies}
                </span>
              )}
            </div>
            <p>{t(`landing.mcp.${body}` as const)}</p>
            <div className='mcp-meta'>
              <span>{t(`landing.mcp.${tag}` as const)}</span>
              <Facepile users={people} className='mcp-faces' />
            </div>
          </div>
        </article>
      ))}
    </div>
  )
}
