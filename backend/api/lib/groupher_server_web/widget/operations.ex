defmodule GroupherServerWeb.Widget.Operations do
  @moduledoc """
  Published Widget operation IDs select immutable server-owned documents.

      Widget operation ID -> registered document -> Absinthe
  """
  @content "view viewAllUrl items { id innerId title summary url publishedAt group depth }"
  @documents Map.new(
               [
                 {"WidgetBootstrap",
                  "widgetBootstrap { community { slug title logo } views content { #{@content} } }"},
                 {"WidgetPostList", "widgetPostList { #{@content} }"},
                 {"WidgetKanban", "widgetKanban { #{@content} }"},
                 {"WidgetChangelog", "widgetChangelog { #{@content} }"},
                 {"WidgetDocTree", "widgetDocTree { #{@content} }"}
               ],
               fn {name, fields} -> {name, "query #{name} { #{fields} }"} end
             )

  def documents, do: @documents

  def fetch(%{"operation" => name, "variables" => vars} = body)
      when map_size(body) == 2 and is_map(vars) and map_size(vars) == 0 do
    Map.fetch(@documents, name)
  end

  def fetch(_), do: :error
end
