# E0.A 与 Subs S1.1

B2 对照基线为 `fbffa5c2c8ac2827debabccf12e3b3d112804fec`，冻结候选为 `3bf5fba7abc7b5270a7f3f1aedaaae55a08dde1f`。集成基线为 `eb7ccd521cfb01b51939b11b15100d06a648c879`，保留 #672 的 CMS.project/2。下方隔离样本来自冻结对照。B2 固定窗口已通过，生产切换前须完成在途核对。历史关系保留原身份和计数，用户可主动取消。禁止根据历史关系推断提醒选项、补发或批量反删。

## 写入与读取

- [会话](../../backend/api/lib/groupher_server/accounts/profiles/session_state.ex)只返回有效状态、用户和委托身份。[默认推荐](../../backend/api/lib/groupher_server/accounts/profiles/list.ex)独立查询公开 Home，[社区路由](../../frontend/community/src/routes/$community/route.tsx)按 slug 读取。实际订阅、人数、资料与 viewer 由关系及其投影决定。[账户回归](../../backend/api/test/groupher_server_web/query/accounts/account_test.exs)覆盖登录、重复登录、主动订阅及撤销后再次登录。
- [主动命令](../../backend/api/lib/groupher_server/cms/communities/subscriptions/commands/subscribe.ex)及[取消](../../backend/api/lib/groupher_server/cms/communities/subscriptions/commands/unsubscribe.ex)继续走 Gate、Receipt、关系、社区计数、资料和缓存刷新。Home 使用相同的读权限。[Setup](../../backend/api/lib/groupher_server/cms/communities/subscriptions/setup.ex)保留受控写入。Seed 物理清理与资料重建单独处理。
- [评论创建](../../backend/api/lib/groupher_server/cms/comments/commands/create.ex)移除只服务自动订阅的 `comment.created` 及投递、恢复和路由。Post 保留 [comment.post_created](../../backend/api/lib/groupher_server/cms/comments/post_created.ex) 的冻结输入、投影检查点、审核、提及、Ticket、搜索、贡献及缓存。回复、删除和编辑沿用各自工作。[缓存重试](../../backend/api/test/groupher_server/cms/comments/review_blocks_test.exs)用 Req.Test 模拟 503、成功和重放，检查贡献及审核只写一次。
- [互动通知](../../backend/api/lib/groupher_server/cms/interactions/consumers/effects.ex)保留通知组、邮箱同步、完成确认及失败隔离。本人点赞和评论表情无收件人时正常完成。[点赞](../../backend/api/test/groupher_server/cms/interactions/post_upvote_delivery_test.exs)及[镜像评论](../../backend/api/test/groupher_server/cms/interactions/comment_outbox_context_test.exs)覆盖直接通知、无关系增量与原请求社区。
- 普通评论和回复的[直接事件](../../backend/api/test/groupher_server/cms/events/notify/post_test.exs)由测试显式触发。实际创建和回复后，独立样本在投影及回复消费后均未见对应 Notice，显式触发后各有一条。现有创建链路只找到提及通知生产。普通评论和回复的自动通知需由后续消息接入单独核实。

## 在途及切换顺序

1. 先停止旧生产、调度补偿和人工重投，记录水位、版本及各实例状态。按 `cms.outbox_events` 中 `comment.created` 和 `comment.post_created` 保存事件 ID、operation_ref、版本、状态、尝试次数、失败代次、租约及投影检查点。按 `public.oban_jobs` 的 worker 和 args.event_id 关联 CMSOutboxComment 唤醒，另查全部 Jobs.Comments，核对 args.type、version、payload、状态、尝试及终态。专属任务只含社区和用户，无法从参数还原原评论和绑定。
2. 单列待执行、运行、重试、失败隔离和人工恢复记录。按授权终止专属旧任务，确认运行中任务已终态并保存结果。核对调度器、补偿扫描、恢复入口和人工重投均已停止生产旧工作。禁止清空共享队列。旧专属事件及其唤醒须归零后才移除路由、worker 和事件处理器。
3. 对混合 Post 工作保留原检查点和合法重试。按通知 Todo、来源事件和 InteractionConsume 唤醒核对待处理、领取中、失败、终态及重放。等待旧进程退出，切换后按现有协议消费，核对直接通知和统计，确保无订阅意图。失败恢复须保留原身份和代次。
4. 独立测试库在样本回滚后查询两类父事件、三个相关 worker 和通知 Todo 均为空。生产积压、人工重投权限、运行中任务和旧进程退出仍待现场核实。正式切换需另行确认。

## 隔离测量

