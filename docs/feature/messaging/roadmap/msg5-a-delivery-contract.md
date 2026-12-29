# MSG5.a：供应商故障与未知受理合同

> MEH-10 隔离实现。覆盖 MSG5.2 故障分类、MSG5.1 / MSG5.3 重排与冻结、MSG5.4 / MSG5.7 逐项复核与披露、MSG5.5 冻结与恢复，以及 MSG5.6 日历与复扫反例；MSG5.a 整体验收仍未完成。

见 [DeliveryMan 目标合同](inbox-and-delivery.md)、[MSG5](../../../migrations/messaging.md#msg5-deliveryman-与渠道) 和 [REL-04/05](../../../migrations/business-scenarios.md#联合故障与恢复反例)。

## 隔离实现

[DeliveryAttempt](../../../../backend/api/lib/groupher_server/messaging/delivery_attempt.ex) 从冻结后的 `unknown` 开始，只允许在串行化边界领取一次首次调用。调用方须核对全包归属、原执行者、原请求、当前渠道和连续资格，并证明首次执行窗口仍有效。领取必须先提交。429 保留脱敏的 Retry-After 秒数；永久拒绝、凭据过期、断连与未分类故障分别记录。以上结果及查无记录均不解除冻结。仅按原尝试唯一关联的受理证据可确认整包；确证从未受理且原键永久封闭才释放。已确认状态不因迟到失败重开。

当前没有可信的供应商幂等、有效期及在途请求覆盖证明，原键重试一律关闭。429 不触发自动重试，Retry-After 也不构成发送授权。受理结果不代表送达。未分类故障不保存原始错误；生产适配器还须规范化供应商引用，并限制其长度和内容。

首次调用的证明须匹配渠道、供应商账户、请求键和代次。首批只接受 Email，整包项目须为不重复的正整数 ID，所有引用须为非空不透明标识。回档或本地确认丢失后，即使记录没有首次领取标记，仍可应用独立核实且与原尝试匹配的受理或封键证明。无记录不授权接管或释放，未经规范化的回执不确认。确认后只保存受理状态；原始回执不进入尝试状态，后续查询仍按原尝试身份关联。

[测试](../../../../backend/api/test/groupher_server/messaging/delivery_attempt_test.exs) 将应用尝试与供应商账本放在独立 Agent 中，单独计数调用及受理。供应商不替应用去重。测试覆盖受理后断连、本地确认丢失、并发首次领取、人工竞争、独立请求继续、跨身份拒绝、封键释放与迟到失败。串行化和资格证据是测试边界，尚未证明真实持久化及授权并发。

从仓库根目录运行，无需启动应用、访问数据库或调用网络：

```sh
elixir -r backend/api/lib/groupher_server/messaging/delivery_attempt.ex \
  -e 'ExUnit.start()' \
  -r backend/api/test/groupher_server/messaging/delivery_attempt_test.exs
```

## 排期与组包

[DeliverySchedule](../../../../backend/api/lib/groupher_server/messaging/delivery_schedule.ex) 以已分配的稳定 Delivery ID 为键。调用方传入已核验的有效依据、单调递增的修订、当前地址版本和 UTC 到期秒数。即时优先于每日，每日优先于每周；同一项目重排只更新原记录并作废旧领取。空依据取消排期。全局关闭不改动已有排期，但阻止领取、冻结及首次调用。

领取归逐项目所有。冻结提交时重新核对整组当前修订、领取者、目标、披露类型和到期窗口；即时只能单项。提交结果一次性写入原归属与不可变 `DeliveryAttempt`。任一项目失权、缺证或地址版本变化时，冻结请求不能首次调用，也不能修改、拆包或换键。未知结果始终留在原尝试，独立项目可继续。此切片允许对账，但尚不实现释放后的重排。

[排期测试](../../../../backend/api/test/groupher_server/messaging/delivery_schedule_test.exs) 在隔离状态中交错执行旧领取、迟到依据、关闭渠道、冻结、换址和未知结果。从仓库根目录运行：

```sh
elixir -r backend/api/lib/groupher_server/messaging/delivery_attempt.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_message.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_window.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_schedule.ex \
  -e 'ExUnit.start()' \
  -r backend/api/test/groupher_server/messaging/delivery_schedule_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_disclosure_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_freeze_race_test.exs
```

## 冻结前复核与披露

`DeliverySchedule.freeze_checked/5` 从当前领取逐项核对修订及理由。已核实的理由按提及、直接互动、订阅顺序只选一个；缺证或过期理由不参与文案。没有合法理由时，明确失效项退出排期，未决项留待补扫取得新证据；两者均不进入冻结包。没有有效项目时只提交分流结果，不创建 Attempt，也不占用外部请求键。

[DeliveryMessage](../../../../backend/api/lib/groupher_server/messaging/delivery_message.ex) 将模板化文案与原请求键一同冻结；项目和理由归属留在本地。私有包的外发表示只有固定主题、通用正文、固定重新授权入口及不透明请求键，标题、预览、身份、原链接和供应商附加参数均不进入表示。路由留在独立的地址复核边界，未加入真实地址。键由调用方独立生成，隔离实现只校验 128 位十六进制表示，不能证明其熵或来源。`/inbox` 是夹具路径，真实入口的重新授权尚未验收。

[披露测试](../../../../backend/api/test/groupher_server/messaging/delivery_disclosure_test.exs) 覆盖同窗混合资格、未决项独立补扫、已结项目不重开、多理由回落、关闭重开后 A/B/C 与仅 C，以及私有敏感字段不出现在冻结表示。

## 冻结与恢复竞争

`freeze_checked/5` 将逐项连续性修订与不可变尝试一同冻结。首次调用重新比较原尝试身份、执行者、候选请求引用、原整包归属、路由版本及连续性修订，并核验当前资格与调用窗口。连续性修订由权威调用方提供；退订、撤权或披露失效时必须推进，恢复后也不得回退。请求引用必须绑定实际不可变请求，不能在校验时拿冻结值替换执行者的候选值。全局关闭只限制当前调用。

[竞争测试](../../../../backend/api/test/groupher_server/messaging/delivery_freeze_race_test.exs) 暂停执行者并改变权威证据，在同一串行边界执行重新核验与夹具调用；独立供应商账本用于模拟本地确认丢失。查无记录、超出首次执行窗口、人工核对或迟到的失败都不释放未知包。该夹具未证明真实网络在途请求的约束，也不提供原键重试；正式接入须核实数据库提交和实际调用之间的协调，不能缓存一次许可供恢复后使用。

## 时区、静默与停机复扫

[DeliveryWindow](../../../../backend/api/lib/groupher_server/messaging/delivery_window.ex) 以 UTC 秒接受业务发生与复扫时刻。按显式 IANA 时区、发送墙钟时间和 ISO 周起始日生成相邻半开 UTC 窗口，跳时取第一个有效时刻，回拨取第一次。已结窗口的终点用于定位下一可用窗口，迟到事实不重开已结窗口。时区或频率变化须重算同一 Delivery 并推进排期修订。不同窗口即使因停机或静默延到同一秒也不能组入同一个包。

领取和首次调用前，以当前时刻和到期点中的较晚者复核静默与有效期。跨午夜静默结束时仅恢复仍有效的项目；已经冻结的尝试继续按原身份对账，不因复扫进入新窗口。[日历测试](../../../../backend/api/test/groupher_server/messaging/delivery_window_test.exs) 使用仓库现有 Bun/ICU 的 IANA 转换数据，通过夹具注入 `Calendar.TimeZoneDatabase`，无需宿主本地时钟或默认时区。用上面的排期测试命令追加 `-r backend/api/test/groupher_server/messaging/delivery_window_test.exs`；命令需能在 `PATH` 找到 `bun`。

## 影响范围与共享 Doc

[影响范围测试](../../../../backend/api/test/groupher_server/messaging/delivery_impact_test.exs) 各跑 10、50、100 项。重复、缺失和混入独立目标的项目不能冻结。冻结前撤权分别留下 9、49、99 项；冻结后单项撤权仍保留原 10、50、100 项，不拆发。模拟供应商只接收不透明键且不代为去重，用独立账本核对零调用、原包最多一次受理及独立项目继续。原包未知时，独立包的受理不会改变原归属，只有匹配原键的受理才结清原项目。

共享 Doc 使用 [Attribution](../../../../backend/api/lib/groupher_server/messaging/attribution.ex) 的直接提及身份和邮件资格裁决生成候选，检查 X、Y、明确共享三种范围，覆盖到达顺序与重放。

| 原触发范围 | 合法受理项目 | 每日汇总包 | 即时包 |
| ---------- | -----------: | ---------: | -----: |
| X          |            2 |          1 |      2 |
| Y          |            2 |          1 |      2 |
| 明确共享   |            3 |          1 |      3 |

从仓库根目录运行六个纯模型测试文件，无需 Mix 或数据库：

```sh
elixir -r backend/api/lib/groupher_server/messaging/attribution.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_attempt.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_message.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_window.ex \
  -r backend/api/lib/groupher_server/messaging/delivery_schedule.ex \
  -e 'ExUnit.start()' \
  -r backend/api/test/groupher_server/messaging/delivery_attempt_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_schedule_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_disclosure_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_freeze_race_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_window_test.exs \
  -r backend/api/test/groupher_server/messaging/delivery_impact_test.exs
```

后端 CI 测试分片在 `mix test` 前安装 `scenarios/.bun-version` 锁定的 Bun，时区夹具缺少 Bun 或转换失败会直接失败。

## 隔离持久化

持久化测试需要 Ecto 和已登记的独立测试库。在 `backend/api` 执行以下命令。先将库名替换为从独立工作树登记记录核实的精确名称。断言失败时立即停止。

```sh
set -euo pipefail
export MIX_ENV=test
mix run --no-start -e '
  true = Mix.env() == :test
  config = GroupherServer.Repo.config()
  {"127.0.0.1", 5432, "替换为已核实的独立测试库名"} =
    {config[:hostname], config[:port], config[:database]}
'
mix test test/groupher_server/messaging/delivery_store_test.exs
```

[DeliveryStore](../../../../backend/api/lib/groupher_server/messaging/delivery_store.ex) 使用 [12400 迁移](../../../../backend/api/priv/repo/migrations/20261226012400_create_email_attempts.exs) 扩展现有 `notice_deliveries`。按 Notice、Email 和投递范围分配 ID，收件人取自 `notice_facts`。重排推进原代次，清除旧领取。排期扩展存 UTC 到期点，冻结事务按事实和投递各自的 ID 顺序锁定整包，写入尝试、逐项归属及原权威的 unknown 状态。确认同步 accepted，封键释放同步 cancelled，旧尝试保留，重新排期必须提高修订。

`invoke/3` 单独提交首次领取，再锁定整包重新读取当前证据并比较候选请求。只允许同步内存替身，禁止网络调用。退出或失联后只能按原身份对账。实际资格、请求引用及时间由测试夹具提供。回退先锁表，存在任何投递身份或尝试时拒绝。

[持久化测试](../../../../backend/api/test/groupher_server/messaging/delivery_store_test.exs) 使用独立连接和进程外账本覆盖重排、竞争、混合资格、首次调用失联、原键核对及封键后重排。按[业务场景](../../../migrations/business-scenarios.md#联合故障与恢复反例)的 REL-04/05 采样，在独立 PostgreSQL 14.23 测试库，以同一收件人的 10、50、100 项私有日汇总各执行一次。排除夹具准备、清理与事务控制语句，领取、冻结、调用、确认、终局重放分别为 2、5、7、5、3 条 SQL。Ecto 复测中，100 项对应数据库耗时为 1.84、7.04、10.06、8.78、6.56 毫秒。实际锁语句按 Delivery ID 升序锁定原投递及排期扩展，对账先锁尝试。单次样本仅记录观察值。

冻结记录用有限枚举和固定消息键解码，未知值回滚并保留归属。独立 BEAM 进程在文案和尝试模块尚未加载时读回原键及限流结果，随后完成确认。并发夹具复用受物理删除保护的固定收件人，每例只清理自身的 Notice、投递和供应商账户下的尝试，并检查零残留。

### 到期补扫与领取恢复

`scan_due/3` 按收件人、UTC 到期点和投递 ID 查询最多 100 个候选。领取时重新锁定整批并复核窗口。未冻结领取以排期扩展的 `updated_at` 记录领取时刻，30 秒后可接管。冻结须匹配原修订、执行者和领取时刻，过期或同名执行者重新领取后旧凭据失效。已冻结项目即使超过 30 秒也只走原键对账。

`scan_deferred/3` 按收件人及投递 ID 游标查找未决项。调用方重读证据后以更高修订重排原项目。失效、已确认及未知项不会进入未决补扫。当前夹具显式传入 UTC 秒，生产时钟和权威证据仍待联验。

### 地址与资格复核

冻结前及首次调用两次复核均核对实际路由版本、披露类型与原事实撤销状态。同一 Notice 可以对应多个投递范围。事务先按 Notice ID 去重、升序锁定事实，再按 Delivery ID 升序锁定投递与排期。已有尝试的调用和对账先锁原尝试。首次登记和重排先锁原事实。冻结前换址要求重排原项目，冻结后任一项的地址、披露或资格中断时整包只对账。全局关闭仅限制当前调用，重开仍要通过原键、原请求及连续资格复核。地址版本和连续资格由夹具提供，撤销状态读自 `notice_facts`。测试只使用同步内存替身。

在 10、50、100 项包各复测一次，补扫、领取、冻结、调用、确认、终局重放分别为 1、3、6、9、6、4 条 SQL。双连接以相反的投递顺序冻结同一组事实的不同范围，核对 PostgreSQL 阻塞关系后放行，分别确认归属和对账结果。

## 独立供应商账本与回档夹具

[DeliveryProvider](../../../../backend/api/lib/groupher_server/messaging/delivery_provider.ex) 是仅供隔离测试的同步内存替身。每次提交前从 DeliveryStore 读取原尝试及稳定业务身份，按收件人、原范围、规范发生、渠道和投递范围查重。账本保留身份和脱敏结果，不保存正文、地址或原始异常。确认丢失时按原键主动核对。查无记录、超过 24 小时的模拟幂等期和无法排除在途请求都不授权重试。

替身按账户及事件 ID 签发进程内令牌，校验原请求与代次。重复回调沿用原裁决，迟到失败不覆盖受理，退信单独记录。测试将同步响应与本地确认分开，覆盖回调先到、错账户和事件冲突。令牌仅验证夹具来源，真实回调认证及供应商能力仍待确认。

回档前调用 `isolate/2`，仅允许独立证据覆盖的健康业务身份。测试保留进程外账本，在独立测试库重建本例的 Notice 和投递行，模拟原 Attempt 丢失。新 ID、新键、拆包和缺证均不能重新调用。永久未知仍保持冻结，已撤销事实只对账，独立健康项目可以继续。真实授权和删除证据仍需在回档域外核验。

以 10 项私有日汇总单次采样，提交并断连、受理回调、终局核对、回档核查和拒绝重放分别执行 13、10、8、4、4 条 SQL，排除事务控制语句。原键核对先读取稳定身份，再按原尝试提交裁决。

### 跨进程账本与独立库恢复

隔离替身可显式新建或重开本地 DETS 文件账本。每次更新同步写入，恢复路径缺失时拒绝启动。同一文件通过独占目录限制单写者，不同文件使用独立的 DETS 表。正常关闭须调用 close/1，先拒绝新操作并等待在途调用完成，再同步并关闭 DETS，最后释放目录。初始化写入失败返回明确错误。异常退出保留标记，拒绝自动接管。缺失、损坏或校验不符的账本不允许恢复。双连接并发重放只受理一次。正式接入仍须独立验证耐久性、并发接管和回档域外保留期。

演练在隔离 test 库冻结两个请求后执行 `pg_dump -Fc`。第二个 BEAM 进程重开账本，分别模拟受理后断连和永久未知，随后隔离提交。使用 `pg_restore --single-transaction` 恢复至独立空库，核对 928 个迁移版本和两条未领取的 unknown 尝试，源库与恢复库指纹一致。第三个 BEAM 进程重开账本，按原身份对照源库核对并结清受理项，未知项保持冻结，重放零调用。恢复库只读核证后回收。此演练未在恢复库启动业务服务或复施真实授权变更。

## 受控地址与资格复核

[DeliveryRoute](../../../../backend/api/lib/groupher_server/messaging/delivery_route.ex) 仅在测试环境登记已核对的夹具地址。[12800 迁移](../../../../backend/api/priv/repo/migrations/20261226012800_create_email_route_proofs.exs) 保存地址摘要、修订、渠道代次、验证时间和操作意图摘要。仅已登记账号的邮箱值实际变化时，触发器同事务推进修订并清除验证时间。换址再换回、改为 NULL 都要求重新核验。同值更新及回滚不推进。旧意图不能重开渠道。

`freeze_verified/5` 先锁账户和路线，再按 Notice、Delivery 顺序取锁，核对原提及实例、邮箱渠道代次与连续修订。原资格缺失或失效时整包回滚。冻结证明按原尝试和项目保存。`invoke_verified/4` 先锁原尝试，两次复核同一组证据，仅调用同步内存替身。原键对账独立于当前地址和授权。当前 04、08 的站内资格不能充当邮件证明，原始邮件资格仅来自受控夹具。

[隔离用例](../../../../backend/api/test/groupher_server/messaging/delivery_route_test.exs) 覆盖直接换址、回滚、并发旧操作、撤销和匿名化。空表回退及重迁移通过，非空回退被拒绝。单项私有提及的登记、冻结、两次调用复核和确认分别执行 3、10、17、6 条 SQL，排除事务控制语句。未启用现役邮件消费或供应商。

## 正式接入缺口

- 基准已具备站内持久化、防重、隔离事实和阅读路径，以及 Oban 依赖；现有 `notice_dedup` 只核对站内写入，不能作为外部受理证据。API 仅发现 Bamboo 测试配置，未发现可复用的正式邮件供应商接入。
- 仍须逐来源联验稳定身份、站内切换和 MSG4.4b，再接入邮件目标、偏好、地址版本及权威连续资格。须接入可靠意图和补扫，核实提交后至实际调用以及暂停恢复的执行边界。
- 须选定服务并核实账户范围、查询一致性、幂等窗口、最大在途时间、最终拒绝/封键能力和回调认证、事件去重与关联；然后验 Retry-After、预算、回调先到/重复/退信，以及自动与人工核对的生产串行化。证据不足的范围保持冻结。值守人员及升级路径尚未确定。
- 真实来源的持久化归属、可靠重排和补扫仍待联验。API 尚未配置正式 IANA 时区数据库；须接入权威偏好、窗口封账及有效期证据。共享 Doc 仍须按真实来源联验。真实模板和地址路由、释放后重排、隐私清理及回档隔离尚待验收；生产放行另需回档域外的受理、未知请求和撤权/删除证据。未接入生产 Worker、路由或供应商凭据。

## 离线部署检查

在 `backend/api` 运行 `mix messaging.delivery_check`。任务通过 `app.config` 加载应用配置和 `config/runtime.exs`，不启动应用、不连接数据库或供应商。未配置时默认关闭。部署要求启用时使用 `mix messaging.delivery_check --require-enabled`，关闭或拒绝均返回非零退出码。输出只包含固定状态或错误码。

`:groupher_server` 的 `:email_delivery` 配置为 map。关闭时使用 `%{enabled: false}`。启用声明要求 `enabled: true` 及非空 UTF-8 字符串 `provider`、`account`、`credential`。凭据由部署环境注入，禁止写入仓库。当前所有启用声明均被拒绝。字段齐全只证明格式符合要求。

`DeliveryStore.check_verified/3` 对收件人、原尝试与当前证据执行事务内只读复核。复用调用前的账户、地址修订、原提及渠道及冻结内容核验。复核结束即释放锁，不领取或标记开始。实际调用仍须重新复核。

正式接入须提供以下可核验证据。

- 供应商和账号授权、凭据注入及轮换演练、回调验签和事件关联。
- 原始渠道授权与撤销记录、地址验证及变更历史、冻结后失效保护。
- 账号内请求键唯一性、受理查询、幂等期限、在途上限及最终拒绝凭证。
- 丢确认、乱序回调、永久未知、跨期恢复及回档后独立账本对账结果，含暂停和人工升级责任人。

## 04／08 邮件授权接线待办

| 边界        | 现有事实                                                                                         | 待接入的权威                                                                                                       |
| ----------- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| 04 直接提及 | `DirectPreferences.evidence_in_transaction/1` 核对来源与站内偏好，`PostInbox` 发布的邮件证明为空 | 由 04 提供与原提及实例、原发生及收件人绑定的独立邮件区间及当前连续性。撤销或关闭重开即使地址未变也终止旧证明。     |
| 08 订阅     | `Matches.verify_delivery/3` 校验原 Match，`MatchEvents` 只投影站内渠道                           | 由 08 验证原 Match 的邮件渠道，核对发生时域、条件、邮件渠道区间及当前连续性。缺少原邮件选择时保持拒绝。            |
| 账号地址    | 登记、变更与回退只在隔离环境联验                                                                 | 由账号验证入口提供绑定当前地址修订的验证及失效事实。地址变化、清空、匿名化须终止旧资格，重新验证只影响之后的授权。 |

拟由 04 和 08 各自提供事务内复核门面。输入为原发生、收件人和原原因身份，输出为可持久关联的邮件渠道代次、来源修订和资格状态。投递侧只消费这些结果，对同一原原因同时核对地址修订。首次冻结与外发前复核都须走这条链。当前锁路径为原尝试（已有尝试时）、账户、路线、按标识排序的 Notice 和 Delivery、原因。两侧接线前须增补锁序和撤权并发联验。

缺证、过期或来源冲突时拒绝首次调用。正在对账的尝试仍按原请求键处理。站内开关、站内区间、可读邮箱和替身记账均不能提供上述凭据。目前没有生产邮件授权来源或已批准供应商。

替身登记、冻结和调用仅在以 `MIX_ENV=test` 编译的构建中开放，运行时配置无法放开这些入口。只读复核仍需原冻结、地址和渠道证据。
