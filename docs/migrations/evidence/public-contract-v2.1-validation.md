# Public Contract V2.1 验收记录

[实施计划](../public-contract-simplification.md) · [V2 审查快照](public-contract-v2-reviewed.json)

## B0 基线 8db53e73d

工作树 docs/mcp-capability-design。Dev Hub 与 Repo 均确认 127.0.0.1:5432 的 groupher_mcp_design_689bade57e8b718e_test 属于 689bade57e8b718e，934 项迁移，无待处理。pnpm contracts:report docs/migrations/evidence/public-contract-v2-reviewed.json 返回空差异。编译 Schema 多出实验根 mcpCommunityCapabilities，独立于 43 Query 和 16 Mutation。

按计划六个文件执行 GRAPHQL_CONTRACT_SQL_EVIDENCE=1 mix test --seed 0 --no-color。首轮缺 Bun 路径导致生成文档测试失败，补齐 PATH 后 73 通过，9.5 秒。匿名、本人、缺 Grant、混合根通过现有断言。下表为请求内 SQL，单位微秒。成功分析与监控读按中间件推导为两次 Scope 和两次裁决，无命令事务。

| 场景                      | 全局 | 社区 | 请求  | SQL 次数 | SQL 时间 |
| ------------------------- | ---- | ---- | ----- | -------- | -------- |
| :allowed                  | 2    | 2    | 7761  | 11       | 3818     |
| :revoked                  | 1    | 1    | 2659  | 6        | 1042     |
| :communities_identity     | 0    | 0    | 6034  | 4        | 2070     |
| McpAnalysisWebSummary     | 2    | 2    | 4956  | 10       | 1467     |
| McpAnalysisActiveVisitors | 2    | 2    | 14524 | 10       | 7070     |
| McpCommunityLogsSummary   | 2    | 2    | 18518 | 15       | 6541     |

### 根字段

逐根从编译 Schema 展开中间件，与审查快照按根比对。均有 public_contract。公共前缀 LoggerScope → AuthorizeApiField → Telemetry，Resolver 前及结果格式化后均有 CredentialFieldAudit，末尾重置 LoggerScope。L 为登录，P 为 Passport，F 为 FrontDesk。无 P 的动作来自 public_access。定位路径以实际参数为准。thread 来自 article.thread、comment.article.thread、thread 或固定业务类型。详细可达字段见同名快照条目 types，受限视图见 views。