SQL Sandbox 单样本，seed 0，使用 SqlCapture 对真实入口计时。计数排除事务控制语句，查询耗时和窗口耗时均为微秒。两个版本均无未归属 SQL。普通 test 环境跳过实际入队，投影与重放独立验证。Post 提交差异为一次 articles 更新，另需同负载确认。首次请求包含冷启动，单次值仅用于定位。

| 入口              | SQL 前后 | 查询耗时前后  | 窗口耗时前后    |
| ----------------- | -------- | ------------- | --------------- |
| Home 首次 GraphQL | 15 → 2   | 17979 → 29103 | 562789 → 209109 |
| Home 重复 GraphQL | 3 → 1    | 1118 → 302    | 2193 → 1102     |
| 点赞通知消费      | 32 → 18  | 50859 → 24104 | 101691 → 74315  |
| Post 创建         | 31 → 32  | 13985 → 89750 | 66112 → 248590  |
| Post 投影         | 10 → 9   | 66599 → 6885  | 80323 → 15158   |
| Changelog 创建    | 88 → 87  | 49019 → 25061 | 76635 → 47107   |

Home 和点赞消费均消除订阅表访问，Post 投影少一次评论查询，Changelog 少一次 Outbox 写入及后续专属消费。07 的隔离测量未执行压力测试、浏览器或真实外发。

## B2 固定负载对照

2026-12-26，MEH-11 在独立 secondary 串行复测 E0.A。两侧均确认 15000 次有效变化，零漏发。未主动选择的操作者新增社区关系从 24 条降至 0，通知身份、邮箱、点赞统计、成就和 Analysis 对账通过。两侧正常排空均在 10s 内。后台 SQL 总数略升，单次对照不能认定整体提速。

### 版本与资源

生产基线 `fbffa5c2c8ac2827debabccf12e3b3d112804fec`，实际 checkout `1910d1070baea7e3e9435551e1033296ec4dde51` 仅增加 B0 文档，`backend/api` 无差异。候选 `3bf5fba7abc7b5270a7f3f1aedaaae55a08dde1f` 为基线上的单个 E0.A 提交。两侧生产配置、迁移、依赖锁、Dev Hub、原生性能脚本、测试支持和夹具一致。未混入其他项目提交。

原生 A8 以 `INTERACTION_S2=1` 记录当前 checkout，关闭历史版本注入。历史 S2Revision 只接受 14 个差异文件，当前基线已超出该范围。每次独立编译，检查 14 个关键模块的 Git 源码摘要、本树 BEAM 路径及已加载 MD5。实际负载报告的 SHA 和 Dispatcher SHA256 均与预检一致。其他模块由独立 VM 预检。候选已移除的 Jobs.Comments 和 CMS.Events.SubscribeCommunity 无残留 BEAM。

两侧各自热身 1/s、8s，均确认 8 次，通知各 8 条，关系从 8 降至 0。热身后重建专库再执行正式窗口。dev 和 test 各 909 项迁移，前台 12、后台 2，test 启动池 2。24 名操作者、1 名作者、1 个社区、64 篇 Post 和 64 条绑定。seed 0，独立身份，未将登录或主动订阅混入负载。Cloudflare 清除使用本地 Plug。Oban 队列 dispatch、stats、preview、effects、ticket_feedback 并发分别为 1、2、1、2、1。

### 工作量与结果

| 指标                         |                  基线 |                  E0.A |
| ---------------------------- | --------------------: | --------------------: |
| 计划 / 发起 / 确认           | 15000 / 15000 / 15000 | 15000 / 15000 / 15000 |
| 测量时长 / 有效变化每秒      |    300.001s / 49.9998 |    300.001s / 49.9998 |
| 点赞 / 撤销                  |           7680 / 7320 |           7680 / 7320 |
| 峰值待办 / 最老 Todo 采样    |          243 / 1.480s |          218 / 1.379s |
| 正常排空                     |                 201ms |                 204ms |
| 写请求 p95 / p99             |   211.834 / 288.993ms |   198.093 / 277.852ms |
| 普通读 p95 / p99             |   232.202 / 320.373ms |   226.536 / 306.572ms |
| 前台 SQL / 每次确认          |       260598 / 17.373 |       260651 / 17.377 |
| 后台 SQL / 每次确认          |       557988 / 37.199 |       559639 / 37.309 |
| 前台 query / queue 每次确认  |      38.139 / 5.400ms |      36.565 / 5.062ms |
| 后台 query / queue 每次确认  |      13.175 / 6.555ms |      12.731 / 6.409ms |
| 事务提交 / 回滚              |            317836 / 0 |            318081 / 0 |
| 活跃连接采样 / Lock / LWLock |         1773 / 3 / 17 |         1766 / 1 / 11 |
| 读样本 / 最大采样间隔        |           954 / 641ms |          957 / 1216ms |
| 角色采样次数 / 有效区间      |         96 / 298.813s |         96 / 297.734s |
| ExUnit                       |           3/3，308.1s |           3/3，308.7s |

