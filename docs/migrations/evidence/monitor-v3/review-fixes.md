# Monitor V3 交付后 Review 修复

后续核验：第二轮发现跨留存、迟到调度及旧数据升级仍有缺口。本文件保留第一轮历史证据，当前结论与补充验收见[第二轮5项修复](review-r2-fixes.md)。

状态：11项修复、本地专项、浏览器与新鲜全库回归均通过。分批提交与最终Git状态见末节。基线 `8d4894542a9ddf8c660426abd06e1ebd0e557604`，worktree及分支沿用原交付。用户授权逐项先红后绿、综合回归、更新证据及分批本地提交；不push。

Review 来源：`codex://threads/01a28821-0618-7923-b601-5cbd9a5c1a36` 最新全面 Code Review。

| 项目  | 修复与先红后绿证据                                                                                                                                      |
| ----- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1-01 | 真实Logs Job重启后具体失败可检测、逐项权威恢复；MCP拆分15分钟计算窗与前窗覆盖。见[健康回归](review-health.md)。                                         |
| P1-02 | 两社区/平台不同检测时间及未检测null，真实GraphQL嵌套字段按父scope读取。见[范围合同](review-contracts.md)。                                              |
| P1-03 | 两连接第二层Finding锁等待及写入后跨deadline，原实现均错误applied；最终条件更新拒绝并回滚Finding、ledger和成功窗口。见本节及LifecyclePersistenceV3Test。 |
| P1-04 | 历史A未恢复与新B恢复不再相互覆盖；另修同类Command引用丢失，缺失/过留存证据保持未知。见[健康回归](review-health.md)。                                    |
| P1-05 | 真实两连接迟提交先复现新tool缺分母，改为同一SQL获得分子分母。见[MCP回归](review-mcp.md)。                                                               |
| P1-06 | 旧Evidence迟提交从6变7已复现；检测/复发固定成员，修订绑定token及列表版本，列表/详情/摘要一致且不泄漏私有字段。见[MCP回归](review-mcp.md)。              |
| P2-01 | 平台与社区普通读者按login均拒绝；附加用户检索授权后允许，跨社区仍拒绝。见[MCP回归](review-mcp.md)。                                                     |
| P2-02 | 未来故障不污染过去，多次故障不互相覆盖；历史截断保持未知，公开枚举/SDL/类型/双语提示完整。见[健康回归](review-health.md)及公开合同补齐。                |
| P2-03 | 成功结果过期独立于running/failed/expired执行状态，保留真实成功时间和已完成窗口。见[健康回归](review-health.md)。                                        |
| P2-04 | computed_at前移十分钟不改旧证据detected_at，JSON持久化及窗口修订保留绑定时间。见[范围合同](review-contracts.md)。                                       |
| P2-05 | expired/valid/stale三例先红后绿，组件4/4与真实GraphQL/UI场景均通过。见[浏览器证据](review-browser.md)。                                                 |

红日志：任务私有 `.playwright/monitor-v3/review-deadline-red.log`（8/10通过）、`review-all-red.log`（16/26通过）。专项、浏览器与新鲜全库均已完成；不以历史3560项/8场景代替本次验证。

## 发布期限

第一次校验保护进入发布时的身份和窗口。最终成功推进使用同事务内条件更新，并以PostgreSQL `clock_timestamp()`核对真实期限，避免锁等待、快照计算或写入后继续使用旧时间；更新不到行即回滚全部Finding、窗口及ledger写入，独立记录Attempt expired。数据库时钟只用于该原子期限比较，普通业务时间仍使用UTC。

## 冻结后的整合验证

- `review-monitor-final.log`：139/139通过，76.2秒，包含整个Monitor目录、GraphQL范围回归及2个performance用例；先前135/136的唯一失败为精确SQL预算仍按旧的两次参数读取计数，实测保留复发由3次降为2次后更新精确断言。
- 前端Monitor组件与工具：8文件26/26，4.68秒（`review-frontend-integrated.log`）；其中expired/valid/stale专项4/4。Dash TypeScript已通过。
- `mix compile --warnings-as-errors`、业务返回形状增量扫描（3处）、完整Resolver目录边界通过；文档检查单测11/11及文档覆盖通过。
- 100k固定夹具：Stats 4 SQL/659.553ms，两个桶5 SQL/724.492ms；三次发布1.486/9.872/21.877秒。Finding存储14,046,576字节，baseline15,785,624字节，50条Evidence响应49,815字节。与前轮相同夹具，但本轮同时准备托管浏览器环境，不启用严格性能预算或宣称生产P95。Stats如实返回coverage_started_late，原始数据数量与受控Detector验证不冒称完整生产采集覆盖。

当前源文件清单及SHA256保存在`.playwright/monitor-v3/review-candidate-source.json`；基线与含新增文件补丁为`review-candidate.patch`。真实浏览器与新鲜全库结果见后文。

## 公开合同补齐

最终检查增加真正的Absinthe枚举序列化回归，发现 `health_history_truncated` 内部原因尚未注册到公开ApiMetricReason；旧实现明确KeyError，不能用域测试通过代替公开合同。修复Schema、实际导出SDL、重新生成GraphQL类型，并补齐双语原因映射。`review-wire-reason-red.log`为7/8通过（唯一目标失败），`review-wire-reason-green.log`最终8/8通过，同时新增社区A用户检索权限与跨社区拒绝矩阵通过。Core/Dash TypeScript、GraphQL合同及79源文件生成检查通过；生成文件沿用仓库忽略策略，提交SDL及生成源。

