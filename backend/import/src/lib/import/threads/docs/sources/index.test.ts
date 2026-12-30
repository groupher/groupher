import { describe, expect, it } from 'vitest'

import { createSourceWorkspace } from '../../../platforms/github/repo/workspace/sourceWorkspace'
import type { TSourceNode } from '../contracts'
import { parseGitHubNavigation } from './index'

const workspace = (files: Record<string, string>) =>
  createSourceWorkspace('a'.repeat(40), new Map(Object.entries(files)))

const pages = (nodes: TSourceNode[]): string[] =>
  nodes.flatMap((node) =>
    node.type === 'page' ? [node.sourcePath] : 'pages' in node ? pages(node.pages) : [],
  )

describe('GitHub 静态导航', () => {
  it('VitePress 多个路由复用侧栏，动态映射只保留声明的数组', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        '.vitepress/config.ts':
          'const guide = [{text:"Start", link:"/guide/"}]; function sidebar(){return [{text:"Guide",items:guide}].map(x=>x)}; export default defineConfig({themeConfig:{sidebar:{"/guide/":sidebar(),"/api/":sidebar()}}})',
        'guide/index.md': '# Home',
        'README.md': '# Site',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual(['guide/index.md'])
    expect(result.excluded).toEqual([{ sourceRef: 'README.md', reason: 'unlisted' }])
    expect(result.badSmells.map((item) => item.code)).toEqual(['unsupported_dynamic_config'])
  })

  it('Rspress 按语言选取导航，保留站点根链接并排除共享片段', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'website/rspress.config.ts': 'export default defineConfig({lang:"en",root:"docs"})',
        'website/docs/en/_nav.json': '[{"text":"Guide","link":"/guide/"}]',
        'website/docs/en/guide/_meta.json': '["start","intro"]',
        'website/docs/en/guide/start.mdx': '# Start\n\n[Intro](/guide/intro#top)',
        'website/docs/en/guide/intro.mdx': '# Intro\n\n## Top',
        'website/docs/zh/guide/intro.mdx': '# 介绍',
        'website/docs/en/shared/intro.mdx': '# Fragment',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual([
      'website/docs/en/guide/start.mdx',
      'website/docs/en/guide/intro.mdx',
    ])
    expect(result.links).toEqual([
      expect.objectContaining({
        type: 'internal',
        target: 'website/docs/en/guide/intro.mdx',
        anchor: 'top',
      }),
    ])
    expect(result.excluded.map((item) => item.reason)).toEqual([
      'shared_fragment',
      'other_language',
    ])
  })

  it('Nextra 使用 JSON 元数据中的标题和顺序，隐藏项不进入导航', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'pages/_meta.json':
          '{"index":"Introduction","guide":"Guide","private":{"display":"hidden"}}',
        'pages/index.mdx': '# Home',
        'pages/guide/_meta.json': '{"second":"Second","first":"First"}',
        'pages/guide/first.mdx': '# First',
        'pages/guide/second.mdx': '# Second',
        'pages/private.md': '# Private',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual([
      'pages/index.mdx',
      'pages/guide/second.mdx',
      'pages/guide/first.mdx',
    ])
    expect(result.excluded).toEqual([{ sourceRef: 'pages/private.md', reason: 'hidden' }])
  })

  it('Fumadocs 目录、分隔符、缺失页与外链分别处理', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'content/docs/meta.json': '{"pages":["guide","[Project](https://example.org)"]}',
        'content/docs/guide/meta.json': '{"pages":["---Basics---","start","missing"]}',
        'content/docs/guide/start.mdx': '# Start',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual(['content/docs/guide/start.mdx'])
    expect(result.badSmells).toEqual([
      expect.objectContaining({ code: 'missing_navigation_target', level: 'error' }),
    ])
    expect(JSON.stringify(result.tree.navigation)).toContain('https://example.org')
  })

  it('Fumadocs 将隐式首页放在分组前，省略符先展开文件再展开目录', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'content/docs/meta.json': '{"pages":["guide"]}',
        'content/docs/guide/meta.json': '{"pages":["first","...","!hidden"]}',
        'content/docs/guide/index.md': '# Index',
        'content/docs/guide/first.md': '# First',
        'content/docs/guide/a/index.md': '# A',
        'content/docs/guide/z.md': '# Z',
        'content/docs/guide/hidden.md': '# Hidden',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual([
      'content/docs/guide/index.md',
      'content/docs/guide/first.md',
      'content/docs/guide/z.md',
      'content/docs/guide/a/index.md',
    ])
    expect(result.excluded).toEqual([
      { sourceRef: 'content/docs/guide/hidden.md', reason: 'hidden' },
    ])
  })

  it('Fumadocs 缺根级声明时标明根分组顺序需要确认', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'app/source.ts': 'export const source = {}',
        'content/docs/core/meta.json': '{"root":true,"pages":["intro"]}',
        'content/docs/api/meta.json': '{"root":true,"pages":["index"]}',
        'content/docs/core/intro.md': '# Intro',
        'content/docs/api/index.md': '# API',
      }),
      { root: 'content/docs' },
    )
    expect(result.badSmells).toEqual([
      expect.objectContaining({ code: 'uncertain_navigation_order' }),
    ])
  })

  it('Starlight 解析内部 link 和字符串项，按侧栏顺序展开自动目录', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'astro.config.mjs':
          'export default defineConfig({integrations:[starlight({sidebar:[{link:"/welcome/",label:"Welcome"},{label:"Guide",items:["guide/intro"]},{label:"API",autogenerate:{directory:"api"}}]})]})',
        'src/content/docs/welcome.md': '# Home',
        'src/content/docs/guide/intro.md': '# Intro',
        'src/content/docs/api/a.md': '---\nsidebar:\n  order: 2\n---\n# A',
        'src/content/docs/api/b.md': '---\nsidebar:\n  order: 1\n---\n# B',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual([
      'src/content/docs/welcome.md',
      'src/content/docs/guide/intro.md',
      'src/content/docs/api/b.md',
      'src/content/docs/api/a.md',
    ])
  })

  it('Docusaurus 解析 CommonJS 分组和文档 ID，保留 slug', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'website/sidebars.js': 'module.exports = {docs:{Guide:["intro","start"]}}',
        'docs/intro.md': '---\nid: start\nslug: /welcome\n---\n# Welcome\n\n## Section',
        'docs/introduction.md': '---\nid: intro\n---\n# Intro\n\n[Start](start#section)',
        'docs/components/_Note.mdx': '# Note',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual(['docs/introduction.md', 'docs/intro.md'])
    expect(result.links[0].target).toBe('docs/intro.md')
    expect(JSON.stringify(result.tree.navigation)).toContain('/welcome')
    expect(result.excluded).toEqual([
      { sourceRef: 'docs/components/_Note.mdx', reason: 'shared_fragment' },
    ])
  })

  it('MkDocs 按 README 展开目录，区分引用定义、图片和代码块', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'mkdocs.yml': 'nav:\n  - Guides: guide/\n  - Home: index.md',
        'docs/index.md':
          '# Home\n\n[Guide][start]\n\n[start]: guide/start.md#setup\n\n![Logo](logo.png)\n\n    [Ignored](missing.md)',
        'docs/guide/README.md': '# Guides\n\n- [Start](start.md)',
        'docs/guide/start.md': '# Start\n\n## Setup\n\n[Home](../index.md)',
      }),
    )
    expect(pages(result.tree.navigation)).toEqual([
      'docs/guide/README.md',
      'docs/guide/start.md',
      'docs/index.md',
    ])
    expect(result.links.map((item) => item.target)).toEqual([
      'docs/index.md',
      'docs/guide/start.md',
      'docs/guide/start.md',
    ])
    expect(result.badSmells).toEqual([
      expect.objectContaining({ code: 'unresolved_asset', level: 'error' }),
    ])
  })

  it.each([
    '../secret.md',
    '%2e%2e/secret.md',
    '//example.org',
    'javascript:alert(1)',
    'file:///etc/passwd',
    '%252e%252e/x',
  ])('拒绝危险路径 %s', async (target) => {
    await expect(
      parseGitHubNavigation(
        workspace({
          'mkdocs.yml': 'nav:\n  - Page: ' + JSON.stringify(target),
          'docs/index.md': '# Home',
        }),
      ),
    ).rejects.toThrow()
  })

  it('生成式 API 和站点组件有明确排除原因', async () => {
    const docs = await parseGitHubNavigation(
      workspace({
        'content/docs/meta.json': '{"pages":["index","generated"]}',
        'content/docs/index.md': '# Home',
        'content/docs/generated.mdx': 'import { API } from "fumadocs-ui/components/api"\n<API />',
      }),
    )
    expect(docs.excluded).toEqual([
      { sourceRef: 'content/docs/generated.mdx', reason: 'generated_api' },
    ])
    const site = await parseGitHubNavigation(
      workspace({
        'sidebars.ts': 'export default {docs:["index","errors"]}',
        'docs/index.md': '# Home',
        'docs/errors.mdx': 'import Errors from "@site/src/components/Errors"\n<Errors />',
      }),
    )
    expect(site.excluded).toEqual([{ sourceRef: 'docs/errors.mdx', reason: 'component_page' }])
  })

  it('不自动补齐缺失引用或跨根页面', async () => {
    const result = await parseGitHubNavigation(
      workspace({
        'mkdocs.yml': 'nav:\n  - Home: index.md',
        'docs/index.md': '# Home\n\n[Missing](missing.md#x)\n\n[External](https://example.org)',
        'docs/missing.md': '# Unlisted',
      }),
    )
    expect(result.links).toMatchObject([{ type: 'unresolved', anchor: 'x' }, { type: 'external' }])
    expect(result.badSmells).toEqual([
      expect.objectContaining({ code: 'unresolved_link', level: 'error' }),
    ])
    expect(result.excluded).toEqual([{ sourceRef: 'docs/missing.md', reason: 'unlisted' }])
  })

  it('动态配置不执行，不能静态读取时拒绝', async () => {
    await expect(
      parseGitHubNavigation(
        workspace({
          'sidebars.ts': 'export default makeSidebar(process.env.SECRET)',
          'docs/index.md': '# Home',
        }),
      ),
    ).rejects.toThrow('unsupported dynamic export')
  })
})