读写错误、死锁、Fact/Stats 差异均为 0。五分钟末端积压分别为 26、70、4、27、72 和 74、66、5、5、55。每轮读结束后等待 250ms，年龄及角色每十次观察，峰值只覆盖采样时刻。排空从完整输入窗口及在途写入结束起算。两侧均正常结清，未触发重启。

### 交付对账

按事件、实际绑定和收件人只读核对。两侧均有 15000 条来源、360 条最终点赞事实，Stats 合计 360，逐篇计数一致。64 条成员预览记录，未发现预览成员脱离当前事实。成就累计 7680，Analysis 缺失 0。Achievement 和 Notification 各完成 7680 条 Todo，Analysis、Stats、Ticket 各完成 15000 条。所有来源、Todo 和 Progress 均已追平。

两侧均有 64 条直接通知、1536 个文章与操作者组合。逐条点赞的投递键可关联对应通知，参与者集合、分组人数和未读邮箱一致。基线 24 条关系与点赞操作者集合相符。候选零关系，社区人数、成员 ID、账户订阅计数和社区 ID 投影与关系表一致。两侧均无专属订阅 Job。原生负载只覆盖 Post 点赞和撤销，另在 test 库运行 Home 会话、社区订阅、点赞交付、镜像评论、显式通知和评论审核用例。基线加旧评论 Job，候选加 Changelog 创建及重放。各 38 项通过，按位置选择分别排除 13、52 项。候选覆盖 Home 主动订阅、撤销和再次登录。普通评论和回复的显式通知测试不证明创建路径自动发出对应通知。

### SQL 差异与归因限制

后台 SQL 净增 1651 条。下表按应用 SQL 遥测角色分组，调度明细已计入 scheduler。query 和 queue 为累计连接时间，包含采样成本。

| 角色         |   基线 |   E0.A | 增减 |
| ------------ | -----: | -----: | ---: |
| scheduler    |  72302 |  73134 | +832 |
| Analysis     |  37842 |  38482 | +640 |
| Ticket       |  17536 |  17958 | +422 |
| Notification |  52586 |  52775 | +189 |
| Dispatcher   |  39182 |  39357 | +175 |
| Achievement  |   8135 |   8220 |  +85 |
| Preview      |  25968 |  25990 |  +22 |
| Cache        |  80024 |  79929 |  -95 |
| Stats        |  49512 |  49222 | -290 |
| Search       | 174901 | 174572 | -329 |

scheduler 中事务开始与提交各增加 188 条，Oban Jobs 的 WITH、INSERT、SELECT、UPDATE 合计增加 251 条。Analysis 和 Ticket 领取总量相同，非空领取批次分别从 1416 增至 1443、1364 增至 1395。Notification 领取均为 7680 条，批次 438 → 445，结束 Job 301 → 313。Notification 查询累计时间从 15.138s 降至 13.939s。单组点赞通知的订阅写入消失由 E0.A 独立 SQL 探针确认，固定窗口的角色总数还受组大小、重试和调度影响。没有开启逐语句明细，无法从净增量反推出删除隐式写入节省的精确 SQL 数。

两侧 Stats 和 Preview 请求代次均为 14970 → 14983，Cache 44728 → 44750，Search 14788 → 14784，均完整应用。角色观测区间内 Analysis 输入/完成为 50.055/50.021 → 50.055/50.055 每秒，Notification 为 25.702/25.702 → 25.795/25.795 每秒。首末采样存在在途差异，以最终对账为准。

本地 8 核、16 GiB，运行中 CPU 空闲采样范围为 19.16%～29.15% 和 17.64%～36.8%，系统后台压力和缓存冷热未完全控制。只各执行一个固定窗口。锁采样不能推算完整等待时长，未采集 WAL 字节、真实外部投递或生产在途状态。开放压力、长故障、外部搜索可见性与生产容量另验。

### 复现与原始证据

只在允许清空、已登记且停止运行的独立 secondary 从仓库根目录逐侧执行。先确认工作树干净、基线或候选 SHA、依赖、dev/test 归属及迁移、至少 3 GiB 可用磁盘。每个窗口会删除、重建并迁移该树的 dev 库。每次结束先核对原始报告与状态，保留现场直至对账完成。禁止在共享库运行。

