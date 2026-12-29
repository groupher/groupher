# Backend Rules

后端协作约束。

## 通用原则

- 应用和测试使用 Ecto 构造查询，禁止手写 SQL 或在 fragment 中嵌入完整语句。测试只清理本轮创建的数据，涉及全局行为时按[后端测试隔离](../../.agents/skills/grstack/references/backend-test-isolation.md)选择验证方式。
- 函数定义与条件分支只有在完整表达式能写在一行时使用内联 `do:`，换行后使用 `do ... end`。

- 默认先讨论方案，除非明确收到“开始改”或等价指令，否则不要直接修改代码
- 修改时优先遵守项目现有目录结构、命名方式和封装习惯
- 如果发现规则与当前实现明显冲突，先指出冲突点，再讨论处理方式

## 当前状态

- 配置归属遵循模块边界：模块内部优先使用自己的 `Config` facade。
- 本模块需要其他模块的配置时，由本模块的 `Config` facade 转发或组合，业务实现不要直接依赖其他模块的 `Config`。
- 同一 domain 内部可以直接使用 owner Config；跨 domain 且带有本模块业务语义时，必须经过本模块 Config facade。
- 纯粹的数据契约引用可以直接使用上游 canonical Config，不为了形式增加无意义的 facade。
- facade 只能表达本模块的语义边界；例如 Gate 的 `ordinary_article_threads` 可以在 Gate Config 中排除 `:doc`，而不能把这个排除规则塞回 Article Config。

## 模块 directive 与 alias

- `alias GroupherServer.{Accounts, CMS}` 只分组根模块。子模块单独从所属根模块引入，跨 Context 调用仍须遵守公开接口边界。

- 模块 directive 按 `use`、`require`、`import`、`alias` 的语义块组织；生产模块的 directive 位于 `@moduledoc` 之后。
- `alias __MODULE__` 必须是 alias 列表中的第一项。
- 先 alias `GroupherServer` 的 Context 根模块，再通过缩短后的根模块 alias 子模块；例如先写 `alias GroupherServer.CMS`，再写 `alias CMS.Articles.Query`。
- 同一 parent 下的 sibling alias 使用 grouped alias；语义组内部不强制全局字母排序。
- `Model` 模块保留 canonical 名称；发生尾名冲突时，应重命名承担业务角色的一方，而不是给 Model 添加任意 `as:` 名称。
- Gate Context 的显式 alias 保留 `*Context` 后缀。ErrorCat alias 继续遵守下文的领域边界规则。
- GraphQL schema 通过 `Helper.GqlSchemaSuite` 使用 `M.*` middleware 和 `R.*` resolver namespace；不要为了缩短一次调用而拆散这两个语义 namespace。
- `scripts/check-elixir-module-style.mjs` 执行其中已覆盖的 directive 与 alias 检查；GraphQL schema 的 `M.*` middleware 和 `R.*` resolver namespace 约定需另行验证。Credo 的通用 `AliasUsage`、`AliasOrder` 和 `StrictModuleLayout` 不拥有本项目的 alias 规范。

## Const

- `GroupherServer.Const` 只封装项目使用的常量机制，不承载跨 Context 的业务枚举。
- 封闭业务词汇由实际 owner 的 `Const` 声明；业务实现依赖所属领域的 Const，不能把领域枚举提升到全局 Helper。
- 同一 Context 下存在明确子领域时，Const 继续遵守子领域所有权；例如 Gate、Communities、Docs、DocTree 分别拥有自己的授权、生命周期、Branch 和 Tree 词汇，不集中堆入 `CMS.Const`。
- 只有真正被多个子领域共同拥有的词汇才放在 Context 根 Const；创建空模块或纯转发 facade 不能改善边界。
- 消费方只是读取上游公开数据契约时可以直接引用 owner Const；只有组合出本模块自己的策略、子集或完整协议时，才建立本地 Const facade。
- Migration 保存创建当时冻结的 DDL 常量，不运行时调用业务 Const；通过测试保证 Ecto Enum、领域校验与数据库 CHECK 没有漂移。
- 数据库 schema prefix 等纯基础设施常量可以保留在共享 Helper，但其中不得混入审核状态、生命周期状态等业务语义。
- action、type、state 等分支的 Const 归属、模块 attribute 分组和 pattern matching 取舍，遵循 [Backend Const 与 Pattern Matching](./backend-const-and-pattern-matching.md)。