## 真实浏览器与恢复

原8项有效规范批为 `.playwright/monitor-v3/review-scenarios-stable/e2e/report.json`，该报告含8项成功和新增第9项取证失败，不能把整批status1说成9/9。新增状态用例最终在 `review-runtime-status-verified/e2e/report.json` 单独1/1通过，用例33.5秒、总56.4秒。失败项修复取证并重跑，已过8项未无故重复；源代码改变仅限新增case和它的独立展示夹具。细节见[浏览器记录](review-browser.md)。

[真实截图](../../../../.playwright/monitor-v3/review-runtime-status.png)由Agent与主代理亲检：Logs显示执行完成但结果过期，API显示执行期限过期且旧结果过期；白名单GraphQL结果与页面一致。夹具仅写本run专属社区，以独立高版本隔离真实Cron，未暂停生产调度或修改业务期限。

本地使用项目既有系统Chrome选项。独立新run通过公开CLI真实创建身份、授权、邀请、接受、社区及样本；外部准备成功路径含首次失败为354.081秒，诊断墙钟476.107秒。默认240秒自动准备路径未验收通过，不把外部准备移出计时后冒充其预算达标。缺浏览器安装、冷次alias、CSRF取证错误、Cron竞争与计划指纹漂移均保留历史；没有提高预算、放宽CSRF或增加本地URL绕过。

[恢复JSON](review-runtime-restoration.json)：secondary恢复初始stopped、registry无run、23分配端口无监听；两run各关闭4个测试用户，成功run已cleanup、owned browser清理；primary状态/URL与全部env字节SHA前后相同。首次testDB drop因登记环境尚未stopped被公开CLI安全拒绝，未执行DROP；恢复后按公开入口重建本任务test库，再开始完整回归，未绕过保护。

## 风险与边界

本轮不增加DDL，不重写历史迁移，不新增旧接口/旧数据兼容路径。MCP计算窗为固定15分钟、授权基线再向前15分钟，记录留存仍30天；只有来源健康、正常调度且样本充分时覆盖暖机加调度等待约最多30/45分钟，最低样本和比例阈值未放宽。此为受控本地规则，不冒充生产参数校准。

采集故障历史每范围最多256个不同秒，超出可证明历史保持不可用。Logs具体事实的判断不代表整段采集覆盖完整，空扫描不能声明零异常。成功结果新鲜度只在读取时呈现，不篡改持久化成功时间或自动恢复问题。快照新增成员绑定会使旧游标/token失效，沿用现有重新读取和重试行为。

MCP固定成员增加引用数组读取/存储成本；100k API快照仍有约14MB Finding、15.8MB baseline和21.9秒发布成本，生产拓扑、容量及流量校准仍未验证。本轮未部署、push、创建PR或合并。

## 新鲜完整后端回归

公开drop/create并完整迁移后，最终完整回归 **3583通过、0失败、45 skipped、56 excluded**；ExUnit 633.0秒（44.1秒async、588.8秒sync），进程墙钟642.650秒。pool5、max_cases4、ERL_FLAGS +S4:4，原有skip/exclude和timeout均未放宽。日志为`.playwright/monitor-v3/review-full-backend.log`，结构化结果`review-full-backend-result.json`。两个performance用例已在139项专项显式运行，不与完整默认排除重复计算。

全量后仅按项目静态规则整理3个生产文件的完整do/end写法及1个测试的alias层次。`review-style-equivalence.json`逐文件证明去除源码位置元数据后的Elixir AST完全相同；没有业务逻辑变化。随后compile --warnings-as-errors、定向16/16、mix lint.style全部通过（module style通过、wrapped inline do为0）；mix lint.context此前通过。全量原始源码清单保留为`review-candidate-source.json`，最终语法整理后清单为`review-final-source.json`，不覆盖原全量版本证明。未为语法等价整理重复昂贵完整套件。

本轮23个新增测试进入完整回归；没有新增skip、删除业务断言或提高timeout。MCP精确SQL预算按单语句化后的实测减少量更新，保留精确次数断言。全量仍有既有测试文件warning；生产编译 `--warnings-as-errors` 通过。

## 本地提交与最终状态

Worktree：`/Users/xieyiming/.codex/worktrees/monitor-v3/groupher`；分支`dude/monitor-v3`；本轮基线`8d4894542a9ddf8c660426abd06e1ebd0e557604`。

| SHA       | 功能边界                                                    |
| --------- | ----------------------------------------------------------- |
| e8931d177 | feat(be): qualify Monitor health and stale run results      |
| 6e3f5cd6d | feat(be): reject Monitor publication past attempt deadlines |
| 5380cbaf0 | feat(be): enforce scoped MCP reads and stable evidence      |
| 9934d5d71 | feat(be): preserve API evidence detection timestamps        |
| b585a397d | chore(fe): cover Monitor expiry in managed acceptance       |
| 文档归档  | 第六笔chore(be)提交的实际SHA见最终回复及提交后实测JSON      |

所有批次检查实际staged diff、name-only、stat和check，使用标准本地hooks。仅本地提交，不push、不创建PR、不合并或部署；保留worktree、独立dev/test及私有日志/截图。

最终HEAD、本轮全部6笔与原实施16笔的完整清单、空git status在全部提交后写入`.playwright/monitor-v3/review-final-git-status.json`；没有空工作区不会交付。结构化结果见[验证摘要](review-validation-results.json)与[语法等价证明](review-style-equivalence.json)。
