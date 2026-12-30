# M3.0 原生包 v2 离线校验

> 状态：current

[多集合合同 § M3 原生包 v2](../../../feature/docs/roadmap/architecture/import-contract.md#m3-原生包-v2) 第 75–112 行给出清单与引用规则，第 138–151 行定义键的作用域。[验收剧本第 43 行](../../roadmap/import-export-acceptance.md#L43)指定三组夹具。这里的 A、B、C 是包样本编号。

## 复跑

在 docs-refactor 工作树根目录运行。使用本工作树已有的 Node.js v24.12.0 和 pnpm 目录中的 Ajv 8.20.0。脚本只读取本地夹具，断言失败时退出码非零。

```sh
node docs/import/m3-0/a/check.cjs
```

本次结果，退出码 0。

```text
A 通过
B 通过
B 正文链接三键一致通过
B 导航与正文锚点通过
C 48 例按预期拒绝 { schema: 22, semantic: 26 }
```

## 输入与预期

- [A](A/manifest.json) 是单集合公开包。一个正式页、一份含加粗文字和图片的正文、一个 Pin。图片是 1×1 PNG。
- [B](B/manifest.json) 是双集合草稿包。Desktop 和 Cloud 各有一个同名 intro，各自使用独立正文，互相链接。两处 setup 复用同一正文，导航标题不同。Desktop 的隐藏页位于嵌套组内，另有 Link 指向该页。Cloud 的对应页未列出。两个集合均 Pin 本地 intro。
- [C](C.json) 每例从原始 B 独立复制。path 是从清单根开始的点分路径，数组下标从 0 开始。value 为 null 时删除字段，否则设置该值。指定 body 时从对应 contentKey 的正文根开始修改，按 UTF-8 JSON.stringify 结果重新计算摘要。stage 和 reason 是离线预期，供各端对照。非法路径只在内存中测试。

## 校验边界

[清单 schema](manifest.schema.json) 使用 JSON Schema 2020-12。检查版本、范围、字段、集合数组、递归导航、节点类型、引用形状和包内相对路径。Page 的 hidden、unlisted 可省略。路径拒绝绝对路径、盘符、反斜杠、控制字符、空段以及点和双点段。结构反例核对错误字段位置。

[离线检查](check.cjs) 在清单通过后查验文件字节和摘要。按包检查集合、正文和资源键，按集合检查全部导航键和正文正式位置。先收集 Page，再核对 Pin、Link 及正文引用。正文双向链接合法。正文链接同时提供集合、节点和内容键时，先定位 Page，再核对内容键。以 B 的 desktop-intro 首个链接为例，cloud/intro/cloud-intro 通过，cloud/intro/desktop-intro 因指向不一致拒绝，missing/intro/setup 因目标缺失拒绝。缺少 target、定位键不完整或键值类型错误也会给出明确诊断。合法对照与反例均重算正文摘要。C 的语义反例要求清单先通过，再比对具体拒绝原因。

## 初版夹具选择

- v2 示意只展示 draft，公开范围在 A 中写作 public。清单按示例字段闭合，使用非空字符串。嵌套 Group 沿用同一合同第 37–44 行的 type=group 与 pages 表达，顶层 groups 项沿用 v2 示例。Link 使用示例中的三个目标键。正文链接可按集合和节点或单独按内容定位。
- 摘要占位符没有指定编码。夹具按原文件字节计算 SHA-256 小写十六进制，包含末尾换行。schema 只要求非空字符串。[ImportPlan §3](../../import-plan.md#3-具体例子) 的计划摘要另有用途。
- plate-v1 夹具用 img.assetKey 和 a.target 演示引用。合同未定义完整节点编码。脚本仅检查这些样本中的引用。文件名 manifest.json、范围字面量、嵌套形状、摘要编码及正文布局需在跨端复核时确认。

## 链接锚点

按[稳定节点协议](../../m3-1/commit.md)在 B 内存副本的导航 Link 和正文 a 分别加入 anchor。正文摘要按改后字节重算。Worker 保留片段，重建正文时按授权节点地址追加 #intro。C 新增五例覆盖导航片段带 #、正文片段含空白或非字符串、两类 target 内误放 anchor。

## 初版离线检查范围

[架构方案 M3.0](../../roadmap/import-architecture-refactor.md#与-m2-并行实施的交接)要求各端核对同一输入。Worker 与 Phoenix 可复用 A、B 和 C 的单项变更，对照字段位置及拒绝原因。B 的共享正文与跨集合链接可供依赖图核对。目标绑定、授权、执行单元与事务由后续验收确认。

本次仅运行离线检查。尚未验证 ZIP 解压与符号链接、原始 JSON 重复属性、危险 URL、完整 Plate 编解码、图片解码、容量和深度上限、目标权限、失败零写入及发布回环。[交互设计](../../roadmap/import-export-ux.md#导出)要求单集合导出列出外部依赖，A 无集合外依赖。未运行 Worker、Phoenix、浏览器或数据库验收。

## Worker 对照

[跨端合同](contract.md)明确了文件名、范围、嵌套组、摘要编码、正文引用、错误分类及初始解码上限。Worker 的 [v2 入口](../../../../backend/import/src/lib/import/threads/docs/contracts/nativePackage.ts) 从原始文件或 ZIP 解码。A 和 B 的 PNG 通过原始字节校验，保留 assetKey 等待单元授权。损坏或不支持的图片仍报告阻断。C 的 48 例按同一阶段及原因拒绝。另测 ZIP 解压、符号链接、重复字段、危险 URL、摘要、容量与深度。命令在工作树根执行。

```sh
pnpm --filter @groupher/import test src/lib/import/threads/docs/contracts/nativePackage.test.ts
```

本次原生包定向测试 85 项通过。另用 archive.test.ts 的 R2 与 Phoenix 替身核对受权上传、回执、正文生成、暂存和提交。真实浏览器回环与数据库绑定另行验收。
