# M3.0 B 组公开仓库预期

> 状态：current

2026-12-29，Session B 依据[验收剧本](../../roadmap/import-export-acceptance.md)的七个固定提交核对。核对者为 AI，已收到 AI 交叉审查反馈，真人复审和签字待安排。使用 GitHub 公开树、配置和抽检文件，按导航逐项判读，未调用待测解析器或执行上游代码。清单只保留路径、标题、短定位词、引用及摘要。

[expectations.json](expectations.json) 的每条记录含完整提交、来源链接、归档地址、配置路径和文档根。路径相对文档根，只有配置和资源文件相对仓库根。文件计数限 scope 中的 .md 和 .mdx。navigation 是按下表范围预期的 Page 顺序，excluded 逐项给出排除理由。samples 取首、中央、末页，marker 是正文定位词或指令名，父链以导航为准。两个候选时只列首末。

| 框架       | 定稿来源                              | 文件 | 预期页 | 排除 | 静态判读与边界                                                                                                                                     |
| ---------- | ------------------------------------- | ---: | -----: | ---: | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| VitePress  | vite-pwa/docs                         |   59 |     59 |    0 | 按 prepareSidebar 中六个数组的声明顺序展开。不同路由的折叠状态不改变页序，目录链接指向 index。核对相对链接与 web-app-manifest 锚点。               |
| Rspress    | web-infra-dev/rslib                   |  156 |     73 |   83 | en 的 _nav.json 依次取 Guide、Config、API、Blog，递归读 _meta.json。排除 zh 78 篇、英文共享片段 4 篇及未列入导航的站点首页。Version 是外部入口。   |
| Nextra     | ski043/remix-docs                     |   27 |     27 |    0 | 根与两个子目录的 _meta.json 顺序。Introduction 对应正文标题 Remix Auth，末页 H1 重复 Strategy，需区分导航标题。外部图片指向 main，缺固定资源摘要。 |
| Fumadocs   | aarsxx/docs                           |   28 |      2 |   26 | 两个 root 分别抽取 Core 与 CLI 下的 Get Started。排除生成式 API 24 篇、中文页和未列出的 core/index.mdx。根之间的顺序为本次选择。                   |
| Starlight  | withastro/contribute.docs.astro.build |   34 |     33 |    1 | 静态 sidebar 与三段 autogenerate。按文件名推定自动组内顺序，排除未列出的 index.mdx。核对 Writing and Style Guide 到代码示例的锚点。                |
| Docusaurus | reduxjs/redux                         |   87 |     83 |    4 | 只取 Redux 的 docs 侧栏，排除三份组件片段及依赖组件的 api/errors.mdx，后者声明 slug /errors。核对文档 ID 和文件名差异，保留大小写。                |
| MkDocs     | mkdocs/mkdocs                         |   19 |     19 |    0 | 根 nav 指向两个目录，结合各自 README.md 和 implicit_index 推定顺序。CLI 的 mkdocs-click 指令需单独诊断，不能据此推断生成内容可用。                 |

## 复核

在指定 worktree 根运行。第一条只验证清单内部一致性，第二条重新读取固定提交的公开树、标题和定位词、引用以及已记录摘要的图片。两条均使用 Python 3 标准库，联网复核还需 curl。检查不执行框架配置，也不生成正文文件。

```sh
python3 docs/import/m3-0/b/verify.py
python3 docs/import/m3-0/b/verify.py --source
python3 docs/import/m3-0/b/verify.py --references
python3 docs/import/m3-0/b/verify.py --controls
python3 docs/import/m3-0/b/verify.py --supplement
python3 docs/import/m3-0/b/verify.py --supplement --references
python3 docs/import/m3-0/b/verify.py --large --source
```

本轮离线命令通过，输出依次为文件数、预期页数、排除数。联网证据来自逐仓核对，未整轮运行第二条命令。复审顺序时按 config 逐个查看对应提交，直接对照 navigation，不用解析器回填。

```text
VitePress 59 59 0
Rspress 156 73 83
Nextra 27 27 0
Fumadocs 28 2 26
Starlight 34 33 1
Docusaurus 87 83 4
MkDocs 19 19 0
合计 410 296 114
```

## 引用与负控

本轮单独运行 --references，七仓均通过。检查源文件中的 Markdown 链接、引用定义、href 或图片语法，按所在目录及站点路径解析目标，核对目标文件中的标题锚点。资源文件路径与引用分开核对。只检查清单所列位置，锚点按本组样本的标题规则推定，未验证实际路由。

--controls 先复核原始值，再在内存副本中修改一个字段。两次都按预期拒绝。

- MkDocs 的 assets[0].reference 改为 img/not-present.png，源文件无此图片。
- VitePress 的 links[0].target 改为 guide/index.md，实际解析到 guide/pwa-minimal-requirements.md。

## Fumadocs 补充样本

