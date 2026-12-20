# Monitor V3 与 Bun dev 集成验收

状态：集成、构建/类型/合同/相关回归及9个原生场景通过，隔离环境已恢复停止；本地提交，不push。

Monitor已验收版本695d9120f，集成目标为本次fetch固定的origin/dev 7a67c7ab1，共同基线79f8b1ef。当前dude/monitor-v3，沿用已登记secondary，不切换分支或worktree，不push、不开PR、不部署。

## 合并与修复边界

- 两处文本冲突：MCP生产配置采用新的productionBindings导出/cf入口，同时保留Monitor摘要端点及独立健康验证issuer/JWKS；Dev Hub退出流程保留HTTP关闭期限与完整登记/Portless清理语义。
- cf开发bindings补齐Monitor端点、issuer/JWKS与环境下发开关。新增配置回归在未补齐的dev配置上失败，修复后通过。
- MCP生产配置测试从旧的打印JSON脚本入口改为实际调用新的导出；原测试2失败，修正后生产配置及健康协议专项19通过，最终完整MCP60通过。
- Bun测试环境默认日期解释与本地ps输出存在8小时时区差，hub-route夹具改用UTC进程身份读取。独立文件曾稳定失败，修正后通过；生产PID复用校验未放宽。最终Dev Hub249通过/4跳过/0失败。
- Monitor指南修正：单个Scheduler扫描返回source_unavailable，Oban Job汇总仍可成功结束。最早Call查询的小优化不扩大本轮范围。

## 工具链与验证

Bun1.5.0与scenarios/.bun-version一致，pnpm12.25.1。目标自己的_build/deps和workspace链接已核对；mix.lock未变。离线安装因新cf依赖元数据缺失失败，经用户明确同意联网后使用冻结锁文件补齐，未修改锁文件或放宽供应链校验。依赖安装耗时10分24秒。包附带skills未额外批准或加载。

已执行：MCP完整60/60及类型；Dev Hub完整249通过/4跳过及类型（194文件）；Dash/Community类型（2562/1741文件）及生产构建；GraphQL合同与79文件生成结果；Bun文档/架构门禁；cf实际Bun配置加载器；CI报告与GraphQL入口工具10项；MCP Miniflare OAuth、PKCE、refresh、撤销与工具调用。独立OAuth测试采用默认模拟端点，未连接真实Phoenix，资源已关闭。

后端专项211通过/2个既有performance排除，覆盖Monitor、MCP HTTP、权限范围及上游修改的feedback_rebuild断言。incoming dev没有修改backend/api/lib、config、mix.lock或迁移文件；695d9120f的3639全库结果属于合并前版本，不冒称本次全库重新执行。实际集成复验按改动交集选择，另以真实升级、构建和原生场景覆盖运行时。

## 当前数据库与范围澄清

用户明确要求本轮不做历史数据兼容。本轮没有新增兼容逻辑；之前重复执行了隔离测试库的旧备份升级/恢复演练，属于不必要的验收扩展，停止继续投入。相关已执行日志仅保留审计，不作为本轮交付条件或兼容承诺。当前test库已公开重建为当前890版本空库；后续只验证当前合同与原生场景，不再执行历史备份、恢复或兼容工作。

## 原生验收与运行环境

仅启动本checkout登记的secondary，主环境及其他环境不切换。验收前保存registry、env文件集合及字节SHA，结束后清理本轮run、浏览器与临时授权，恢复初始停止状态。9个Monitor原生场景在固定合并版本b78a6dabf上执行，9/9通过，159377毫秒；外部新run准备140104毫秒单列，不宣称默认240秒worker准备路径通过。共享配置和生产数据不改。

## 最终证据与交付

合并提交b78a6dabf0f7ffa6738bc43f8cb4f2ee744eb663，包含已验收Monitor与固定dev 7a67c7ab1；标准hooks全部通过。原生9/9在干净工作区上执行，结束时计划与源指纹一致。已实际查看MCP参数记录、平台Evidence、单来源网络abort/Retry及expired/stale运行状态四张截图，私有路径为integration-browser/screenshots。

本轮新run通过公开preview/apply清理样本、browsers-clean关闭浏览器、cleanup close封存4个测试用户、devhub down停止owned环境。23个端口无监听；registry字节、所有其他运行/环境登记及env文件集合/字节SHA均与启动前相同。[环境核对](integration-runtime.json)与[结构化验证](integration-validation.json)包含实测结果、原始日志SHA及已验源清单。

完整原生报告保留私有integration-scenarios-final/e2e/report.json；prepare.log、scenarios.log、cleanup.log及当前截图均在integration-browser目录。没有启动或切换共享primary环境。

差异检查：本轮源码与文档git diff --check通过。上游原样引入的3个pnpm vendor patch文件包含补丁语法要求的上下文空格/tab，直接整棵diff检查会告警；已逐一确认与合入dev字节完全相同，检查仅排除这3个patch文件，不修改补丁及锁文件hash，不扩大whitespace忽略规则。

不新增历史数据兼容；用户已明确本轮不需要此项，之前多做的隔离备份复验不作为交付条件，也不继续投入。生产容量、100/1000社区调度基准仍未执行；Vite既有chunk大小和混合动态导入告警保留，不提高阈值或冒称严格预算通过。

当前证据作为本地第2笔归档提交，最终Git状态和两笔完整SHA保留于提交后integration-final-git-status.json与交付回复。不push、不创建PR、不部署。
