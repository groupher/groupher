import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
const [reportFile, afterFile, output] = process.argv.slice(2)
const report = JSON.parse(readFileSync(reportFile, 'utf8'))
const relative = (name) => name.slice(name.lastIndexOf('/groupher/') + '/groupher/'.length)
const digest = (value) => createHash('sha256').update(value).digest('hex')
const baseline = report.testResults.map((entry) => ({ file: relative(entry.name), cases: entry.assertionResults.map(({ fullName }) => fullName) }))
const original = [
  ['frontend/core/ui/HomeLogo/index.test.tsx', 'HomeLogo renders without store providers'],
  ['frontend/core/ui/LogoList/index.test.tsx', '<LogoList /> renders only linked logos without comma separators'],
  ...['renders a bottom message inline without appending punctuation', 'uses text-only cancel by default for inline editors', 'allows bottom bars to opt into text-only cancel'].map((name) => ['frontend/core/unit/DsbThread/SavingBar/index.test.tsx', 'SavingBar views ' + name]),
]
for (const [file, name] of original) { const entry = baseline.find((row) => row.file === file); if (entry) entry.cases.push(name); else baseline.push({ file, cases: [name] }) }
const removals = {
  'frontend/core/ui/HomeLogo/index.test.tsx': ['纯渲染与静态图片名称；没有独有业务边界。', []],
  'frontend/core/hooks/useAccentColor/index.test.tsx': ['仅断言返回固定 COLOR.CUSTOM token；真实主题色持久化由场景验证。', ['workspace.appearance.publish']],
  'frontend/core/hooks/usePrimaryColor/index.test.tsx': ['仅断言返回固定 COLOR.CUSTOM token；场景实际比较写前写后的 CSS 主色并由访客读回。', ['workspace.appearance.publish']],
  'frontend/core/unit/DsbThread/useDsbSalon.test.ts': ['大量mock useTwBelt后只比较 opacity class字符串，不验证业务行为。', []],
  'frontend/core/unit/DsbThread/Appearance/FloatBackground/salon/index.test.ts': ['mock class生成器后仅断言h-2、primary-bg、vivid-dark静态class。', []],
  'frontend/core/unit/DsbThread/Appearance/KanbanLayout/salon/item_card_layout.test.ts': ['mock class生成器后仅断言overlay高度class；不删除Kanban排序、权限或恢复逻辑。', []],
  'frontend/core/unit/DsbThread/SideMenu/ThreadMenu/Post/constant.test.ts': ['静态菜单数组顺序、icon、path和翻译key，不是路由准入或权限；真实导航合同另保留。', ['workspace.cms.settings-return']],
  'frontend/core/stores/article/tests/index.test.ts': ['仅对通用commit赋值后读回一个boolean，重复store基础赋值机制；Article身份、Query和缓存边界保留。', []],
}
const consolidated = {
  'frontend/core/stores/community/tests/index.test.ts': ['frontend/core/stores/projections.test.ts', '原样保留hydration默认值、Query投影及thread数据断言。'],
  'frontend/core/stores/articleList/tests/index.test.ts': ['frontend/core/stores/projections.test.ts', '原样保留按键更新过滤器、不覆盖其他filter的断言。'],
  'frontend/core/stores/locale/tests/index.test.ts': ['frontend/core/stores/projections.test.ts', '原样保留locale与localeData状态转换。'],
  'frontend/core/unit/ViewsCount/index.test.tsx': ['frontend/core/unit/ArticleView/statsPresentation.test.tsx', '保留未测量不显示数值、已测量159显示159；仅删除class实现断言。'],
  'frontend/core/unit/ArticleView/ArticleBaseStats/index.test.tsx': ['frontend/core/unit/ArticleView/statsPresentation.test.tsx', '保留Summary缺失时不伪造浏览数；仅删除class实现断言。'],
}
const partial = {
  'frontend/core/ui/LogoList/index.test.tsx': ['静态href/src/分隔符与后缀断言删除；保留hover tooltip和文档入口。', []],
  'frontend/core/unit/DsbThread/SavingBar/index.test.tsx': ['删除前三条纯展示参数断言；保留saving隐藏取消、aria-busy状态。', ['workspace.appearance.publish','workspace.appearance.discard']],
}
function moduleOf(file) {
  if (file.startsWith('frontend/core/unit/DsbThread/')) return file.split('/').slice(0,6).join('/')
  if (file.startsWith('frontend/core/')) return file.split('/').slice(0,4).join('/')
  return file.split('/').slice(0,3).join('/')
}
function policy(file) {
  if (/backend\/auth|dev-gateway|Account|Passport|Gate|\/auth\/|oauth/.test(file)) return ['身份、权限、会话及跨域协议的独有分支，已有E2E仅覆盖主路径。', ['workspace.navigation.permissions','workspace.appearance.denied']]
  if (/CMS\/Docs|MarkdownEditor|RichEditor|CoverEditor|\/lib\//.test(file)) return ['算法、编解码、编辑器/AST、版本状态或协议边界；41场景没有逐分支等价覆盖。', []]
  if (/query|mutation|Pending|Draft|Recovery|Receipt|store|stores|Logger|Monitoring|monitor/.test(file)) return ['查询状态、账号隔离、迟到响应、重试恢复、UTC过滤或数据投影的独有断言，不能由成功E2E替代。', []]
  if (/schema|graphql|cloudflare|build-auth|config|routes|platform/.test(file)) return ['运行时/生成/路由合同及错误边界；保留原生契约核对。', []]
  if (/Appearance/.test(file)) return ['现有E2E验证主题保存/拒绝/撤回，未验证该具体布局控制、字段映射或编辑事务，保留独有逻辑。', ['workspace.appearance.publish','workspace.appearance.denied','workspace.appearance.discard']]
  if (/Kanban|Ticket|Comments|CommunitySubscription/.test(file)) return ['场景覆盖真实读取/互动主链路，单测仍保留分页、乐观更新、权限、并发或异常分支。', ['community.kanban.read','workspace.kanban.rename','community.post.discussion']]
  return ['保留当前断言的独有交互、状态、数据或运行时边界；未找到现有41场景逐断言等价覆盖，不以同名模块删除。', []]
}
const modules = {}
const files = baseline.sort((a,b) => a.file.localeCompare(b.file)).map(({file,cases}) => {
  const source = execFileSync('git', ['show', 'HEAD:' + file], {encoding:'utf8',maxBuffer:4*1024*1024})
  const [reason, scenarios] = removals[file] || partial[file] || policy(file)
  const merge = consolidated[file]
  const action = removals[file] ? 'delete-presentation-or-implementation-detail' : merge ? 'merge-preserve-behaviors' : partial[file] ? 'partial-delete-presentation' : 'retain-unique-boundaries'
  const module = moduleOf(file)
  const row = {file,module,action,reason:merge?.[1] || reason,target:merge?.[0] || null,e2e:scenarios,baselineTests:cases.length,baselineSourceDigest:digest(source),mocks:(source.match(/\bvi\.(?:mock|doMock)\s*\(/g)||[]).length,assertions:source.split('\n').flatMap((line,index)=>/\bexpect(?:\.|\()/.test(line)?[{line:index+1,text:line.trim()}]:[]),cases:cases.map(behavior=>({behavior,decision:partial[file] ? original.some(([path,title])=>path===file&&title===behavior) ? 'delete-presentation' : 'retain-unique-boundary' : action,reason:merge?.[1]||reason})),currentExists:existsSync(file),currentSourceDigest:existsSync(file)?digest(readFileSync(file)):null}
  const entry=modules[module]??={files:0,tests:0,actions:{},policy:policy(file)[0]};entry.files++;entry.tests+=cases.length;entry.actions[action]=(entry.actions[action]||0)+1
  return row
})
const after = afterFile && afterFile !== '-' ? JSON.parse(readFileSync(afterFile,'utf8')) : null
const result={schema:1,baselineRevision:execFileSync('git',['rev-parse','HEAD'],{encoding:'utf8'}).trim(),method:'完整原生清单逐文件登记；模块职责、交互候选和大量mock候选人工审查；case身份、断言位置、源码摘要与数量自动核验。相邻场景仅表明主链路，不声称逐分支等价。',before:{files:files.length,tests:files.reduce((n,f)=>n+f.baselineTests,0)},after:after?{files:after.testResults.length,tests:after.numTotalTests,passed:after.numPassedTests,failed:after.numFailedTests}:null,modules,files}
if(result.before.files!==401||result.before.tests!==2106)throw Error('原始清单不是401/2106')
writeFileSync(output,JSON.stringify(result,null,2)+'\n')
console.log(JSON.stringify({before:result.before,after:result.after,modules:Object.keys(modules).length,files:files.length}))