[单列清单](fumadocs.json)固定 [fuma-nama/fumadocs](https://github.com/fuma-nama/fumadocs/tree/e22bca4af09b1775f8010db1f74bfe5c9db09e54)，已读根 LICENSE 的 MIT 声明。只取 apps/docs/content/docs 下的 ui、headless、mdx、cli。GitHub 公开目录逐层核对共 276 篇，排除日语和繁体中文各 92 篇，英文预计 92 篇。四组分别为 30、44、15、3 篇。--supplement 输出 Fumadocs 276 92 184，--supplement --references 通过。统计独立于上表。

以根 meta.json 的顺序为起点，按四个 meta.ts 的静态条目确定本次复核范围，组内未显式排序的文件按目录和文件名排列，index 优先。完整顺序属于人工抽样预期，尤其是省略符、展开目录和自动组内顺序，仍需核对框架渲染结果。headless 的 contentlayer 和 custom-source 无同名页面，记录为缺失项。排除依赖动态框架参数的 (framework) 目录及根导航未列出的其他站点。允许用固定提交和明示范围做后续预览，配置只按文本读，不能执行。GitHub API 曾返回 403 限流，ZIP 未完整取得，尚缺归档摘要。未确认实际解析器是否支持这些静态声明及 MDX 组件。

## 百篇级单站

[单列清单](large.json)固定 [facebook/react-native-website](https://github.com/facebook/react-native-website/tree/ae08c875ac4b67f602f567205060fdfff919d3a1)，GitHub 标识为公开仓库，根 LICENSE 为 MIT。只取 website/docusaurus.config.ts 指向的 docs，含 legacy 和 the-new-architecture 两个子目录。website/sidebars.ts 的 docs、api、components 三个侧栏共 17 个顶层组，逐项按静态声明顺序展开，排除 12 个下划线开头的共享片段和 30 个未列入侧栏的文件。无跨版本、跨站点合并。

--large --source 通过，输出 Docusaurus 248 206 42。公开目录清单与 GitHub 树一致。首、中、末分别为 introduction.md、vibration.md、viewtoken.md。五处文档 ID 与文件名不同，按 frontmatter 记录映射。特别是 getting-started 指向 introduction.md，而 environment-setup 指向 getting-started.md，链接需按 ID 解析并保留锚点。中间页的 SnackPlayer 围栏只作为定位标识，实际转换需复核。206 是侧栏预期数，未验证全部正文可导入。新增样本独立于七仓和 Fumadocs 补充样本，归档待后续执行场次获取。

## 归档核对

本轮未找到可复用的本地 ZIP。对缺摘要且已确认许可的四份归档分别执行一次下载，最多同时两份。每份上限 64 MiB、120 秒，失败不自动重试，数据仅在内存中处理。核对 ZIP 提交注释和范围内路径集后才写 SHA-256。Starlight 完整接收 1,671,529 字节，摘要为 `61b6302c37984394a9394dfc5a5ed699b1a7ddc4a6c4783d6f298c39a5639059`。以下四份均为 curl 28 超时，部分字节已丢弃，未计算摘要。

| 来源                | 超时前收到的字节数 |
| ------------------- | -----------------: |
| web-infra-dev/rslib |          2,144,122 |
| reduxjs/redux       |          8,406,006 |
| mkdocs/mkdocs       |          3,357,613 |
| fuma-nama/fumadocs  |          1,792,696 |

复跑时以清单中的 archive 地址替换 URL，先确认许可。以下命令只计算完整归档摘要，下载失败会抛出异常。

```sh
python3 -c 'import hashlib,subprocess,sys; data=subprocess.check_output(["curl","-fsSL","--max-filesize","67108864","--max-time","120","--retry","0",sys.argv[1]]); print(hashlib.sha256(data).hexdigest())' URL
```

## 未覆盖与交接

- 七个提交的文件树均已核对。VitePress、Nextra、Starlight 的 ZIP 路径集也和提交树一致，记录了 SHA-256。GitHub 标识前六个样本中除 Fumadocs 外均为 MIT，MkDocs 为 BSD-2-Clause。许可仍需按具体文件复核。
- Fumadocs 的 GitHub 许可为空，固定树未见许可文件，只记录公开元数据和定位信息，未下载归档或资源。Core 的三条导航目标缺失，介绍页还引用缺失的 installation 路径。预期应提示缺失引用，不能补造页面。此基准暂不用于执行验收。补充样本单列于上节。
- 仅 MkDocs 的初始布局图片实查字节摘要。Nextra 外部图片及 Fumadocs 本地图片只定位引用。样本中的代码围栏、MDX 组件、插件指令和锚点仍需实测转换。未检查所有正文、链接或资源，也未核实渲染后导航。
- M3.6 需对百篇级单站记录实际归档摘要、解析器版本、真实 Page 数及差异，再核对预览、应用、回读、发布和导出。当前预测不作为通过结论。
