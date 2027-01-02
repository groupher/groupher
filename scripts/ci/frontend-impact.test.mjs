import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync, rmSync, renameSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { frontendImpact } from './frontend-impact.mjs'
const fixture = (t) => {
  const root = mkdtempSync(path.join(tmpdir(), 'frontend-impact-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' }).trim()
  const put = (file, source) => { mkdirSync(path.dirname(path.join(root, file)), { recursive: true }); writeFileSync(path.join(root, file), source) }
  git('init', '-q')
  put('frontend/tsconfig.paths.json', '{"compilerOptions":{"paths":{"~/lib/*":["./core/lib/*"]}}}')
  put('frontend/core/vitest.setup.ts', 'export {}')
  put('frontend/landing/src/business.ts', 'export const amount = 1')
  put('frontend/landing/src/business.test.ts', 'import {amount} from "./business"; export const observed = amount')
  put('frontend/community/src/unrelated.test.ts', 'export const unrelated = true')
  const commit = () => { git('add', '.'); git('-c', 'user.name=CI fixture', '-c', 'user.email=ci@example.test', 'commit', '-qm', 'fixture'); return git('rev-parse', 'HEAD') }
  const base = commit()
  return { root, git, put, commit, base }
}
const advanced = globalThis.Bun?.Transpiler ? test : test.skip
advanced('普通生产源码只选择双侧静态消费者，新增测试也必跑', (t) => {
  const f = fixture(t)
  f.put('frontend/landing/src/business.ts', 'export const amount = 2')
  f.put('frontend/landing/src/new.test.ts', 'export const newCase = true')
  const execution = f.commit()
  const r = frontendImpact({ ...f, head: execution, execution, changes: [{ status: 'M', paths: ['frontend/landing/src/business.ts'] }, { status: 'A', paths: ['frontend/landing/src/new.test.ts'] }] })
  assert.deepEqual(r.files, ['frontend/landing/src/business.test.ts', 'frontend/landing/src/new.test.ts'])
  assert.deepEqual(r.evidence.mandatoryNativeIndexes, [])
  assert.equal(r.evidence.nativeFiles.length, 3)
})
advanced('缺生成模块、FS及动态入口的所有消费者始终必跑，无需先从changed可达', (t) => {
  const f = fixture(t)
  f.put('frontend/community/src/missing.ts', 'import {value} from "./generated"; export {value}')
  f.put('frontend/community/src/generated.test.ts', 'import {value} from "./missing"; export {value}')
  f.put('frontend/community/src/fs.test.ts', 'import {readFileSync} from "node:fs"; export {readFileSync}')
  f.put('frontend/community/src/dynamic.test.ts', 'export const load = (name) => import(name)')
  const base = f.commit()
  f.put('frontend/landing/src/business.ts', 'export const amount = 3')
  const execution = f.commit()
  const r = frontendImpact({ ...f, base, head: execution, execution, changes: [{ status: 'M', paths: ['frontend/landing/src/business.ts'] }] })
  for (const file of ['generated', 'fs', 'dynamic']) assert(r.files.includes(`frontend/community/src/${file}.test.ts`))
  assert.deepEqual(r.evidence.unknownConsumers['frontend/community/src/missing.ts'].map((index) => r.evidence.nativeFiles[index]), ['frontend/community/src/generated.test.ts'])
  assert(!r.files.includes('frontend/community/src/unrelated.test.ts'))
})
advanced('共享setup未知入口传播到全部原生测试', (t) => {
  const f = fixture(t)
  f.put('frontend/core/vitest.setup.ts', 'const name = globalThis.moduleName; import(name)')
  const execution = f.commit()
  const r = frontendImpact({ ...f, head: execution, execution, changes: [{ status: 'M', paths: ['frontend/landing/src/business.ts'] }] })
  assert.deepEqual(r.files, r.evidence.nativeFiles)
})
advanced('删改名同时保留旧消费者，静态glob包含后代源码', (t) => {
  const f = fixture(t)
  f.put('frontend/landing/src/glob.test.ts', 'export const files = import.meta.glob("./nested/**/*.ts")')
  f.put('frontend/landing/src/nested/a.ts', 'export const a = 1')
  const base = f.commit()
  renameSync(path.join(f.root, 'frontend/landing/src/business.ts'), path.join(f.root, 'frontend/landing/src/renamed.ts'))
  f.put('frontend/landing/src/nested/a.ts', 'export const a = 2')
  const execution = f.commit()
  const r = frontendImpact({ ...f, base, head: execution, execution, changes: [{ status: 'R100', paths: ['frontend/landing/src/business.ts', 'frontend/landing/src/renamed.ts'] }, { status: 'M', paths: ['frontend/landing/src/nested/a.ts'] }] })
  assert(r.files.includes('frontend/landing/src/business.test.ts'))
  assert(r.files.includes('frontend/landing/src/glob.test.ts'))
})
test('共享Core和配置不以应用局部证据缩减；缺Bun明确全量回退', (t) => {
  const f = fixture(t)
  const input = { ...f, head: f.base, execution: f.base, changes: [{ status: 'M', paths: ['frontend/core/lib/shared.ts'] }] }
  assert.deepEqual(frontendImpact(input).files, ['full-suite'])
  if (!globalThis.Bun) {
    input.changes = [{ status: 'M', paths: ['frontend/landing/src/business.ts'] }]
    assert.deepEqual(frontendImpact(input).files, ['full-suite'])
  }
})


