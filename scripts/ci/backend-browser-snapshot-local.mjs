// 仅供已登记secondary的真实Browser验收；生产/恢复核销共用正式CI实现，不更改Guard或目标。
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { produceSnapshot,restoreSnapshot,homeInventorySQL } from './backend-db-snapshot.mjs'
import { databaseInputs } from './backend-sql-template.mjs'
import { activeHomeSession,recordHomeEvent } from './home-observation.mjs'
const [mode, artifact] = process.argv.slice(2)
if (!['produce','restore'].includes(mode)||!artifact)throw Error('usage: backend-browser-snapshot-local.mjs produce|restore ARTIFACT_DIRECTORY')
const root=process.cwd(),registration=JSON.parse(readFileSync('local/dev-hub/config/database-target.json'))
const target=registration.targets.dev,database=target.database
if(!/^groupher_[a-z0-9_]+_dev$/.test(database)||target.hostname!=='127.0.0.1'||target.port!==5432||!database.endsWith(`_${registration.worktreeId}_dev`))throw Error('requires this registered secondary development database')
const context=activeHomeSession()
if(!context||context.database!==database)throw Error('real Home observation session must cover the target before production/restore')
const cmd=(name,args,input)=>execFileSync(name,args,{input,maxBuffer:64*1024*1024,env:{...process.env,PGPASSWORD:process.env.DB_PASSWORD||'postgres'}})
const sql=(database,statement)=>cmd('psql',['-X','-qAt','-v','ON_ERROR_STOP=1','-h',target.hostname,'-p',String(target.port),'-U',process.env.DB_USERNAME||'postgres','-d',database,'-c',statement]).toString().trim()
const readonly=(statement)=>cmd('psql',['-X','-qAt','-v','ON_ERROR_STOP=1','-h',target.hostname,'-p',String(target.port),'-U',process.env.DB_USERNAME||'postgres','-d',database,'-c','BEGIN TRANSACTION READ ONLY','-c',statement,'-c','COMMIT']).toString().trim()
const owned=()=>{const marker=JSON.parse(sql('postgres',`SELECT shobj_description(oid,'pg_database') FROM pg_database WHERE datname='${database}'`));if(marker.namespace!=='groupher-devhub'||marker.worktreeId!==registration.worktreeId||marker.purpose!=='dev')throw Error('database ownership mismatch')}
const driver={
 identity:()=>JSON.parse(readonly("SELECT json_build_object('database',datname,'oid',oid)::text FROM pg_database WHERE datname=current_database()")),
 inventory:()=>JSON.parse(readonly(homeInventorySQL)),
 dump:()=>cmd('pg_dump',['-h',target.hostname,'-U',process.env.DB_USERNAME||'postgres','--format=custom','--no-owner',database]),
 roles:()=>cmd('pg_dumpall',['-h',target.hostname,'-U',process.env.DB_USERNAME||'postgres','--roles-only','--no-role-passwords']).toString().split('\n').filter(line=>/^(?:CREATE ROLE cms_ticket_write;|ALTER ROLE cms_ticket_write WITH [A-Z ]+;|GRANT cms_ticket_write TO postgres(?: GRANTED BY postgres)?;)$/.test(line)).join('\n'),
 objectCount:()=>Number(readonly("SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname NOT LIKE 'pg_%' AND n.nspname <> 'information_schema'")),
 restoreRoles:()=>{if(sql('postgres',"SELECT (NOT rolsuper AND NOT rolcanlogin)::text FROM pg_roles WHERE rolname='cms_ticket_write'")!=='true')throw Error('unsafe existing local cluster role');recordHomeEvent('snapshot.local-cluster-role-verified',{role:'cms_ticket_write'})},
 restore:bytes=>cmd('pg_restore',['-h',target.hostname,'-U',process.env.DB_USERNAME||'postgres','--exit-on-error','--no-owner','--dbname',database],bytes),
}
const directory=resolve(artifact),execution=cmd('git',['rev-parse','HEAD']).toString().trim()
const previous=mode==='restore'?JSON.parse(readFileSync(resolve(directory,'browser.json'))):null
if (previous && (previous.run!==context.run || previous.attempt>context.attempt)) throw Error('producer/consumer observation run mismatch')
const identity={environment:'dev',execution,run:previous?.run||context.run,attempt:previous?.attempt||context.attempt,postgres:sql('postgres',"SELECT current_setting('server_version_num')"),inputs:databaseInputs('.', 'browser')}
owned()
if(mode==='restore'){
 const hub=action=>execFileSync('pnpm',['devhub',...action],{stdio:'inherit',env:{...process.env,PATH:'/Users/xieyiming/.bun/bin:'+process.env.PATH}})
 recordHomeEvent('snapshot.local-recreate.begin',{targetDatabase:database})
 hub(['down']);hub(['db','drop','--target','dev']);hub(['db','create','--target','dev']);owned()
 const receipt=restoreSnapshot({directory,profile:'browser',identity,database,driver,existingEmpty:true})
 hub(['up','--full'])
 recordHomeEvent('snapshot.local-recreate.end',{targetDatabase:database,databaseIdentity:receipt.databaseIdentity})
 console.log(JSON.stringify(receipt))
}else{
 recordHomeEvent('snapshot.produce.call',{targetDatabase:database,databaseIdentity:driver.identity()})
 const saved=produceSnapshot({directory,profile:'browser',identity,driver})
 recordHomeEvent('snapshot.produce.result',{outcome:'ok',hash:saved.hash,homeHash:saved.homeHash})
 console.log(JSON.stringify(saved))
}