## 资源加载

- 同步 mutation 的 transport public ref/path 由入口通过 root `GroupherServer.FrontDesk` 解析一次；CMS 内部随后使用自己的 `CMS.FrontDesk` seam。Resolver 不得直接调用 Context internal FrontDesk，也不得把已加载的领域 struct 降级为 ID，再交给 CMS facade、Command 或 Persist 重复加载。Query/list/count/projection 的 foreign-key query 不受此限制。
- CMS mutation facade 和 Command 使用资源 struct 作为主要目标；Gate 在 aggregate lock 内执行的 canonical reload 必须保留，调用方随后只使用 Gate 返回的 canonical resource。
- Lifecycle 可以使用稳定 domain identity 加载并锁定自己拥有的状态行；DocTree、Trash replay 等特殊 identity 不做脱离上下文的机械 struct 化。Post-commit/Oban effect 使用稳定 identity 并在执行时重新加载当前 authority。
- 完整边界、例外、当前偏差和迁移清单见 [CMS 资源加载与 Canonical Reload 边界](../architecture/resource-loading-boundary.md)。

## ErrorCat

- ErrorCat catalog 函数是错误值构造器，返回 `%GroupherServer.ErrorCat.Error{}`；不在 catalog 内部包装 `{:error, ...}`。
- Domain / Context / 内部公共 API 的失败结果统一为 `{:error, %GroupherServer.ErrorCat.Error{}}`，不返回 `{:error, :atom_reason}`、裸 `%ErrorCat.Error{}` 或自定义 keyword 错误。
- `Repo.rollback/1`、Gate decision 等专用边界可以接收裸 ErrorCat 错误值；边界离开该调用后仍要恢复为标准 result tuple。
- GraphQL 只在 resolver / middleware 协议边界调用 `ErrorCat.gq_format/1`；领域层不返回 GraphQL keyword 格式。
- 错误 reason 优先在所属 context 的 ErrorCat catalog 声明，并分配唯一 code；业务代码只 alias 所属领域的 `ErrorCat`，不得直接 alias、匹配 `GroupherServer.ErrorCat.Error` 或调用全局 `custom/1`。
- 全局错误 struct 由 `GroupherServer.ErrorCat.Domain` 封装；需要模式匹配时使用领域 catalog 提供的 `ErrorCat.error_pattern(...)`。领域 `ErrorCat.custom/1` 只是在边界内转发 reserved custom 的过渡 wrapper，不得作为新领域的默认错误。
- 进行 ErrorCat 改造时，同步收紧 `Helper.T.domain_res/1` 等类型契约和相关测试，不保留 atom error 的隐性兼容面。

## 业务返回形状与分支

- 业务层函数和内部业务 helper 统一返回 `{:ok, value}` 或 `{:error, reason}`；不要用裸 `:ok`、`:error`、`nil`、`false` 或字符串表示正常业务结果。
- 只有协议、回调或框架明确要求其他返回形状时，才保留例外；离开该协议边界后必须恢复为标准 tagged tuple。
- 单个查询后的二分支优先使用 `case`；`with` 用于两个或更多有依赖关系的 tagged-tuple 步骤。

## 建议补充方向

- Context 的目标架构见
  [CMS Context Module Architecture](../architecture/cms-context-module-architecture.md)；可执行的模块结构、transaction owner 与副作用规则见
  [Backend Context Module Structure](./be-context-module-structure.md)
- 当前 CMS facade 的整改决策与执行顺序见
  [CMS Facade 与实现目录收口](../architecture/roadmap/cms-facade-directory.md)
- 状态与依赖传递方式
- 接口变更的兼容性要求
- 默认的测试与验证要求