advanced('共享配置插件与workspace包不能绕过闭包，worker/URL入口消费者必跑', (t) => {
  const f = fixture(t)
  f.put('frontend/core/vitest.config.mts', 'import "../tools/plugin"')
  f.put('frontend/tools/plugin.ts', 'import {amount} from "../landing/src/business"; export {amount}')
  f.put('frontend/icons/package.json', '{"name":"@groupher/icons","main":"./index.ts"}')
  f.put('frontend/icons/index.ts', 'export {amount} from "../landing/src/business"')
  f.put('frontend/community/src/icon.test.ts', 'import {amount} from "@groupher/icons"; export {amount}')
  f.put('frontend/community/src/worker.test.ts', 'export const worker = new Worker(new URL("./worker.ts", import.meta.url))')
  const base=f.commit()
  f.put('frontend/landing/src/business.ts', 'export const amount = 4')
  const execution=f.commit()
  const result=frontendImpact({...f,base,head:execution,execution,changes:[{status:'M',paths:['frontend/landing/src/business.ts']}]})
  assert.deepEqual(result.files,result.evidence.nativeFiles)
  assert(result.evidence.unknownConsumers['frontend/community/src/worker.test.ts'])
})


advanced('嵌套模板中的真实动态入口仍强制必跑，字符串生成文本不伪造模块边', (t) => {
  const f=fixture(t)
  f.put('frontend/community/src/template.test.ts', 'const name="x"; export const literal=`import ${JSON.stringify(`${name}/${name}`)} from "ghost"`; export const load=()=>import(`./${name}.ts`)')
  const base=f.commit()
  f.put('frontend/landing/src/business.ts','export const amount=5')
  const execution=f.commit()
  const result=frontendImpact({...f,base,head:execution,execution,changes:[{status:'M',paths:['frontend/landing/src/business.ts']}]})
  assert(result.files.includes('frontend/community/src/template.test.ts'))
  assert(result.evidence.unknowns.some((r)=>r.file==='frontend/community/src/template.test.ts'&&r.reason==='dynamic-module'))
  assert(!result.evidence.unknowns.some((r)=>r.reason==='nested-template-expression'))
})

