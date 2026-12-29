import assert from 'node:assert/strict'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { measureBundle, targets } from './bundle/measure.mjs'

test('生产目标去重静态资源，拒绝缺少 Cloudflare 插件或 E2E 构建', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'scenario-bundle-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const key = 'community.post.detail'
  const asset = 'entry.js'
  const css = 'shared.css'
  const split = 'detail.js'
  for (const file of [asset, css, split]) writeFileSync(join(dir, file), '0123456789')
  const config = {
    app: 'community',
    mode: 'production',
    plugins: ['vite-plugin-cloudflare'],
    base: '/',
    cloudflareEnvironment: 'production',
    nodeEnvironment: 'production',
  }
  const graph = {
    config,
    dir,
    files: [asset, css, split],
    chunks: [
      {
        file: asset,
        entry: true,
        imports: [split],
        dynamic: ['editor.js'],
        css: [css],
        modules: targets[key].modules.map((id) => ({ id, imports: [], dynamic: [] })),
      },
      { file: split, imports: [], dynamic: [], css: [css], modules: [] },
    ],
  }
  const save = (name, value) => writeFileSync(join(dir, name + '.json'), JSON.stringify(value))
  save('client', graph)
  save('ssr', graph)
  const { metrics, inventory } = measureBundle(key, dir)
  assert.equal(metrics['client-js-raw-kb'], 0.02)
  assert.equal(metrics['client-css-raw-kb'], 0.01)
  assert.deepEqual(inventory.client.asyncCandidates, ['editor.js'])
  save('client', { ...graph, e2eAuthStack: true })
  assert.throws(() => measureBundle(key, dir), /生产构建/)
  save('client', { ...graph, config: { ...config, cloudflareEnvironment: 'preview' } })
  assert.throws(() => measureBundle(key, dir), /生产构建/)
  save('client', { ...graph, config: { ...config, plugins: [] } })
  assert.throws(() => measureBundle(key, dir), /生产构建/)
})

test('Landing 使用已生成首页 HTML 与客户端生产图，不要求部署 SSR 输出', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'scenario-landing-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const key = 'landing.home'
  const js = 'entry.js'
  const css = 'style.css'
  const marker =
    '<link rel="stylesheet" href="/landing/style.css"><script src="/landing/entry.js"></script>'
  writeFileSync(join(dir, 'index.html'), marker)
  writeFileSync(join(dir, js), 'console.log(1)')
  writeFileSync(join(dir, css), 'body { color: red; }')
  writeFileSync(
    join(dir, 'client.json'),
    JSON.stringify({
      dir,
      config: {
        app: 'landing',
        mode: 'production',
        nodeEnvironment: 'production',
        plugins: ['vite-plugin-cloudflare'],
        base: '/landing/',
      },
      files: [js, css],
      chunks: [
        {
          entry: true,
          file: js,
          imports: [],
          dynamic: [],
          css: [css],
          modules: targets[key].modules.map((id) => ({ id, imports: [] })),
        },
      ],
    }),
  )
  const result = measureBundle(key, dir)
  assert.deepEqual(Object.keys(result.assets), ['client', 'html'])
  assert.equal(result.metrics['client-html-raw-kb'], marker.length / 1000)
  writeFileSync(join(dir, 'index.html'), '<script src="/landing/missing.js"></script>')
  assert.throws(() => measureBundle(key, dir), /预渲染页面缺少可核验/)
})