it('MkDocs 显式锚点按实际声明计数，保留导航与正文链接，拒绝重复声明', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: index.md\n  - Setup: index.md#setup',
      'docs/index.md': [
        '# Home',
        '[Setup](#setup) [Details](#details) [Duplicate](#duplicate)',
        '## **Installation** {#setup}',
        'Details {#details}',
        '## First {#duplicate}',
        '## Second {#duplicate}',
      ].join('\n\n'),
    }),
  )
  expect([...result.navigationLinks.values()]).toEqual([
    { target: 'docs/index.md', anchor: 'setup' },
  ])
  expect(result.links).toMatchObject([
    { type: 'internal', target: 'docs/index.md', anchor: 'setup' },
    { type: 'internal', target: 'docs/index.md', anchor: 'details' },
    { type: 'unresolved', anchor: 'duplicate' },
  ])
  expect(result.badSmells).toEqual([
    expect.objectContaining({ code: 'ambiguous_anchor', level: 'error' }),
  ])
})

it('站内导航和正文的锚点独立于目标，保留原始编码', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: index.md\n  - Section: index.md#part%20one',
      'docs/index.md':
        '# Home\n\n## Section {#part%20one}\n\n[Self](#part%20one)\n\n[Malformed](#part#two)',
    }),
  )
  expect(result.navigationLinks.get('link:docs/index.md#part%20one')).toEqual({
    target: 'docs/index.md',
    anchor: 'part%20one',
  })
  expect(result.links).toMatchObject([
    { type: 'internal', target: 'docs/index.md', anchor: 'part%20one' },
    { type: 'unresolved' },
  ])
  expect(result.badSmells).toEqual([
    expect.objectContaining({ code: 'invalid_anchor', level: 'error' }),
  ])
})