// 使用真实受信配置作为夹具；只填充它声明的输入，不生成或读取工作区生成物。
const codegenFixture = (f) => {
  const config = readFileSync(new URL('../../codegen.ts', import.meta.url), 'utf8')
  f.put('codegen.ts', config)
  f.put('package.json', readFileSync(new URL('../../package.json', import.meta.url), 'utf8'))
  f.put('pnpm-lock.yaml', 'fixture-frozen-lock')
  f.put('backend/api/schema.graphql', 'type Query { value: String }')
  f.put('frontend/core/config/oxfmt.json', '{}')
  f.put('frontend/core/package.json', '{"name":"@groupher/frontend-core","exports":{"./graphql/generated":"./lib/graphql/generated/graphql.ts"}}')
  const arrays = [...config.matchAll(/export const (?:sharedDocuments|monitorDocuments) = \[([\s\S]*?)\n\]/g)]
  for (const [, body] of arrays) for (const [, input] of body.matchAll(/'([^']+)'/g)) {
    const brace = input.match(/\{([^}]+)\}/)
    const inputs = brace ? brace[1].split(',').map((name) => input.replace(brace[0], name)) : [input]
    for (const file of inputs) f.put(file.replace('*', 'fixture'), file.endsWith('.gql') ? 'query Value { value }' : 'export {}')
  }
  f.put('frontend/community/src/known.ts', 'export {graphql} from "../../core/lib/graphql/generated"; export {value} from "@groupher/frontend-core/graphql/generated"')
  f.put('frontend/community/src/known.test.ts', 'import "./known"')
  f.put('frontend/community/src/unknown.ts', 'export {value} from "../../core/lib/graphql/generated/not-an-output"')
  f.put('frontend/community/src/unknown.test.ts', 'import "./unknown"')
}
advanced('受信codegen双侧固定输入连接有限生成输出，未知输出仍强制必跑', (t) => {
  const f = fixture(t); codegenFixture(f)
  const base = f.commit()
  // 磁盘上的不受信配置/生成物不会参与固定树证明。
  f.put('frontend/landing/src/business.ts', 'export const amount = 9')
  const execution = f.commit()
  f.put('codegen.ts', 'throw Error("must never execute")')
  f.put('frontend/core/lib/graphql/generated/index.ts', 'throw Error("must never read")')
  const r = frontendImpact({...f, base, head: execution, execution, changes: [{status: 'M', paths: ['frontend/landing/src/business.ts']}]})
  assert(!r.files.includes('frontend/community/src/known.test.ts'))
  assert(r.files.includes('frontend/community/src/unknown.test.ts'))
  assert.equal(r.evidence.generatedModules.outputs.length, 7)
  assert(!r.evidence.unknowns.some(({file}) => file === 'frontend/community/src/known.ts'))
  assert(r.evidence.unknowns.some(({file}) => file === 'frontend/community/src/unknown.ts'))
})
advanced('生成输入、清单、工具链或配置发生变化/缺失均撤销缩减', async (t) => {
  const cases = [
    ['SDL变更', 'backend/api/schema.graphql', 'type Query { other: String }'],
    ['操作变更', 'frontend/workspace/src/features/monitor/queries.ts', 'export const changed = true'],
    ['SDK清单新增', 'backend/api/sdk/gql/user/new.gql', 'query New { value }'],
    ['锁文件变更', 'pnpm-lock.yaml', 'different-lock'],
    ['配置未知', 'codegen.ts', 'export default {}'],
    ['生成命令未知', 'package.json', '{}'],
    ['生成输出入Git', 'frontend/core/lib/graphql/generated/graphql.ts', 'export {}'],
    ['操作缺失', 'frontend/core/query/viewer.ts', null],
  ]
  for (const [name, file, source] of cases) await t.test(name, (t) => {
    const f = fixture(t); codegenFixture(f); const base = f.commit()
    if (source === null) rmSync(path.join(f.root, file)); else f.put(file, source)
    const execution = f.commit()
    const r = frontendImpact({...f, base, head: execution, execution, changes: [{status: 'M', paths: ['frontend/landing/src/business.ts']}]})
    assert.deepEqual(r.files, ['full-suite'])
    assert(['codegen-input-drift', 'static-module-evidence-unavailable'].includes(r.evidence.reason))
  })
})
