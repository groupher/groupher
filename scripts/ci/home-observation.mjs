// 真实Home调用日志的会话、持续完整性观察和最终核销；计数仅从实际call/result事件计算。
import { randomUUID, createHash } from 'node:crypto'
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync, unlinkSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { spawn } from 'node:child_process'

/** 取得指定checkout的Home活动观察标记路径，不创建会话或修改服务。 */
export const homeMarker = (root = '.') => resolve(root, 'backend/api/_build/dev/.ci-home-observation.json')
const hash = bytes => createHash('sha256').update(bytes).digest('hex')
const sourceHash = (root = '.') => hash(readFileSync(resolve(root, 'backend/api/lib/groupher_server/cms/seeds/home_observation.ex')))
/** 读取当前观察会话并核对原始ledger头；要求观察时缺失标记直接失败。 */
export function activeHomeSession(root = '.') {
  const marker = process.env.GROUPHER_HOME_OBSERVATION || homeMarker(root)
  if (!existsSync(marker)) {
    if (process.env.GROUPHER_HOME_OBSERVATION_REQUIRED === '1') throw Error('Home recorder marker is missing')
    return null
  }
  const context = JSON.parse(readFileSync(marker, 'utf8'))
  const bytes = readFileSync(context.ledger)
  const begin = JSON.parse(bytes.toString().split('\n')[0])
  if (begin.event !== 'session.begin' || begin.sessionId !== context.sessionId) throw Error('Home recorder header mismatch')
  return context
}
/** 在活动会话中追加实际事件，并拒绝与恢复目标数据库不一致的身份。 */
export function recordHomeEvent(event, details = {}, root = '.') {
  const context = activeHomeSession(root)
  if (!context) return null
  if (details.targetDatabase && details.targetDatabase !== context.database) throw Error('Home observation database differs from actual restore target')
  const entry = { ...context, ledger: undefined, event, at: new Date().toISOString(), observerPid: process.pid, ...details }
  appendFileSync(context.ledger, JSON.stringify(entry) + '\n')
  return entry
}
/** 以独占标记和原始日志开启绑定run、attempt、分片及数据库的观察区间。 */
export function beginHomeSession({ root = '.', ledger, run, attempt, shard, database }) {
  if (!run || !Number.isInteger(attempt) || attempt < 1 || !shard || !database) throw Error('Home session identity incomplete')
  const marker = homeMarker(root)
  if (existsSync(marker)) throw Error('Home observation session already active')
  mkdirSync(dirname(resolve(ledger)), { recursive: true })
  const context = { version: 1, sessionId: randomUUID(), run, attempt, shard, database, ledger: resolve(ledger) }
  writeFileSync(context.ledger, JSON.stringify({ ...context, ledger: undefined, event: 'session.begin', at: new Date().toISOString() }) + '\n', { flag: 'wx' })
  mkdirSync(dirname(marker), { recursive: true })
  writeFileSync(marker, JSON.stringify(context), { flag: 'wx' })
  return context
}
/** 从实际call/result、恢复和checkpoint重算计数，完整核销时拒绝缺失或未闭合证据。 */
export function readHomeCounts(context, { complete = false, allowOpen = false, root = '.' } = {}) {
  const bytes = readFileSync(context.ledger), text = bytes.toString()
  if (!text.endsWith('\n')) throw Error('Home recorder contains interrupted write')
  const entries = text.trim().split('\n').map(line => JSON.parse(line))
  if (entries[0]?.event !== 'session.begin' || entries.some(e => ['sessionId','run','attempt','shard','database'].some(key => e[key] !== context[key]))) throw Error('Home recorder interval or identity mismatch')
  const closed = entries.at(-1)?.event === 'session.end'
  if (complete && !closed && !allowOpen) throw Error('Home full interval is still pending')
  const calls = entries.filter(e => e.event === 'home.call'), results = entries.filter(e => e.event === 'home.result')
  if (new Set(calls.map(e=>e.callId)).size !== calls.length || new Set(results.map(e=>e.callId)).size !== results.length || results.some(e=>!calls.some(c=>c.callId===e.callId && c.entry===e.entry))) throw Error('Home recorder has missing or duplicate call identities')
  if (complete && calls.some(c=>!results.some(r=>r.callId===c.callId))) throw Error('Home recorder has interrupted calls')
  const checkpoints = entries.filter(e => e.event === 'runtime.checkpoint')
  if (complete && (checkpoints.length < 2 || checkpoints.some(e=>e.sourceHash !== sourceHash(root)))) throw Error('Home runtime recording was not proven enabled for the full interval')
  const restoreCalls = entries.filter(e=>e.event==='snapshot.restore.call'), restores = entries.filter(e=>e.event==='snapshot.restore.result'&&e.outcome==='ok')
  if (complete && (restoreCalls.length !== restores.length || restoreCalls.some(c=>!restores.some(r=>r.restoreId===c.restoreId)))) throw Error('Snapshot restore interval incomplete or failed')
  return { sessionId: context.sessionId, run: context.run, attempt: context.attempt, shard: context.shard, database: context.database,
    prepareCalls: calls.filter(e=>e.entry==='home.prepare').length,
    initializationCalls: calls.filter(e=>e.entry==='lite-home.seed').length,
    initializationSuccesses: results.filter(e=>e.entry==='lite-home.seed'&&e.outcome==='ok').length,
    failures: results.filter(e=>e.outcome!=='ok').length,
    restores: restores.length, checkpoints: checkpoints.length, events: entries.length, bytes: bytes.length, hash: hash(bytes), complete: closed }
}
export class HomeObservationMonitor {
  constructor(context, root = '.') {
    this.context=context; this.root=root; this.last=Buffer.alloc(0); this.samples=[]; this.failure=null
    this.sample(); this.timer=setInterval(()=>{try {this.sample()}catch(error){this.failure=error}},250)
  }
  sample() {
    const active=activeHomeSession(this.root)
    if (!active || active.sessionId!==this.context.sessionId) throw Error('Home observation marker missing or replaced')
    const current=readFileSync(this.context.ledger)
    if (current.length < this.last.length || !current.subarray(0,this.last.length).equals(this.last)) throw Error('Home recorder was truncated or rewritten')
    if (this.samples.length && Date.now()-this.samples.at(-1).at > 5000) throw Error('Home observation monitoring interrupted')
    this.last=current
    const sample={event:'monitor.sample',sessionId:this.context.sessionId,at:Date.now(),bytes:current.length,hash:hash(current)}
    appendFileSync(this.context.ledger+'.monitor.jsonl',JSON.stringify(sample)+'\n');this.samples.push(sample)
  }
  finish(expected) {
    clearInterval(this.timer)
    if(this.failure)throw this.failure
    this.sample()
    const counts=readHomeCounts(this.context,{complete:true,allowOpen:true,root:this.root})
    if (!this.samples.length || this.samples.at(-1).at-this.samples[0].at < 250) throw Error('Home full interval monitoring absent')
    for(const [key,value]of Object.entries(expected))if(counts[key]!==value)throw Error(`Home observed ${key}=${counts[key]}, expected ${value}`)
    recordHomeEvent('session.end',{counts,monitorSamples:this.samples.length},this.root)
    const finalized={...readHomeCounts(this.context,{complete:true,root:this.root}),monitorSamples:this.samples.length}
    writeFileSync(this.context.ledger+'.summary.json',JSON.stringify({...finalized,monitorSamples:this.samples.length},null,2))
    unlinkSync(homeMarker(this.root))
    return finalized
  }
  abort(error) {
    clearInterval(this.timer)
    appendFileSync(this.context.ledger+'.monitor.jsonl',JSON.stringify({event:'monitor.failed',at:Date.now(),error:String(error)})+'\n')
  }
}
if (process.argv[1]?.endsWith('/home-observation.mjs')) {
  const [command, configFile, ...args] = process.argv.slice(2)
  const config=JSON.parse(readFileSync(configFile))
  const resultFile=config.ledger+'.watch-result.json'
  const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms))
  if(command==='start'){
    const context=beginHomeSession(config)
    writeFileSync(config.ledger+'.context.json',JSON.stringify(context))
    const watcher=spawn(process.execPath,[resolve(process.argv[1]),'watch',resolve(configFile)],{detached:true,stdio:'ignore',env:process.env})
    watcher.unref()
    for(let i=0;!existsSync(config.ledger+'.watch-ready.json');i++){
      if(i>=100||existsSync(resultFile))throw Error('Home interval observer did not start')
      await delay(100)
    }
    if(process.env.GITHUB_ENV)appendFileSync(process.env.GITHUB_ENV,`GROUPHER_HOME_OBSERVATION=${homeMarker(config.root)}\nGROUPHER_HOME_OBSERVATION_REQUIRED=1\n`)
    console.log(JSON.stringify({...context,monitorPid:watcher.pid}))
  }else if(command==='watch'){
    let monitor
    try{
      const context=JSON.parse(readFileSync(config.ledger+'.context.json'))
      monitor=new HomeObservationMonitor(context,config.root)
      writeFileSync(config.ledger+'.watch-ready.json',JSON.stringify({pid:process.pid,at:Date.now()}))
      for(let i=0;!existsSync(config.ledger+'.finish-request.json');i++){
        if(i>144000||monitor.failure)throw monitor.failure||Error('Home observation interval never closed')
        await delay(100)
      }
      const counts=monitor.finish(config.expected)
      writeFileSync(resultFile,JSON.stringify({status:'complete',counts}))
    }catch(error){monitor?.abort(error);writeFileSync(resultFile,JSON.stringify({status:'failed',error:String(error)}));process.exitCode=1}
  }else if(command==='finish'){
    writeFileSync(config.ledger+'.finish-request.json',JSON.stringify({at:Date.now()}),{flag:'wx'})
    for(let i=0;!existsSync(resultFile);i++){if(i>=300)throw Error('Home interval observer disappeared before completion');await delay(100)}
    const result=JSON.parse(readFileSync(resultFile))
    if(result.status!=='complete')throw Error(result.error)
    if(config.runtimeReceipt){const path=resolve(config.root,config.runtimeReceipt);const receipt=JSON.parse(readFileSync(path));if(receipt.run!==result.counts.run || Number(receipt.attempt)!==result.counts.attempt || receipt.database!==result.counts.database || String(receipt.shard||'single')!==result.counts.shard)throw Error('Home runtime receipt identity mismatch');writeFileSync(path,JSON.stringify({...receipt,homeObservation:result.counts}))}
    console.log(JSON.stringify(result))
  }else if(command==='run'){
    if(args[0]!=='--'||args.length<2)throw Error('usage: home-observation.mjs run CONFIG.json -- COMMAND [ARGS]')
    const context=beginHomeSession(config),monitor=new HomeObservationMonitor(context,config.root)
    process.env.GROUPHER_HOME_OBSERVATION=homeMarker(config.root)
    process.env.GROUPHER_HOME_OBSERVATION_REQUIRED='1'
    const child=spawn(args[1],args.slice(2),{stdio:'inherit',env:process.env})
    child.on('error',error=>{monitor.abort(error);process.exitCode=1})
    child.on('exit',(code,signal)=>{
      try {if(code!==0||signal)throw Error(`Home observed command failed ${code}/${signal}`);monitor.finish(config.expected)}
      catch(error){monitor.abort(error);console.error(error);process.exitCode=1}
    })
  }else throw Error('usage: home-observation.mjs start|finish|run CONFIG.json')
}
