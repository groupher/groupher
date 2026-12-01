# Artiment

> 状态：current

Analysis 写入 Article 指标时通过 CMS 的匹配入口确定资源类型。新增可互动资源时复用 Matcher 的定义，核对 Article、Comment 及不支持的输入。[指标写入调用方](../../../backend/api/lib/groupher_server/analysis/metric_event/persist.ex) · [Matcher](../../../backend/api/lib/groupher_server/cms/artiment/matcher.ex) · [匹配测试](../../../backend/api/test/groupher_server/cms/artiment/interaction_matcher_test.exs)

- [`command.md`](./command.md)：跨 Article、Comment 与 Interaction 的 command 设计原则。