| 根                                | 声明与顺序     | 定位                      | 现有 → 目标                                 | 视图 | 限制与承接                                                                                                                                                                                                                                                                                                                                                                                                                     | 测试 |
| --------------------------------- | -------------- | ------------------------- | ------------------------------------------- | ---- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---- |
| Query.sessionState                | 直接           | 本人                      | identity.read                               | 本人 | 无                                                                                                                                                                                                                                                                                                                                                                                                                             | 981  |
| Query.authorizedCommunities       | 直接           | 本人                      | identity.read                               | 本人 | 无                                                                                                                                                                                                                                                                                                                                                                                                                             | 981  |
| Query.articleStats                | 直接           | community                 | mcp.content.read → article.stats.read       | 公开 | 路径与分页 {"innerIds":{"item":{"localId":true},"max":20,"min":1},"thread":{"only":["post","blog","changelog","doc"]}}                                                                                                                                                                                                                                                                                                         | 1057 |
| Query.analysisWebSummary          | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisTrendsOverview      | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisActiveVisitors      | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 无                                                                                                                                                                                                                                                                                                                                                                                                                             | 1478 |
| Query.analysisTrendPages          | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisTrendSources        | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisTrendEnvironment    | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisTrendLocation       | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.analysisTrendTraffic        | L P Fcommunity | community                 | analysis.web.read                           | 监控 | 窗口 {"days":{"max":90,"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1478 |
| Query.docPublicTree               | Fcommunity     | community                 | mcp.content.read → doc.read                 | 公开 | 无                                                                                                                                                                                                                                                                                                                                                                                                                             | 1524 |
| Query.docCover                    | Fcommunity     | community                 | mcp.content.read → doc.read                 | 公开 | 路径与分页 {"view":{"only":["public"]}}                                                                                                                                                                                                                                                                                                                                                                                        | 1524 |
| Query.community                   | 直接           | slug                      | mcp.content.read → community.read           | 公开 | 路径与分页 {"incViews":{"only":[false]}}                                                                                                                                                                                                                                                                                                                                                                                       | 1057 |
| Query.communityTagGroups          | 直接           | community                 | mcp.content.read → community.read           | 公开 | 路径与分页 {"thread":{"only":["post","blog","changelog","doc"]}}                                                                                                                                                                                                                                                                                                                                                               | 1057 |
| Query.communityTagStats           | 直接           | community                 | mcp.content.read → community_tag.stats.read | 公开 | 路径与分页 {"slug":{"max":100,"min":1},"thread":{"only":["post","blog","changelog","doc"]}}                                                                                                                                                                                                                                                                                                                                    | 1057 |
| Query.commentBody                 | 直接           | comment.article.community | mcp.content.read → comment.read             | 公开 | 路径与分页 {"comment":{"article":{"innerId":{"localId":true},"thread":{"only":["post","blog","changelog","doc"]}},"innerId":{"localId":true}}}                                                                                                                                                                                                                                                                                 | 1201 |
| Query.commentPage                 | Farticle       | article.community         | mcp.content.read → comment.read             | 公开 | 路径与分页 {"article":{"innerId":{"localId":true},"thread":{"only":["post","blog","changelog","doc"]}},"filter":{"forbidden":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]}}                                        | 1201 |
| Query.commentReplyPage            | Fcomment       | comment.article.community | mcp.content.read → comment.read             | 公开 | 路径与分页 {"comment":{"article":{"innerId":{"localId":true},"thread":{"only":["post","blog","changelog","doc"]}},"innerId":{"localId":true}},"filter":{"forbidden":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]}} | 1201 |
| Query.ticketTimeline              | Fcommunity     | community                 | mcp.content.read → ticket.read              | 公开 | 窗口 {"filter":{"forbidden":true},"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]},"window":{"days":90,"start":"windowStart","stop":"windowEnd"}}                                                                                                                                                                                              | 1201 |
| Query.ticketDependenciesInternal  | L Fcommunity   | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"id":{"uuid":true}}                                                                                                                                                                                                                                                                                                                                                                                                | 1638 |
| Query.ticketBoardFeedback         | Fcommunity     | community                 | mcp.content.read → ticket.feedback.read     | 公开 | 无                                                                                                                                                                                                                                                                                                                                                                                                                             | 1201 |
| Query.ticketFeedbackSources       | Fcommunity     | community                 | mcp.content.read → ticket.feedback.read     | 公开 | 路径与分页 {"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]},"ticketNumber":{"min":1}}                                                                                                                                                                                                                                                         | 1201 |
| Query.ticketFeedbackSourceTickets | Fcommunity     | community                 | mcp.content.read → ticket.feedback.read     | 公开 | 路径与分页 {"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]},"source":{"sourceRef":{"max":128,"min":1}}}                                                                                                                                                                                                                                       | 1201 |
| Query.ticketKanban                | Fcommunity     | community                 | mcp.content.read → ticket.read              | 公开 | 路径与分页 {"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]}}                                                                                                                                                                                                                                                                                  | 1201 |
| Query.ticketKanbanInternal        | L Fcommunity   | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"filter":{"only":["type","status"]},"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]}}                                                                                                                                                                                                                                              | 1638 |
| Query.ticketPage                  | Fcommunity     | community                 | mcp.content.read → ticket.read              | 公开 | 路径与分页 {"filter":{"forbidden":true},"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]}}                                                                                                                                                                                                                                                      | 1201 |
| Query.ticketPageInternal          | L P Fcommunity | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"filter":{"only":["type","status"]},"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]}}                                                                                                                                                                                                                                              | 1638 |
| Query.ticket                      | Fcommunity     | community                 | mcp.content.read → ticket.read              | 公开 | 路径与分页 {"innerId":{"min":1}}                                                                                                                                                                                                                                                                                                                                                                                               | 1201 |
| Query.ticketInternal              | L Fcommunity   | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"id":{"uuid":true}}                                                                                                                                                                                                                                                                                                                                                                                                | 1638 |
| Query.postTicketLinksInternal     | L Fcommunity   | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"postId":{"uuid":true}}                                                                                                                                                                                                                                                                                                                                                                                            | 1638 |
| Query.ticketSearch                | L Fcommunity   | community                 | ticket.read_internal                        | 内部 | 路径与分页 {"pagi":{"offset":{"only":["size","page"],"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset"]},"query":{"max":120,"min":1,"nonblank":true}}                                                                                                                                                                                                                                      | 1638 |
| Query.postPage                    | 直接           | filter.community          | mcp.content.read → post.read                | 公开 | 路径与分页 {"filter":{"communityTag":{"max":100,"min":1},"only":["community","when","order","communityTag"],"required":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]},"thread":{"only":["post"]}}                   | 1057 |
| Query.changelogPage               | 直接           | filter.community          | mcp.content.read → changelog.read           | 公开 | 路径与分页 {"filter":{"communityTag":{"max":100,"min":1},"only":["community","when","order","communityTag"],"required":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]},"thread":{"only":["changelog"]}}              | 1057 |
| Query.blogPage                    | 直接           | filter.community          | mcp.content.read → blog.read                | 公开 | 路径与分页 {"filter":{"communityTag":{"max":100,"min":1},"only":["community","when","order","communityTag"],"required":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]},"thread":{"only":["blog"]}}                   | 1057 |
| Query.docPage                     | 直接           | filter.community          | mcp.content.read → doc.read                 | 公开 | 路径与分页 {"filter":{"communityTag":{"max":100,"min":1},"only":["community","when","order","communityTag"],"required":true},"pagi":{"cursor":{"after":{"max":2048},"configRevision":{"min":0},"first":{"max":20,"min":1,"required":true}},"offset":{"configRevision":{"min":0},"page":{"max":50,"min":1},"size":{"max":20,"min":1,"required":true}},"only":["offset","cursor"]},"thread":{"only":["doc"]}}                    | 1524 |
| Query.post                        | 直接           | article.community         | mcp.content.read → post.read                | 公开 | 路径与分页 {"article":{"innerId":{"localId":true},"thread":{"only":["post"]}}}                                                                                                                                                                                                                                                                                                                                                 | 1057 |
| Query.blog                        | 直接           | article.community         | mcp.content.read → blog.read                | 公开 | 路径与分页 {"article":{"innerId":{"localId":true},"thread":{"only":["blog"]}}}                                                                                                                                                                                                                                                                                                                                                 | 1057 |
| Query.changelog                   | 直接           | article.community         | mcp.content.read → changelog.read           | 公开 | 路径与分页 {"article":{"innerId":{"localId":true},"thread":{"only":["changelog"]}}}                                                                                                                                                                                                                                                                                                                                            | 1057 |
| Query.doc                         | 直接           | article.community         | mcp.content.read → doc.read                 | 公开 | 路径与分页 {"article":{"innerId":{"localId":true},"thread":{"only":["doc"]}}}                                                                                                                                                                                                                                                                                                                                                  | 1524 |
| Query.communityLogsSummary        | P Fcommunity   | community                 | logger.read                                 | 监控 | 窗口 {"window":{"days":30,"start":"from","stop":"until"}}                                                                                                                                                                                                                                                                                                                                                                      | 2254 |
| Query.communityMcpSummary         | P Fcommunity   | community                 | mcp.community.read                          | 监控 | 窗口 {"window":{"days":30,"start":"from","stop":"until"}}                                                                                                                                                                                                                                                                                                                                                                      | 2254 |
| Query.communityApiSummary         | P Fcommunity   | community                 | api.monitor.read                            | 监控 | 窗口 {"window":{"days":30,"start":"from","stop":"until"}}                                                                                                                                                                                                                                                                                                                                                                      | 2254 |
| Mutation.createTicketFromPost     | L P Fcommunity | community                 | ticket.create                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"digest":{"max":2000},"postId":{"uuid":true},"title":{"max":200}}                                                                                                                                                                                                                                                                                                                        | 1795 |
| Mutation.createWorkerTicket       | L P Fcommunity | community                 | ticket.create                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"digest":{"max":2000},"expectedWorkflowVersion":{"min":0},"parentId":{"uuid":true},"title":{"max":200}}                                                                                                                                                                                                                                  | 1795 |
| Mutation.transitionTicket         | L P Fcommunity | community                 | ticket.transition                           | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"id":{"uuid":true}}                                                                                                                                                                                                                                                                                  | 1795 |
| Mutation.moveTicket               | L P Fcommunity | community                 | ticket.transition                           | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"id":{"uuid":true},"rank":{"min":0}}                                                                                                                                                                                                                                                                 | 1795 |
| Mutation.setTicketDependency      | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"id":{"uuid":true},"predecessorId":{"uuid":true}}                                                                                                                                                                                                                                                    | 1795 |
| Mutation.updateTicket             | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"any":["priority","plannedStartAt","plannedEndAt"],"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"id":{"uuid":true},"plannedEndAt":{"nullable":true},"plannedStartAt":{"nullable":true},"priority":{"max":3,"min":0}}                                                                                                                              | 1795 |
| Mutation.ensureTicketDraft        | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedLifecycleVersion":{"min":0},"id":{"uuid":true}}                                                                                                                                                                                                                                                                                 | 1795 |
| Mutation.addTicketUpdate          | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"body":{"max":4000,"min":1,"nonblank":true},"commandId":{"uuid":true},"expectedLifecycleVersion":{"forbidden":true},"expectedWorkflowVersion":{"min":0},"id":{"uuid":true},"supersedesId":{"uuid":true},"visibility":{"only":["internal"]}}                                                                                                                                                                        | 1795 |
| Mutation.linkTicketSource         | L P Fcommunity | community                 | ticket.link_source                          | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"sourceId":{"forbidden":true},"sourcePath":{"commentNumber":{"min":1},"parentNumber":{"min":1},"required":true},"ticketId":{"uuid":true}}                                                                                                                                                            | 1795 |
| Mutation.unlinkTicketSource       | L P Fcommunity | community                 | ticket.link_source                          | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"sourceId":{"uuid":true},"ticketId":{"uuid":true}}                                                                                                                                                                                                                                                   | 1795 |
| Mutation.addTicketCaseMember      | L P Fcommunity | community                 | ticket.manage_case                          | 命令 | 命令与输入 {"caseId":{"uuid":true},"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"ticketId":{"uuid":true}}                                                                                                                                                                                                                                                     | 1795 |
| Mutation.removeTicketCaseMember   | L P Fcommunity | community                 | ticket.manage_case                          | 命令 | 命令与输入 {"caseId":{"uuid":true},"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"ticketId":{"uuid":true}}                                                                                                                                                                                                                                                     | 1795 |
| Mutation.addTicketCaseWorker      | L P Fcommunity | community                 | ticket.manage_case                          | 命令 | 命令与输入 {"caseId":{"uuid":true},"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"workerId":{"uuid":true}}                                                                                                                                                                                                                                                     | 1795 |
| Mutation.setTicketAssignees       | L P Fcommunity | community                 | ticket.assign                               | 命令 | 命令与输入 {"assigneeLogins":{"item":{"max":100,"min":1,"nonblank":true},"max":50},"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"ticketId":{"uuid":true}}                                                                                                                                                                                                     | 1795 |
| Mutation.setTicketTags            | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"tagIds":{"item":{"min":1},"max":50},"ticketId":{"uuid":true}}                                                                                                                                                                                                                                       | 1795 |
| Mutation.setTicketFacets          | L P Fcommunity | community                 | ticket.update                               | 命令 | 命令与输入 {"commandId":{"uuid":true},"community":{"max":128,"min":1,"nonblank":true},"expectedWorkflowVersion":{"min":0},"facets":{"item":{"key":{"max":100,"min":1,"nonblank":true},"value":{"max":200,"min":1,"nonblank":true}},"max":50},"ticketId":{"uuid":true}}                                                                                                                                                         | 1795 |

测试列为 credentials_test.exs 相关场景起始行，逐根正反例在 B2、B5、B6 补齐。54 项限制先保留，等价验证前不放宽。ticket 仅公开版本，ticketInternal 显式内部读取，updateTicket 保留动作限定视图，sessionState 绑定本人。验证混合根、片段、跳过字段、草稿与重放。

### 动作

社区授权由 Root、对应 Lord 或显式授权管理员持有，签发另查凭据管理资格，执行还需 Grant 和当前权限。全局与文章动作沿用各自范围。下表记录目录可分配性、依赖和正式根用途。identity.read 单独绑定本人。

| 动作                                 | 范围      | 分配 | 依赖                                                           | 正式根数 | 处理                       |
| ------------------------------------ | --------- | ---- | -------------------------------------------------------------- | -------- | -------------------------- |
| admin.apply                          | community | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| admin.invite                         | community | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| admin.permissions.update             | community | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| admin.remove                         | community | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| admin.request.decide                 | community | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| analysis.web.read                    | community | 是   | 无                                                             | 8        | 保留并按根签发             |
| api.monitor.platform.read            | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| api.monitor.read                     | community | 是   | 无                                                             | 1        | 保留并按根签发             |
| article.author.manage                | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.history.read                 | article   | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.history.restore              | article   | 是   | ["article.history.read","article.update","article.read_draft"] | 0        | 保留业务用途，排除正式签发 |
| article.insights.delegated_read      | article   | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.insights.participants.read   | article   | 是   | ["article.insights.delegated_read"]                            | 0        | 保留业务用途，排除正式签发 |
| article.insights.read                | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.mirror                       | community | 是   | {"doc":["doc.queue.write"]}                                    | 0        | 保留业务用途，排除正式签发 |
| article.move                         | community | 是   | ["article.unmirror"]                                           | 0        | 保留业务用途，排除正式签发 |
| article.permanent_delete             | article   | 否   | ["article.trash.read"]                                         | 0        | 保留业务用途，排除正式签发 |
| article.publish                      | article   | 是   | ["article.read_draft"]                                         | 0        | 保留业务用途，排除正式签发 |
| article.read_draft                   | article   | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.restore                      | article   | 否   | ["article.trash.read"]                                         | 0        | 保留业务用途，排除正式签发 |
| article.trash                        | article   | 否   | ["article.trash.read"]                                         | 0        | 保留业务用途，排除正式签发 |
| article.trash.read                   | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| article.unmirror                     | community | 是   | {"doc":["doc.queue.write"]}                                    | 0        | 保留业务用途，排除正式签发 |
| article.update                       | article   | 是   | ["article.read_draft"]                                         | 0        | 保留业务用途，排除正式签发 |
| asset.upload                         | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| audit.read                           | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.lock_comment                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.pin                             | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.sink                            | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.undo_lock_comment               | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.undo_pin                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| blog.undo_sink                       | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| category.create                      | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| category.delete                      | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| category.set                         | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| category.unset                       | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| category.update                      | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.lock_comment               | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.pin                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.sink                       | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.undo_lock_comment          | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.undo_pin                   | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| changelog.undo_sink                  | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| comment.delete                       | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| comment.pin                          | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| comment.undo_pin                     | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| comment.update                       | article   | 否   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.application.approve        | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.application.reject         | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.application.retry_creation | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.application.retry_setup    | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.application.review         | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.article.hide               | community | 是   | ["community.article.trash.read"]                               | 0        | 保留业务用途，排除正式签发 |
| community.article.restore            | community | 是   | ["community.article.trash.read"]                               | 0        | 保留业务用途，排除正式签发 |
| community.article.trash.read         | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.create                     | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.request_destroy            | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community.update                     | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.create                 | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.delete                 | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.reindex                | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.set                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.unset                  | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| community_tag.update                 | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| dashboard.rss.update                 | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| dashboard.theme.update               | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.history.read                     | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.import                           | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.lock_comment                     | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.permanent_delete                 | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.pin                              | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.queue.approve                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.queue.configure                  | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.queue.preview                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.queue.publish                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.queue.write                      | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.restore                          | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.sink                             | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.undo_lock_comment                | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.undo_pin                         | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| doc.undo_sink                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| logger.platform.read                 | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| logger.platform.user.read            | global    | 是   | ["logger.platform.read"]                                       | 0        | 保留业务用途，排除正式签发 |
| logger.read                          | community | 是   | 无                                                             | 1        | 保留并按根签发             |
| logger.user.read                     | community | 是   | ["logger.read"]                                                | 0        | 保留业务用途，排除正式签发 |
| mcp.community.read                   | community | 是   | 无                                                             | 1        | 保留并按根签发             |
| mcp.content.read                     | community | 是   | 无                                                             | 24       | 拆分并移除旧项             |
| mcp.insights.manage                  | global    | 是   | ["mcp.insights.read"]                                          | 0        | 保留业务用途，排除正式签发 |
| mcp.insights.read                    | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.lock_comment                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.pin                             | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.set_category                    | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.sink                            | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.undo_lock_comment               | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.undo_pin                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| post.undo_sink                       | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.configure                     | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.decide                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.platform.configure            | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.platform.decide               | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.platform.read                 | global    | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| review.read                          | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| thread.create                        | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| thread.set                           | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| thread.unset                         | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| ticket.assign                        | community | 是   | 无                                                             | 1        | 保留并按根签发             |
| ticket.create                        | community | 是   | 无                                                             | 2        | 保留并按根签发             |
| ticket.link_source                   | community | 是   | 无                                                             | 2        | 保留并按根签发             |
| ticket.manage_case                   | community | 是   | 无                                                             | 3        | 保留并按根签发             |
| ticket.manage_visibility             | community | 是   | 无                                                             | 0        | 保留业务用途，排除正式签发 |
| ticket.read_internal                 | community | 是   | 无                                                             | 6        | 保留并按根签发             |
| ticket.transition                    | community | 是   | 无                                                             | 2        | 保留并按根签发             |
| ticket.update                        | community | 是   | 无                                                             | 6        | 保留并按根签发             |

## B1 8db53e73d

| 场景                        | 全局 | 社区 | 请求微秒 | SQL 次数 | SQL 微秒 |
| --------------------------- | ---- | ---- | -------- | -------- | -------- |
| :allowed                    | 1    | 1    | 6039     | 9        | 3212     |
| {:overview, "/graphql"}     | 1    | 1    | 5892     | 12       | 3265     |
| {:overview, "/mcp/graphql"} | 1    | 1    | 4299     | 8        | 1485     |
| :revoked                    | 1    | 1    | 2965     | 7        | 1107     |
| :communities_identity       | 0    | 0    | 4255     | 4        | 1789     |
| McpAnalysisWebSummary       | 1    | 1    | 5131     | 8        | 1394     |
| McpAnalysisActiveVisitors   | 1    | 1    | 3721     | 8        | 1276     |
| McpCommunityLogsSummary     | 1    | 1    | 19564    | 13       | 7567     |

六个定向文件加守卫测试，固定 seed 0，75 通过，9.4 秒。新增 SQL 断言先复现两次读取。修复投影阶段片段表、测试 Schema 的编译依赖和根类型名称后，五个成功请求均只读一次各权限表。按中间件链确认一次 Scope 和一次 Passport 裁决。API 别名跨社区、非法参数、重复选集和跳过字段按响应键审计。未迁移的根仍由原守卫负责。

## B2 8db53e73d

| 场景                        | 全局 | 社区 | 请求微秒 | SQL 次数 | SQL 微秒 |
| --------------------------- | ---- | ---- | -------- | -------- | -------- |
| :allowed                    | 1    | 1    | 5867     | 8        | 2954     |
| {:overview, "/graphql"}     | 1    | 1    | 7283     | 12       | 4063     |
| {:overview, "/mcp/graphql"} | 1    | 1    | 4776     | 7        | 1731     |
| :revoked                    | 1    | 1    | 2775     | 6        | 1062     |
| :communities_identity       | 0    | 0    | 5212     | 4        | 2234     |
| McpAnalysisWebSummary       | 1    | 1    | 5338     | 7        | 1403     |
| McpAnalysisActiveVisitors   | 1    | 1    | 3910     | 7        | 1428     |
| McpCommunityLogsSummary     | 1    | 1    | 27263    | 12       | 10172    |

六个文件加 CredentialFieldAudit，77 通过，13.9 秒。29 条新增 Passport 记录核对后更新字段清单。对 57 个社区根逐一验证 Lord 持 Grant 允许、空 Grant 拒绝，两个本人根验证归属。moveTicket 在首次执行和重放前拒绝 plainText、字面量跳过、变量控制及具名片段。审查快照差异为空。真实多根与各命令完整 HTTP 覆盖待后续批次。

## B3a 8db53e73d

命令收据 UUID 验证复用 Receipt.Key。建单标题与摘要按 UTF-8 字节 200、2000，中文边界前、等于、超出与直接 Changeset 一致。内部进度更新只接受空生命周期版本，正文上限 4000 字节。SDK 注册回调复用已解析输入，直接调用仍需 safeParse。pnpm --filter @groupher/mcp-server test 65 项通过，build 通过。后端六组加审计与工单查询，85 项通过。保留其他原限制，等待切换前的等价核对。

## B4 8db53e73d

根标记换为 open。contracts:generate 连续执行两次，六份产物 SHA-256 一致，contracts:check 通过。对 Gate TS、Elixir、SDL、操作 JSON、浏览器工单文档和工具目录逐份改动后检查均退出 1，原字节已恢复。V2 审查快照保持原样。CI 复用根只读检查。

## B3b 8db53e73d

完成 19 根 41 参数的 ID → UUID 迁移。保留社区内编号、来源多类型 ID 及其他不透明标识。运行 contracts:generate、mix absinthe.schema.sdl schema.graphql 和 pnpm graphql:codegen。审查报告逐根核对，只有 UUID 参数、可达标量和原 UUID 限制变化。旧 ID 变量在类型校验阶段拒绝，非法 UUID 在输入解析阶段拒绝。后端 99 通过，13.5 秒，SDK 65 通过。

## B5 8db53e73d

| 场景                        | 全局 | 社区 | 请求微秒 | SQL 次数 | SQL 微秒 |
| --------------------------- | ---- | ---- | -------- | -------- | -------- |
| :allowed                    | 1    | 1    | 5239     | 8        | 2681     |
| {:overview, "/graphql"}     | 1    | 1    | 6990     | 12       | 3640     |
| {:overview, "/mcp/graphql"} | 1    | 1    | 4433     | 7        | 1528     |
| :revoked                    | 1    | 1    | 2350     | 6        | 867      |
| :communities_identity       | 0    | 0    | 5724     | 4        | 2250     |
| McpAnalysisWebSummary       | 1    | 1    | 4204     | 7        | 1291     |
| McpAnalysisActiveVisitors   | 1    | 1    | 3430     | 7        | 1083     |
| McpCommunityLogsSummary     | 1    | 1    | 25357    | 12       | 9156     |

B5 后端六组加审计、工单查询及服务身份，100 项通过，15.7 秒。API、MCP 同社区 post.read 与 comment.read 交叉拒绝，撤销一张后另一张仍可读。公开、内部、本人同请求，交换根顺序、共享片段和跳过禁选字段通过。已删除 M.Input 和逐根参数表。PublicInput 按编译参数类型与动作选择校验函数，SDK 提示共享业务常量。服务端直接调用校验函数，浏览器沿用业务校验。浏览器分页沿用 Pagi。article.stats.read 执行按实际 thread 校验对应读权限。标签统计单独授权，避免标签字典授权附带访问内容统计。反馈独立授权保护来源与反向关联。

## B6 8db53e73d

| 场景                        | 全局 | 社区 | 请求微秒 | SQL 次数 | SQL 微秒 |
| --------------------------- | ---- | ---- | -------- | -------- | -------- |
| :allowed                    | 1    | 1    | 4985     | 8        | 2644     |
| {:overview, "/graphql"}     | 1    | 1    | 9195     | 12       | 5531     |
| {:overview, "/mcp/graphql"} | 1    | 1    | 14973    | 7        | 6075     |
| :revoked                    | 1    | 1    | 2845     | 6        | 1157     |
| :communities_identity       | 0    | 0    | 5396     | 4        | 1890     |
| McpAnalysisWebSummary       | 1    | 1    | 4086     | 7        | 978      |
| McpAnalysisActiveVisitors   | 1    | 1    | 6584     | 7        | 2952     |
| McpCommunityLogsSummary     | 1    | 1    | 5859     | 12       | 3654     |

B6 真正 HTTP 入口的 16 个命令分别用 API 和手动 MCP 调用。无权请求无 Receipt，授权后两次返回一致且仅有一份 Receipt。多响应键、零有效根、条件跳过禁选字段在执行前被拒绝。合法同键片段与重放换选集按原命令结果返回。B5 与 B6 复验使用同一组九个定向文件和 GRAPHQL_CONTRACT_SQL_EVIDENCE=1，seed 0，105 项通过，18.4 秒。以上统计按请求区分字段授权与命令事务，耗时为单次采样。

[审查快照](public-contract-v2.1-reviewed.json) 与 V2 对照，59 个正式根均有变更，24 项原内容动作按资源重分配。19 个根共 41 个 UUID 参数承接旧 UUID 约束。B0 的 54 组限制中 51 组仍有 SDK 提示，3 组仅有 UUID，现由标量承接。逐根移除旧 UUID 提示后，其余限制和 V2 逐项相等。PublicInput 使用同一校验函数和常量导出提示，服务端检查窗口、嵌套过滤、选集、命令参数、来源、分页、内部更新等边界。UUID 与本地编号分开。SDK 预检仅帮助调用者。

原分批撤销演练仅使用测试夹具。确认开放前均为内部测试凭据后，移除分批迁移任务和专用测试。以下历史测试数量保留原始记录。

## B7 8db53e73d

隔离库重建后验证 43 个正式查询，使用工具目录默认选集逐项调用 API 和手动 MCP。数据相同，滚动分析窗口比较天数和长度，允许缺少分析实时数据。另以四个已有业务根临时复制完整业务声明，各自仅增加 open。analysisActiveVisitorsProbe、ticketInternalProbe、commentBodyProbe、moveTicketProbe 覆盖公开、内部、嵌套定位和现有命令。生成后工具发现、输入校验、默认和自选字段构建均通过。HTTP 测试覆盖 46 个查询及 17 个写根，两项通过，6.1 秒。恢复原始声明和测试后重新生成，核对原始字节及只读检查。

真实浏览器在本树 Dev Hub 的 /home 下，Playwright 系统 Chrome，使用 Portless CA。monitor.credential-options、monitor.credential-lifecycle 两项通过，28.4 秒。monitor.overview、monitor.api-record、monitor.permissions、monitor.mcp-record 四项通过，47.1 秒。初次失败包含本地证书链、启动未就绪、执行期间工作树变化，最终静止工作树复验通过。临时 Hub 已停止。

SDK 13 文件 65 项、build、OAuth Worker/KV 同意、PKCE、刷新和撤销、Codex CLI 与官方 JS SDK 六项工具通过。Workspace 类型检查 2566 文件通过。前端 core 333 文件 1531 项通过。GraphQL 复杂度 API、MCP 和普通入口零失败，普通入口 10 个预期拒绝。

最终合同只读报告差异为 []，七份恢复文件逐字节一致。Gate 生成脚本只在内容变化时写入。新增模块为 PublicInput（按编译类型校验外部受限参数并生成 SDK 提示）、permissionLabel（管理与凭据页面共用翻译）及浏览器生命周期夹具。PublicAdmission 承接响应键与投影，M.Passport 负责授权，业务查询仍在 Resolver 和 CMS。已删除 AuthorizeApiField、旧开放标记、渠道权限名单及手写工具注册。每个新根只增一行 open。手写工具、独立 Zod、独立权限框架和 Resolver 按渠道分支均为零。

后端全量首轮 seed 946691 在独立重建库启动。监控检测器仍写死两组操作，直接比较编译 Schema 得到 59 个 API 根但仅有一个已登记根。已将 ApiRules 改为读取生成元数据，分组上限随目录派生，含 mixed 共 60 组。无数据库编译对照已通过，需在干净库复验。

首轮 mix test --exclude skip_ci --max-cases 8 --no-color 耗时 537.5 秒，4350/4353 通过，3 失败，148 跳过，136 排除。定向复验在新建库重现 OAuth 夹具缺 community.read 和实验测试使用 profile 两处差异。按社区补齐独立授权，保留另一社区拒绝。实验测试改用编译 Schema 中真实实验声明，仍拒绝写入和关闭开关后的调用。API 检测器与 MCP 调用元数据改从 priv/monitor_operations.generated.json 读取，导出和只读检查同源，适配 Docker 仅读取后端目录的构建。修复后五个相关文件定向 12 通过，4 排除，3.7 秒。OAuth Worker 与真实 Phoenix 流程均通过。

最终定向 13 个文件，seed 0，119 通过，18.0 秒。监控导出与全部 59 项正式操作逐项比对，采集字段一致。根合同 22 个动作，其中 16 个读取动作含本人身份，6 个命令动作。

最终全量在本树独立库 groupher_mcp_design_689bade57e8b718e_test 重新执行 drop、create、migrate 后运行 mix test --seed 946691 --exclude skip_ci --max-cases 8 --no-color。510.2 秒，4353 通过，0 失败，148 跳过，136 排除，总计 4637。排除标签为 skip_ci、later、performance、search_cutover。未运行全部浏览器场景、线上流量、生产切换和真实凭据清理。当前结果限本地隔离验收。合同、文档、数据库列名、差异检查及场景选择通过。

工作树 docs/mcp-capability-design，基线 8db53e73d。初始文档及规则归档于本机临时目录 /var/folders/fy/7mkqxmwj7kx_y_rm8l291l5m0000gn/T/pc21-optr25a4/initial.tar，初始已跟踪差异为同目录 initial.patch。完整测试日志为 full7.log、full8.log、focusedpass.log 和 finaltarget.log。未提交、未推送、未部署。
