import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { produceSnapshot, restoreSnapshot } from './backend-db-snapshot.mjs'

test('Browser业务快照一次生产、独立三库消费核销，损坏及实际内容不符均失败而不重Seed', () => {
  const directory = mkdtempSync(join(tmpdir(), 'home-snapshot-'))
  const home = { ownership: {mode:'owned',generation:2}, indexState:{state:'ready'}, community: { id: 1, ref: 'cm_fixture', slug: 'home' }, posts: 4, changelogs: 3,
    tags: 10, tagGroups: 4, bindings: Array.from({length:7}, (_,id)=>({id})), publics: Array.from({length:7}, (_,id)=>({id})) }
  const identity = { environment:'dev', execution:'fixture', run:'123', attempt:1, postgres:'fixture', inputs:'fixture' }
  const events = []
  const driver = {
    identity: () => ({database:'fixture',oid:123}),
    isClean: () => true,
    inventory: () => home,
    dump: () => { events.push('dump'); return Buffer.from('business-snapshot') },
    roles: () => 'CREATE ROLE cms_ticket_write;\nALTER ROLE cms_ticket_write WITH NOLOGIN;',
    create: () => events.push('create'),
    restoreRoles: () => events.push('roles'),
    restore: () => events.push('restore'),
    objectCount: () => 0,
  }
  const options = { directory, profile:'browser', identity, driver }
  try {
    const saved = produceSnapshot(options)
    for (const database of ['one','two','three']) {
      const receipt = restoreSnapshot({...options,database})
      assert.ok(receipt.restoreId)
      assert.equal(receipt.hash,saved.hash)
    }
    assert.equal(events.filter(x=>x==='dump').length,1)
    assert.equal(events.filter(x=>x==='restore').length,3)
    assert.throws(()=>restoreSnapshot({...options,database:'busy',existingEmpty:true,driver:{...driver,objectCount:()=>1}}),/nonempty/)
    assert.throws(()=>restoreSnapshot({...options,database:'changed',driver:{...driver,inventory:()=>({...home,tags:9})}}),/inventory mismatch/)
    const previous = events.length
    const original = readFileSync(join(directory,'browser.dump'))
    writeFileSync(join(directory,'browser.dump'),'damaged')
    assert.throws(()=>restoreSnapshot({...options,database:'bad'}),/content mismatch/)
    assert.equal(events.length,previous)
    writeFileSync(join(directory,'browser.dump'),original)
    assert.throws(()=>restoreSnapshot({...options,identity:{...identity,run:'124'},database:'wrong-run'}),/mismatch/)
    assert.throws(()=>restoreSnapshot({...options,identity:{...identity,inputs:'new'},database:'wrong-input'}),/mismatch/)
    assert.equal(produceSnapshot({...options,profile:'dev'}).home,null)
  } finally { rmSync(directory,{recursive:true,force:true}) }
})