it('静态 HTML 路由解析为唯一已选正文，保留真实标题锚点和站点根', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      '.vitepress/config.ts':
        'export default {themeConfig:{sidebar:[{text:"Home",link:"/"},{text:"Guide",link:"/guide/"},{text:"CLI",link:"/cli"}]}}',
      'index.md':
        '# Home\n\n[Guide](/guide/index.html#injectmanifest-strategy)\n\n[CLI](cli.html#presets)\n\n[Root](/index.html)',
      'guide/index.md': '# Guide\n\n## injectManifest strategy <Badge text="New" />\n\n[Home](/)',
      'cli.md': '# CLI\n\n## Presets',
    }),
  )
  expect(result.links).toMatchObject([
    { type: 'internal', target: 'guide/index.md', anchor: 'injectmanifest-strategy' },
    { type: 'internal', target: 'cli.md', anchor: 'presets' },
    { type: 'internal', target: 'index.md' },
    { type: 'internal', target: 'index.md' },
  ])
  expect(result.badSmells).toEqual([])
})

it('未列入导航、跨站路径、缺失锚点和重复标题不产生错误映射', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: index.md\n  - Guide: guide.md',
      'docs/index.md':
        '# Home\n\n[Hidden](/hidden.html)\n\n[Toolkit](/toolkit/index.html)\n\n[Absent](guide.html#missing)\n\n[Ambiguous](guide.html#same)',
      'docs/guide.md': '# Guide\n\n## Same\n\n## Same',
      'docs/hidden.md': '# Hidden',
    }),
  )
  expect(result.links.map((link) => link.type)).toEqual([
    'unresolved',
    'unresolved',
    'unresolved',
    'unresolved',
  ])
  expect(result.badSmells.map((item) => item.code)).toEqual([
    'unresolved_link',
    'unresolved_link',
    'unresolved_anchor',
    'ambiguous_anchor',
  ])
})

