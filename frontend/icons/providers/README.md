# 上游图标快照

Site 和 IconHub 读取本目录的锁定快照。Phosphor Regular 与 Lucide 素材供两个入口共用，Phosphor Fill 只用于登记的系统状态。应用从本目录生成优化后的单个 SVG 和 Sprite，使用同一套 Provider、文件名和 symbol ID。应用同步素材时一并发布 `/icons/licenses/` 的上游许可。

| Provider  | 上游包与版本                                | 素材范围      | 许可                                                      |
| --------- | ------------------------------------------- | ------------- | --------------------------------------------------------- |
| FA        | `@fortawesome/free-regular-svg-icons@7.3.1` | Free Regular  | [Font Awesome 许可](licenses/FontAwesome.txt)             |
| Heroicons | `@heroicons/react@2.2.0`                    | 24px Outline  | [MIT](licenses/Heroicons.txt)                             |
| Lucide    | `lucide-static@1.85.0`                      | `icons/`      | [ISC 与衍生 Feather 图标的 MIT 许可](licenses/Lucide.txt) |
| Phosphor  | `@phosphor-icons/core@2.1.1`                | Regular、Fill | [MIT](licenses/Phosphor.txt)                              |

`previews/` 包含选择器实际使用的 Provider 标识。品牌标识的组件和来源说明见 `../logos/`。Devicon 选项依旧使用已保存的相对路径，由前端解析到当前 Devicon 资源。该 Provider 的已存值与上表的同源资源相互独立。

在仓库根目录运行 `pnpm generate:icons`，根据此目录重建目录索引和优化缓存。素材更新时核对依赖锁、许可、已保存名称和渲染效果，使用 `pnpm generate:icons --refresh` 明确更新本目录，并审查生成差异。正常构建从已审核的素材快照读取，只写缓存和目标应用的公开资源。

## Devicon

`devicon/` 保留 559 个现有自选名称的彩色原图。常规构建从锁定快照读取，保存后通过同源 `/icons/devicon/<name>-original.svg` 渲染。主版本为 2.18.0，已保存的 `framermotion` 保留 2.17.0 图形，SHA-256 记录在 Provider 清单。两版本的 [MIT 许可](licenses/Devicon.txt) 一致。

刷新时先下载 Provider 清单锁定的 tarball 和例外 SVG，交给 `node frontend/icons/scripts/import-devicon.mjs <archive> <framermotion.svg>` 核对内容指纹并验证 SVG。刷新命令写入新的快照目录，审查变更时核对全部已保存名称。
