# M3.0 原生包 v2 跨端合同

[清单 schema](manifest.schema.json) · [样本 A](A/manifest.json) · [样本 B](B/manifest.json) · [拒绝用例 C](C.json) · [Docs 定稿](../../../feature/docs/roadmap/architecture/import-contract.md)

## Worker 接口

`decodeNativePackage(files: ReadonlyMap<string, Uint8Array>)` 接收含清单的原始文件，`decodeNativeZip(archive: Uint8Array)` 读取 ZIP 后执行相同检查。返回 `manifest`、以 contentKey 为键的 `bodies` 和 `blockers`。阻断项包含 reason 和 path。调用方须在应用前检查阻断项并重新核验资源类型、所有权与授权。解析不产生 Job、计划或业务写入。

## 文件和身份

- 根文件为 `manifest.json`。只接受 `version: 2`、`scope: public | draft`，单集合也必须使用非空 `collections`。范围描述来源版本，不能授予权限或直接发布。包内 sourceKey 只用于声明，服务端核实连接归属。
- 清单和正文为严格 UTF-8 JSON，拒绝重复属性（含转义后同名）、非法编码和危险对象键。清单逐层闭合，字段名大小写敏感。数组决定顺序。路径相对根目录，拒绝绝对路径、盘符、反斜杠、控制字符、空段、点段、重复路径和符号链接。按文件原始字节计算 SHA-256 小写十六进制，包含换行，不先重排 JSON。摘要长度或编码错误在摘要比对阶段拒绝。
- `sourceCollectionKey`、`contentKey`、`assetKey` 各自包内唯一。`nodeKey` 在单集合内跨 Tab、Group、Page、Link 唯一。Tab 的 `groups` 项不带 type，递归 `pages` 中的 Group 必带 `type: group`。Page 的 hidden、unlisted 可省略，缺省为 false。每集合每正文最多一个正式位置，Pin 指向本集合 Page。Link 必须同时指定 sourceCollectionKey、nodeKey、contentKey，三者必须指向同一正式页。
- 正文编码为 `plate-v1`，根是 Plate 节点数组。先建立所有正式页索引，再解析链接，允许正文互链。内部链接用 `a.target` 对象，接受单独 contentKey 或 sourceCollectionKey 与 nodeKey 成对，可附 contentKey 交叉核验。禁止同时提供 url。外部链接用真实 Plate 的 `a.url`，仅允许无凭据的绝对 HTTP(S) URL，拒绝控制字符、空白和反斜杠。包内图片用 `img.assetKey` 指向已核验的资源，禁止外部图片 URL。
- 导航 Link 与内部正文 a 可在节点上单独带可选的 anchor，使用原始片段，无前导 #。非空字符串，禁止 #、反斜杠、空白及控制字符。target 严格保留定位键，外部链接的片段放在 url 中。锚点不参与目标身份与依赖定位，重建时在授权地址末尾追加 # 和原片段。
- **应用限制**。实测 `@groupher/rich-editor` 0.0.36 的 `validateValue` 接受 B 的链接正文，拒绝 A/B 的 `img`，诊断为 `unknown_node`。包内图片是显式资源引用扩展。仅允许顶层图片。Worker 检查 PNG 签名、块校验和、尺寸、通道、压缩流和扫描线，受支持原图进入授权处理。损坏或不支持的图片保留阻断。授权上传后先核对稳定引用和摘要，再由 Publisher 分段处理文本及图片。禁止用删图、占位文本或 Markdown 代替实际写入。普通 Plate 节点须通过现有 Publisher 校验。内部链接在目标身份分配后重建，不能把包内 target 对象直接交给编辑器当 URL。

## 初始解码上限

以下是 M3.0 输入保护值，继承 Worker 归档、预览和 Publisher 边界。它们不承诺事务容量。M3.6 另测计划页数、事务时间和批次预算。

| 维度                 | 含边界上限                                                             |
| -------------------- | ---------------------------------------------------------------------- |
| ZIP 压缩字节         | 50 MiB                                                                 |
| 文件总量（含清单）   | 5,000 个，展开合计 100 MiB                                             |
| 清单、单个资源       | 各 10 MiB                                                              |
| 单篇正文             | 原始 UTF-8 2 MiB，20,000 个 Plate 节点，JSON 对象或数组深度 64，根为 0 |
| 导航                 | 6,000 个节点及 Pin，深度 32，Tab 为 1                                  |
| 单个路径、标识及标题 | 路径与标识各 1,024，标题 2,048 个 UTF-16 码元                          |
| URL                  | 2,048 个 UTF-16 码元                                                   |

ZIP 仅接受普通文件、目录、存储或 Deflate。拒绝加密、多卷、ZIP64、符号链接、重复路径、大小或 CRC 不符及越界记录。先限制声明大小，再限制实际输出。路径仅作为内存键，不写文件系统。归档条目数包含目录。拒绝未声明文件和重复 Pin。原始 JSON 容器嵌套不得超过 128 层。

## 错误对照

错误包含 `stage`、`reason`、`path`。C.json 的 stage 和 reason 为跨端对照值，path 使用点分字段和零起始数组下标。正文错误在路径前加对应文件名。结构问题归 `schema`，资源、身份、引用和正文语义归 `semantic`，归档与原始 JSON 问题归 `archive`，上限归 `limit`。每次以单一变更核对首个失败原因，禁止回显正文和凭据。任何失败均在生成计划和落库前返回。