it('根目录路由冲突时不能猜测首页', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - First: index.md\n  - Other: page.md',
      'docs/index.md': '# Home\n\n[Root](/)',
      'docs/page.md': '---\nslug: /\n---\n# Other',
    }),
  )
  expect(result.links[0].type).toBe('unresolved')
  expect(result.badSmells.map((item) => item.code)).toContain('ambiguous_route')
})

it('只返回已存在的根内 PNG，查询参数、片段和外部图片保持阻断', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: guide/index.md',
      'docs/guide/index.md':
        '# Home\n\n![Image](../img/test.png)\n\n![External](https://example.org/test.png)\n\n![Query](../img/test.png?v=1)\n\n[Query](index.html?v=1)',
      'docs/img/test.png': 'png',
    }),
  )
  expect(result.images).toEqual([
    { sourceRef: 'docs/guide/index.md', href: '../img/test.png', target: 'docs/img/test.png' },
  ])
  expect(result.badSmells.map((item) => item.code)).toEqual([
    'unresolved_asset',
    'unresolved_asset',
    'unresolved_link',
  ])
  expect(result.links[0].type).toBe('unresolved')
})

it('识别静态属性锚点与 Docusaurus 文档根，不把其他子站当作本站', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'sidebars.ts': 'export default {docs:["intro","guide"]}',
      'docs/intro.md':
        '# Start\n\n[Guide](/docs/guide#locale)\n\n[Other](/docs/next/guide)\n\n[Fake](/docs/guide#code-only)',
      'docs/guide.md': '# Guide\n\n## Locale {#locale}\n\n    { #code-only }',
    }),
  )
  expect(result.links).toMatchObject([
    { type: 'internal', target: 'docs/guide.md', anchor: 'locale' },
    { type: 'unresolved' },
    { type: 'unresolved' },
  ])
})

it('带空格的斜线标题按站点静态锚点规则保留双连字符', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'rspress.config.ts': 'export default defineConfig({root:"docs",lang:"en"})',
      'docs/en/_meta.json': '["index"]',
      'docs/en/index.md':
        '# Home\n\n[Formats](#esm--cjs)\n\n## ESM / CJS <RsbuildDocBadge text="New" />',
    }),
  )
  expect(result.links[0].type).toBe('internal')
})

it('MkDocs 仅识别正文里的静态属性，不把代码块当锚点', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: index.md',
      'docs/index.md':
        '# Home\n\n[Locale](#locale)\n\n[Code](#code-only)\n\n* **Locale**{ #locale }\n\n```\n{ #code-only }\n```',
    }),
  )
  expect(result.links.map((item) => item.type)).toEqual(['internal', 'unresolved'])
})

it('图片越界、非法编码和危险来源只报告页面级阻断，不读取目标文件', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Home: index.md',
      'docs/index.md':
        '# Home\n\n![](../private/setup.png)\n\n![](%2e%2e/private/setup.png)\n\n![](%FF.png)\n\n![](javascript:alert.png)',
      'private/setup.png': 'private',
    }),
  )
  expect(result.images).toEqual([])
  expect(result.badSmells).toHaveLength(4)
  expect(
    result.badSmells.every(
      (item) =>
        item.code === 'unresolved_asset' &&
        item.level === 'error' &&
        item.sourceRef === 'docs/index.md',
    ),
  ).toBe(true)
})

