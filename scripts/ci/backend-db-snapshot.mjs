// CI 与本地验收共用快照核销；传输驱动只负责显式目标的 PostgreSQL 操作。
import { recordHomeEvent } from './home-observation.mjs'
import { randomUUID, createHash } from 'node:crypto'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
/** 计算快照字节或输入材料的SHA-256摘要，用于精确身份核销。 */
export const sha256 = (bytes) => createHash('sha256').update(bytes).digest('hex')
export const homeInventorySQL = `SELECT json_build_object(
  'ownership', (SELECT row_to_json(w) FROM search.writer_state w WHERE logical_index='artiments'),
  'indexState', (SELECT row_to_json(i) FROM search.index_state i WHERE index_name='artiments'),
  'externalAttempts', (SELECT count(*) FROM search.external_attempts),
  'community', (SELECT json_build_object('id', id, 'ref', ref, 'slug', slug) FROM cms.communities WHERE slug='home'),
  'posts', (SELECT count(*) FROM cms.article_bindings b JOIN cms.communities c ON c.id=b.community_id WHERE c.slug='home' AND b.thread='post'),
  'changelogs', (SELECT count(*) FROM cms.article_bindings b JOIN cms.communities c ON c.id=b.community_id WHERE c.slug='home' AND b.thread='changelog'),
  'tags', (SELECT count(*) FROM cms.community_tags t JOIN cms.communities c ON c.id=t.community_id WHERE c.slug='home'),
  'tagGroups', (SELECT count(*) FROM cms.community_tag_groups t JOIN cms.communities c ON c.id=t.community_id WHERE c.slug='home'),
  'tagRows', (SELECT coalesce(json_agg(row_to_json(t) ORDER BY t.id), '[]'::json) FROM cms.community_tags t JOIN cms.communities c ON c.id=t.community_id WHERE c.slug='home'),
  'tagGroupRows', (SELECT coalesce(json_agg(row_to_json(t) ORDER BY t.id), '[]'::json) FROM cms.community_tag_groups t JOIN cms.communities c ON c.id=t.community_id WHERE c.slug='home'),
  'outbox', (SELECT coalesce(json_agg(json_build_object('id', e.id, 'event', e.event, 'status', e.status, 'attempts', e.attempts, 'worker', e.worker, 'wakeupPending', e.wakeup_pending) ORDER BY e.id), '[]'::json) FROM cms.outbox_events e),
  'outboxRetries', (SELECT count(*) FROM cms.outbox_retries),
  'searchHeads', (SELECT coalesce(json_agg(row_to_json(h) ORDER BY h.target_type, h.target_ref), '[]'::json) FROM cms.search_revision_heads h),
  'searchDocuments', (SELECT count(*) FROM cms.search_document_keys),
  'bindings', (SELECT coalesce(json_agg(row_to_json(b) ORDER BY b.id), '[]'::json) FROM cms.article_bindings b JOIN cms.communities c ON c.id=b.community_id WHERE c.slug='home'),
  'publics', (SELECT coalesce(json_agg(row_to_json(p) ORDER BY p.article_id), '[]'::json) FROM cms.article_publics p JOIN cms.article_bindings b ON b.article_id=p.article_id JOIN cms.communities c ON c.id=b.community_id WHERE c.slug='home')
)::text`
/** 核对Home业务清单及owned generation2前置状态，缺失或不完整时拒绝。 */
export function validHome(home) {
  return home?.ownership?.mode === 'owned' && home.ownership.generation === 2 &&
    home.indexState?.state === 'ready' && home.community?.slug === 'home' && home.posts === 4 && home.changelogs === 3 &&
    home.tags === 10 && home.tagGroups === 4 && home.bindings?.length === 7 && home.publics?.length === 7
}
const paths = (directory, profile) => ({
  dump: join(directory, `${profile}.dump`), metadata: join(directory, `${profile}.json`),
  roles: join(directory, `${profile}-roles.sql`),
})
/** 封存指定输入的独立数据库快照、角色与业务清单，并记录可验证身份。 */
export function produceSnapshot({ directory, profile, identity, driver }) {
  mkdirSync(directory, { recursive: true })
  if (profile !== 'browser' && !driver.isClean()) throw Error('migration template contains business communities')
  const home = profile === 'browser' ? driver.inventory() : null
  if (profile === 'browser' && !validHome(home)) throw Error('invalid Home business inventory')
  const bytes = driver.dump()
  const roles = driver.roles()
  if (!roles.includes('CREATE ROLE cms_ticket_write;') || !roles.includes('NOLOGIN') ||
      /(?:^| )SUPERUSER(?: |;)/.test(roles)) throw Error('unsafe migration roles')
  const saved = { schema: 2, profile, ...identity, hash: sha256(bytes), rolesHash: sha256(roles), home,
    homeHash: home ? sha256(JSON.stringify(home)) : null,
    source: home ? 'single-prepared-lite-home' : 'fresh-migration-only' }
  const files = paths(directory, profile)
  writeFileSync(files.dump, bytes); writeFileSync(files.roles, roles)
  writeFileSync(files.metadata, JSON.stringify(saved))
  return saved
}
/** 读取并核对快照输入、角色和dump校验和；任何身份或内容漂移均拒绝。 */
export function checkedSnapshot({ directory, profile, identity }) {
  const files = paths(directory, profile)
  const saved = JSON.parse(readFileSync(files.metadata))
  const bytes = readFileSync(files.dump), roles = readFileSync(files.roles)
  if (saved.schema !== 2 || saved.profile !== profile || saved.hash !== sha256(bytes) ||
      saved.rolesHash !== sha256(roles) ||
      ['environment', 'execution', 'run', 'postgres', 'inputs'].some(key => saved[key] !== identity[key]) ||
      !Number.isInteger(saved.attempt) || saved.attempt < 1 || saved.attempt > identity.attempt)
    throw Error('snapshot identity, input or content mismatch')
  if (profile === 'browser' && (!validHome(saved.home) || saved.homeHash !== sha256(JSON.stringify(saved.home))))
    throw Error('invalid Home inventory fingerprint')
  return { saved, bytes, roles }
}
/** 把已核验快照恢复至独立空库，再核对真实业务清单并记录实际恢复结果。 */
export function restoreSnapshot({ directory, profile, identity, database, driver, existingEmpty = false }) {
  const restoreId = randomUUID()
  recordHomeEvent('snapshot.restore.call', {restoreId, targetDatabase: database})
  const { saved, bytes, roles } = checkedSnapshot({ directory, profile, identity })
  if (existingEmpty) {
    if (driver.objectCount() !== 0) throw Error('refusing to restore over nonempty database')
  } else driver.create()
  driver.restoreRoles(roles)
  driver.restore(bytes)
  if (profile === 'browser' && sha256(JSON.stringify(driver.inventory())) !== saved.homeHash)
    throw Error('restored Home business inventory mismatch')
  const databaseIdentity = driver.identity?.()
  if (profile === 'browser' && !databaseIdentity) throw Error('missing physical restored database identity')
  recordHomeEvent('snapshot.restore.result', {restoreId, outcome: 'ok', targetDatabase: database, databaseIdentity})
  const receipt = { ...saved, database, restoreId, databaseIdentity }
  writeFileSync(join(directory, `restored-${profile}.json`), JSON.stringify(receipt))
  return receipt
}
