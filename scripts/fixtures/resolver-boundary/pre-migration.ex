# Excerpts from d8fa5a0a2, resolvers/cms/communities.ex and schema/cms/{cms_queries,spec}.ex.
defmodule ResolverBoundary.PreMigration do
  alias GroupherServer.CMS
  alias CMS.Dashboard.{ThemePreset, ThirdPartyAnalytics}

  def examples(group_id, dashboard) do
    batch(
      {CMS.Communities, :tag_group_titles},
      group_id,
      fn titles -> {:ok, Map.get(titles, group_id)} end
    )

    resolve(fn _, _, _ -> {:ok, ThemePreset.options()} end)
    resolve(fn _, _, _ -> {:ok, ThirdPartyAnalytics.enabled_valid_configs(dashboard.third_party_analytics)} end)
  end
end
