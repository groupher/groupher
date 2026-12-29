# 第二轮 P1-02：MCP 存量证据成员资格

以 `324725cbe` 为修复基线。`79f8b1efa` Observer 实现的原始 Finding 和 recurrence_snapshot 均只保存 `[group.sample]`，因此 occurrences=20 并不代表该引用集合有20个成员。

## 当前统一合同

原始 `evidence_metadata.evidence_completeness` 与复发 `recurrence_snapshot.evidence_completeness` 明确为 complete/incomplete。完整要求引用全部为合法UUID，去重数量与快照occurrences一致。当前新检测与复发显式写入complete；人工重开把复发标记与成员一同提升到主证据。

新增 `20261219000100_monitor_mcp_evidence_completeness.exs` 对现存MCP原始、复发、DetectorState current/baseline里的嵌套快照一次性标注资格。保留原始数量、引用、人工处置、版本与active，不通过实时MCP调用重建历史成员。迁移不能逆向恢复旧资格合同，回退使用已经验证的基线备份。Logs outstanding 在独立相邻新迁移处理。

GraphQL `evidenceComplete` 与 `evidenceExpired` 独立：前者表示成员集资格，后者保留真实留存语义。community共享Drawer及平台MCP Insights都在未过期但不完整时明确显示历史样例提示。history是同时间段记录查询，不承诺检测证据完整性。运行时不判断旧版本，不回查原始调用补齐历史集合；迁移后读统一字段。

## 先红后绿证据

- `mcp_evidence_upgrade_test.exs` 使用真实Ecto Runner执行既有0002.down→Observer中构造open/resolved/ignored样例→0002.up→新migration.up，随后实际查询原始与复发Evidence，并核对人工状态、active、版本、数量及两套state快照。
- 早期Runner未显式Repo.transaction、Call时间精度和缺省环境夹具错误不作为业务红；最终 `.playwright/monitor-v3/r2-mcp-true-upgrade-red.log` 明确失败于20occ/1ref的完整性标记nil而应incomplete。
- 既有真实人工重开回归新增Evidence完整性断言；`.playwright/monitor-v3/r2-mcp-reopen-red.log` 明确检出重开后complete丢失。
- community/shared组件先红1fail/9pass，平台组件先红1fail/17pass；修复后两端28/28通过，日志 `r2-mcp-completeness-fe-final.log`。

最终后端、真实原始dump升级、SDL/codegen及类型检查均已完成；统一结果见[第二轮验收](review-r2-fixes.md)。

已实际完成：后端升级+MCP Findings+review专项18/18通过，2.5秒（`r2-mcp-complete-green.log`）；SDL导出、GraphQL codegen、Core及Dash类型检查全部exit 0（`r2-sdl.log`、`r2-codegen.log`、`r2-types-core.log`、`r2-types-dash.log`）。随后把升级夹具人工版本改为0/3/7，active分别true/false/true；新版夹具已进入最终162项专项及3597项完整回归并通过，区别于先前v0专项。

补充最终复验目标：迁移的schemaless refs查询显式使用 `type(..., {:array, Ecto.UUID})`，以canonical UUID字符串执行完整性验证；JSON refs用UUID dump验证，避免任意16字节字符串被cast误认。升级测试新增实际6条调用/6refs/6occ完整正例，同时核对原始、复发与两套state快照，防止只测不完整负例而漏掉全部误标不完整。此补强已在最终162项专项及3597项完整回归中通过。原始备份实际869→887→889升级后，两条存量MCP Finding的Evidence读回通过；真实浏览器同批9/9通过，旧12 calls问题保留历史样例不完整提示，root亲检截图。
