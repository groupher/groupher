defmodule SearchS1.Fixture do
  @moduledoc """
  独立语料与预期键。合成编号只在 S1 测试表中使用。

      公开内容 / 撤回标记 -> 固定文档 -> 预期命中顺序
  """

  @doc "文章与评论共享定位范围，用户单独查询。"
  def documents do
    [
      doc("article", "doc", 101, 11, "a", 3, "私有化", "Docker部署说明"),
      doc("article", "doc", 101, 12, "b", 4, "私有化", "Docker部署说明"),
      doc("article", "doc", 102, 13, "a", 1, "私有化", "Docker部署说明"),
      doc("article", "post", 103, 14, "a", 2, "部署问答", "私有化方案"),
      doc("article", "post", 104, 15, "a", 8, "Docker部署", "安装与升级"),
      doc("article", "post", 105, 16, "a", 1, "GraphQL 查询超时", "客户端重试"),
      doc("article", "post", 106, 17, "a", 1, "API 诊断", "GraphQL 查询超时"),
      doc("article", "post", 107, 18, "a", 1, "GraphQL", "查询成功"),
      doc("comment", "post", 201, 15, "a", 2, "", "Docker部署"),
      %{doc("article", "doc", 108, 19, "a", 9, "", "") | deleted: true},
      doc("article", "post", 109, 20, "a", 1, "Running tests", "Deployments"),
      doc("article", "post", 110, 21, "a", 1, "私有 化", "隔离临时样本"),
      doc("article", "post", 111, 22, "private", 1, "私有化", "Docker部署"),
      doc("user", "", 301, 0, "", 1, "docker_admin", "管理员"),
      doc("user", "", 302, 0, "", 1, "alex", "devDocker")
    ]
  end

  @doc "预期独立于检索实现，按完整键比较。"
  def cases do
    [
      {"私有化", ~w(a),
       [
         {"article", "doc", 101, 11},
         {"article", "doc", 102, 13},
         {"article", "post", 103, 14}
       ]},
      {"私有化", ~w(a b),
       [
         {"article", "doc", 101, 11},
         {"article", "doc", 101, 12},
         {"article", "doc", 102, 13},
         {"article", "post", 103, 14}
       ]},
      {"私有化", ~w(b), [{"article", "doc", 101, 12}]},
      {"Docker部署", ~w(a b),
       [
         {"article", "post", 104, 15},
         {"article", "doc", 101, 11},
         {"article", "doc", 101, 12},
         {"article", "doc", 102, 13},
         {"comment", "post", 201, 15}
       ]},
      {"  GRAPHQL  查询超时 ", ~w(a), [{"article", "post", 105, 16}, {"article", "post", 106, 17}]},
      {"run", ~w(a), [{"article", "post", 109, 20}]},
      {"deployment", ~w(a), [{"article", "post", 109, 20}]},
      {"已撤回", ~w(a), []},
      {"Docker部署", [], []},
      {"不存在的词", ~w(a b), []}
    ]
  end

  @doc "候选通过率按明确位置构造，避免生成器依赖引擎结果。"
  def positions(count, :head), do: Enum.take(1..10_000, count)
  def positions(count, :tail), do: Enum.take(1..10_000, -count)
  def positions(0, :uniform), do: []
  def positions(count, :uniform), do: Enum.map(1..count, &div(&1 * 10_000, count))

  @doc "相同相关性、稳定编号递增的候选。"
  def candidates do
    for id <- 1..10_000 do
      doc("article", "post", id, id, "a", 1, "固定候选", "相同正文")
    end
  end

  defp doc(type, thread, id, binding, community, revision, title, body) do
    %{
      type: type,
      thread: thread,
      resource_id: id,
      binding_id: binding,
      community: community,
      revision: revision,
      title: title,
      body: body,
      deleted: false
    }
  end
end
