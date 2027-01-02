import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtempSync,mkdirSync,readFileSync,writeFileSync,rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join,dirname } from 'node:path'
import test from 'node:test'
import { beginHomeSession,recordHomeEvent,readHomeCounts,HomeObservationMonitor } from './home-observation.mjs'
const actualSource=readFileSync('backend/api/lib/groupher_server/cms/seeds/home_observation.ex')
function fixture(callback){
 const root=mkdtempSync(join(tmpdir(),'home-observation-'))
 const source=join(root,'backend/api/lib/groupher_server/cms/seeds/home_observation.ex')
 mkdirSync(dirname(source),{recursive:true});writeFileSync(source,actualSource)
 try{return callback(root)}finally{rmSync(root,{recursive:true,force:true})}
}
const checkpoint=(root)=>recordHomeEvent('runtime.checkpoint',{sourceHash:createHash('sha256').update(actualSource).digest('hex')},root)
test('真实call/result计数可检出额外初始化，缺失或未闭合记录不归零',()=>fixture(root=>{
 const context=beginHomeSession({root,ledger:join(root,'ledger.jsonl'),run:'run',attempt:1,shard:'producer',database:'fixture'})
 checkpoint(root)
 for(const callId of ['one','extra']){recordHomeEvent('home.call',{entry:'lite-home.seed',callId},root);recordHomeEvent('home.result',{entry:'lite-home.seed',callId,outcome:'ok'},root)}
 checkpoint(root)
 assert.equal(readHomeCounts(context,{complete:true,allowOpen:true,root}).initializationCalls,2)
 recordHomeEvent('home.call',{entry:'home.prepare',callId:'interrupted'},root)
 assert.throws(()=>readHomeCounts(context,{complete:true,allowOpen:true,root}),/interrupted calls/)
 rmSync(context.ledger)
 assert.throws(()=>readHomeCounts(context,{complete:true,allowOpen:true,root}))
}))
test('持续观察检测日志截断和marker缺失；没有完整区间不签收',()=>fixture(root=>{
 const context=beginHomeSession({root,ledger:join(root,'ledger.jsonl'),run:'run',attempt:1,shard:'2',database:'fixture'})
 const monitor=new HomeObservationMonitor(context,root)
 try{
  checkpoint(root);monitor.sample()
  writeFileSync(context.ledger,'')
  assert.throws(()=>monitor.sample(),/header|JSON|truncated/)
 }finally{monitor.abort('expected-negative')}
}))

test('跨步骤观察者完成闭合后才返回真实零计数，pending拒签', async()=>{
 const {spawnSync}=await import('node:child_process')
 const root=mkdtempSync(join(tmpdir(),'home-observation-watcher-'))
 let watcherPid
 try{
  const source=join(root,'backend/api/lib/groupher_server/cms/seeds/home_observation.ex')
  mkdirSync(dirname(source),{recursive:true});writeFileSync(source,actualSource)
  const config={root,ledger:join(root,'ledger.jsonl'),run:'watcher',attempt:1,shard:'2',database:'fixture',expected:{prepareCalls:0,initializationCalls:0,initializationSuccesses:0,failures:0,restores:0}}
  const file=join(root,'config.json');writeFileSync(file,JSON.stringify(config))
  const script=join(process.cwd(),'scripts/ci/home-observation.mjs')
  const started=spawnSync(process.execPath,[script,'start',file],{encoding:'utf8',env:{...process.env,GITHUB_ENV:''}})
  assert.equal(started.status,0,started.stderr)
  watcherPid=JSON.parse(started.stdout).monitorPid
  const context=JSON.parse(readFileSync(config.ledger+'.context.json'))
  checkpoint(root)
  assert.throws(()=>readHomeCounts(context,{complete:true,root}),/pending/)
  await new Promise(resolve=>setTimeout(resolve,350))
  checkpoint(root)
  const finished=spawnSync(process.execPath,[script,'finish',file],{encoding:'utf8'})
  assert.equal(finished.status,0,finished.stderr)
  const actual=JSON.parse(finished.stdout).counts
  assert.equal(actual.complete,true);assert.equal(actual.initializationCalls,0);assert.ok(actual.monitorSamples>0)
 }finally{
  if(watcherPid){try{process.kill(watcherPid,'SIGTERM')}catch{}}
  rmSync(root,{recursive:true,force:true})
 }
})