it('区分 MkDocs 静态斜线标题、插件生成的锚点和图标链接', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'mkdocs.yml': 'nav:\n  - Guide: guide.md',
      'docs/guide.md': [
        '# Guide',
        '[Heading](#localizationtranslation) [Generated](#cli-command)',
        '[Icon](img/favicon.ico) [Missing](img/absent.ico)',
        '## Localization/Translation',
        '::: mkdocs-click',
      ].join('\n\n'),
      'docs/img/favicon.ico': 'icon',
    }),
  )
  expect(result.links.map((link) => link.type)).toEqual([
    'internal',
    'unresolved',
    'unresolved',
    'unresolved',
  ])
  expect(result.badSmells.map((item) => item.code)).toEqual([
    'unresolved_anchor',
    'unsupported_icon_link',
    'missing_icon_link',
  ])
})

it('Docusaurus 内联代码中的斜线按标题文本处理，保留跨站和未选页面阻断', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'sidebars.ts': 'export default {docs:["intro","guide"]}',
      'docs/intro.md':
        '# Start\n\n[Code](/docs/guide#domaineventname) [Other](/toolkit) [Hidden](/docs/private)',
      'docs/guide.md': '# Guide\n\n## `domain/eventName`',
      'docs/private.md': '# Private',
    }),
  )
  expect(result.links.map((link) => link.type)).toEqual(['internal', 'unresolved', 'unresolved'])
})

it('Fumadocs 仅将静态明确的标题 ID 和可见文本作为锚点', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'content/docs/meta.json': '{"pages":["index","guide"]}',
      'content/docs/index.mdx': [
        '# Start',
        '[Custom](guide#layout-tabs) [Default](guide#layout-tabs-dropdown)',
        '[Text](guide#use-code) [Dynamic](guide#deploy-on-framework)',
        '[Duplicate](guide#same) [Missing](guide#absent)',
      ].join('\n\n'),
      'content/docs/guide.mdx': [
        '# Guide',
        '## Layout Tabs (Dropdown) [#layout-tabs]',
        '## Use <span>Code</span>',
        '## Deploy on {props.framework}',
        '## One [#same]',
        '## Two [#same]',
        '```mdx\n## Fake [#absent]\n```',
      ].join('\n\n'),
    }),
  )
  expect(result.links.map((link) => link.type)).toEqual([
    'internal',
    'unresolved',
    'internal',
    'unresolved',
    'unresolved',
    'unresolved',
  ])
  expect(result.badSmells.map((item) => item.code)).toEqual([
    'unresolved_anchor',
    'unresolved_anchor',
    'ambiguous_anchor',
    'unresolved_anchor',
  ])
})

it('Fumadocs 省略符展开保留声明顺序并提示自动排序待确认', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'content/docs/meta.json': '{"pages":["ui"]}',
      'content/docs/ui/meta.ts':
        'export default {root:true,pages:["index","theme","---References---","..."]}',
      'content/docs/ui/index.mdx': '# Home',
      'content/docs/ui/theme.mdx': '# Theme',
      'content/docs/ui/search.mdx': '# Search',
      'content/docs/ui/components/index.mdx': '# Components',
    }),
  )
  expect(pages(result.tree.navigation).slice(0, 2)).toEqual([
    'content/docs/ui/index.mdx',
    'content/docs/ui/theme.mdx',
  ])
  expect(result.badSmells).toContainEqual(
    expect.objectContaining({
      code: 'uncertain_navigation_order',
      sourceRef: 'content/docs/ui/meta.ts',
    }),
  )
})

it('Fumadocs 解析代码标题中的斜线，非 HTTP 联系方式仅阻断所在页', async () => {
  const result = await parseGitHubNavigation(
    workspace({
      'content/docs/meta.json': '{"pages":["index","contact"]}',
      'content/docs/index.mdx':
        '# Home\n\n[Status](#liveness-healthlive)\n\n## Liveness: `/health/live`',
      'content/docs/contact.mdx': '# Contact\n\n[Email](mailto:hello@example.org)',
    }),
  )
  expect(result.links.map((link) => link.type)).toEqual(['internal', 'unresolved'])
  expect(result.badSmells).toEqual([
    expect.objectContaining({
      code: 'unresolved_link',
      level: 'error',
      sourceRef: 'content/docs/contact.mdx',
    }),
  ])
})
