import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync, rmSync, renameSync } from 'node:fs'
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