```bash
git rev-parse HEAD
git status --short
pnpm devhub status
pnpm devhub db status --target dev
pnpm devhub db status --target test
df -h .
pnpm --filter '!./frontend/landing' install --offline --frozen-lockfile
(cd backend/api && MIX_ENV=test mix compile)
```

下列 Bash 函数只复用原矩阵初始化和单窗逻辑。唯一测量调整是在子进程内清除历史版本变量，保留原生 current checkout 路径。先热身，确认成功、记录产物后再单独执行固定窗口。两侧使用相同函数。

```bash
b2_case() (
  set -euo pipefail
  case "$(git rev-parse HEAD)" in
    fbffa5c2c8ac2827debabccf12e3b3d112804fec|1910d1070baea7e3e9435551e1033296ec4dde51|3bf5fba7abc7b5270a7f3f1aedaaae55a08dde1f) ;;
    *) exit 2 ;;
  esac
  [[ -z $(git status --porcelain) ]]
  matrix=backend/api/test/performance/interaction_s2/run_matrix.sh
  head_file=$(mktemp)
  trap 'rm -f "$head_file"' EXIT
  sed -e '/^case "${1:-}" in/,$d' \
      -e 's/export INTERACTION_S2_REVISION="$revision" INTERACTION_A8_CONCURRENCY=/unset INTERACTION_S2_REVISION; export INTERACTION_A8_CONCURRENCY=/' \
      "$matrix" > "$head_file"
  grep -q 'unset INTERACTION_S2_REVISION; export INTERACTION_A8_CONCURRENCY=' "$head_file"
  source "$head_file"
  unset INTERACTION_S2_REVISION INTERACTION_S3_REVISION INTERACTION_A8_DIAGNOSTIC_FAST_OUTAGE
  case "$1" in
    warm) run_case b2-warm candidate 24 8 distributed 1 0 ;;
    fixed) run_case b2-fixed candidate 24 300 distributed 50 0 ;;
    *) exit 2 ;;
  esac
)
b2_case warm
b2_case fixed
```

角色摘要使用 `python3 backend/api/test/performance/interaction_s2/summarize_role_series.py <报告.json>`。独立业务回归从 `backend/api` 执行，下列命令按版本追加对应测试。

```bash
tests=(
  test/groupher_server_web/query/accounts/account_test.exs:199
  test/groupher_server/cms/communities/subscribe/subscribe_test.exs
  test/groupher_server/cms/interactions/post_upvote_delivery_test.exs
  test/groupher_server/cms/interactions/comment_outbox_context_test.exs
  test/groupher_server/cms/events/notify/post_test.exs
  test/groupher_server/cms/comments/review_blocks_test.exs
)
if [[ $(git rev-parse HEAD) == 3bf5fba7abc7b5270a7f3f1aedaaae55a08dde1f ]]; then
  tests+=(test/groupher_server/cms/comments/write/changelog_comment_test.exs:151)
else
  tests+=(test/groupher_server/jobs/comments_test.exs)
fi
MIX_ENV=test mix test "${tests[@]}" --seed 0 --max-cases 1
```

MEH-11 本地复核归档 `b2-fixed-3bf5fba7a.tar.gz`，按 b2.sha256 校验通过，SHA256 `74bd077a55a22f7560574dc08af481bdfa0112f3a4f5603a7ad4348727c67e1a`。原始归档 `b2-fbffa5c2c-3bf5fba7a.tar.gz`，SHA256 `91aeebd252a7922abc52fe7e8693cedcab493e2412970f160f38843095b1fc9b`。包含四个独立窗口、主机采样、模块摘要、状态、日志、角色序列与业务回归。归档中 `meh11/b2/audit.sql` 为只读对账查询，`verify.py` 核验原报告和对账结果。基线首次只读查询的数组类型不一致，统一为 bigint 后两侧以同一查询复核通过。

| 窗口     | 原始目录                      | JSON SHA256                                                        |
| -------- | ----------------------------- | ------------------------------------------------------------------ |
| 基线热身 | `run-20261226T040055Z-bWyzH3` | `8e9b14c60271da43f24364496db1f38beccc4de42b916050047f10ef3446cebd` |
| 基线固定 | `run-20261226T040325Z-q4F6Pa` | `41ec5262eee5752be651609e18a5d384a0c18a21779456ff7f477f46fc849ed6` |
| 候选热身 | `run-20261226T041010Z-PDjYW5` | `4ea3fa68da206e66dd39b4cb4e6234d57b1a81dbce33aed100bd50632c179546` |
| 候选固定 | `run-20261226T041315Z-g7mRhV` | `c6aacaa1d5db9e0483794df72846d7bc844e20578d3d79cf08848fe8a4f8e45b` |
