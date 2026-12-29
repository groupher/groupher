defmodule GroupherServer.CMS.FrontDesk.Project do
  @moduledoc """
  从已授权、已选版的数据投影字段。结构字段共用一次解码，保留原始位置。

      CMS.FrontDesk -> Project -> Parser / BodyRefs
  """

  alias GroupherServer.CMS
  alias CMS.{ArticlePath, ErrorCat}
  alias CMS.Artiment.{BodyBag, PlateJSON}
  alias CMS.ArtimentMentions.Parser
  alias CMS.Assets.BodyRefs
  alias CMS.Model.{Article, ArticleBody, ArticlePublicBody, Comment, CommentBody}

  @structure ~w(written_references mentions references links asset_refs)a
  @formats ~w(html markdown plain_text toc)a
  @document @formats ++ [:thumbnail] ++ @structure
  @comment_body @formats ++ ~w(version body_hash digest)a ++ @structure
  @body_fields @comment_body ++ [:thumbnail]
  @identity ~w(identity locator community locale)a
  @lite @identity ++
          ~w(title snapshot_id version digest published_at updated_at author community_tags article_tags)a
  @article @lite ++ @document ++ [:subtitle, :body_hash]

  @doc "按来源白名单投影，任何字段失败时整单返回错误。"
  def project(source, [_ | _] = fields) when is_list(fields) do
    with {:ok, allowed, body} <- shape(source),
         requested = Enum.uniq(fields),
         {:ok, _} <- validate_fields(requested, allowed),
         {:ok, _} <- validate_selection(body, requested),
         {:ok, values} <- ordinary(source, body, requested -- @structure),
         {:ok, candidates} <- structure(body, Enum.filter(requested, &(&1 in @structure))) do
      {:ok, Map.merge(values, candidates)}
    end
  end

  def project(_, _), do: invalid(:fields)

  defp shape(%Article{snapshot_id: nil, body: nil}), do: {:ok, @identity, nil}
  defp shape(%Article{body: nil}), do: {:ok, @lite, nil}
  defp shape(%Article{body: body}), do: {:ok, @article, body}

  defp shape(%Comment{body: body}) do
    {:ok, [:identity, :locator, :author] ++ @comment_body, body}
  end

  defp shape(%BodyBag{} = body), do: {:ok, @document ++ [:digest, :body_hash], body}

  defp shape(%model{} = body) when model in [ArticleBody, ArticlePublicBody] do
    {:ok, @document, body}
  end

  defp shape(%CommentBody{} = body), do: {:ok, @comment_body, body}

  defp shape(%{body: %CommentBody{} = body, inner_id: _, request_community_slug: _} = view)
       when not is_struct(view) do
    shape(body)
  end

  defp shape(
         %{
           json: json,
           markdown: _,
           html: _,
           plain_text: _,
           markdown_toc: _,
           thumbnail: _,
           schema_version: version
         } = body
       )
       when not is_struct(body) and is_binary(json) and is_integer(version) do
    fields = if Map.has_key?(body, :digest), do: [:digest | @document], else: @document
    {:ok, fields, body}
  end

  defp shape(ast) when is_list(ast), do: {:ok, @structure, ast}
  defp shape(_), do: invalid(:source)

  defp validate_fields(fields, allowed) do
    case Enum.find_index(fields, &(&1 not in allowed)) do
      nil ->
        {:ok, fields}

      index ->
        field = Enum.at(fields, index)

        {:error,
         ErrorCat.invalid_requirement(%{
           field: if(is_atom(field), do: field, else: :fields),
           reason: :unsupported
         })}
    end
  end

  defp validate_selection(%CommentBody{project_selection: selection}, fields) do
    case Enum.find(fields, &unselected?(selection, &1)) do
      nil -> {:ok, fields}
      field -> unavailable(field)
    end
  end

  defp validate_selection(_, fields), do: {:ok, fields}

  defp unselected?(:full, _), do: false

  defp unselected?(:search, field) do
    field not in [:identity, :version, :body_hash, :plain_text]
  end

  defp unselected?([:html], field), do: field in @comment_body and field != :html
  defp unselected?([:json, :version], field), do: field in (@formats ++ [:digest, :body_hash])
  defp unselected?(_, field), do: field in [:version, :toc]

  defp ordinary(source, body, fields) do
    Enum.reduce_while(fields, {:ok, %{}}, fn field, {:ok, values} ->
      case value(source, body, field) do
        {:nullable, value} -> {:cont, {:ok, Map.put(values, field, value)}}
        nil -> {:halt, unavailable(field)}
        value -> {:cont, {:ok, Map.put(values, field, value)}}
      end
    end)
  end

  defp value(%Article{id: id, thread: thread}, _, :identity)
       when is_binary(id) and is_atom(thread) and not is_nil(thread) do
    %{id: id, thread: thread}
  end

  defp value(%Comment{id: id, article_id: parent}, _, :identity)
       when is_integer(id) and is_binary(parent) do
    %{id: id, article_id: parent}
  end

  defp value(%Article{subtitle: subtitle}, _, :subtitle) when is_binary(subtitle), do: subtitle

  defp value(%Article{snapshot_id: id, thread: thread, subtitle: subtitle}, _, :subtitle)
       when is_binary(id) and thread == :doc do
    {:nullable, subtitle}
  end

  defp value(%Article{} = article, _, :locator), do: locator(article)

  defp value(
         %Comment{article: %Article{id: id} = parent, article_id: id, inner_id: inner},
         _,
         :locator
       )
       when is_integer(inner) and inner > 0 do
    case locator(parent) do
      nil -> nil
      path -> %{article: path, inner_id: inner}
    end
  end

  defp value(%Article{community: %{id: id, slug: slug}}, _, :community)
       when is_integer(id) and is_binary(slug) do
    %{id: id, slug: slug}
  end

  defp value(%Article{community: %{locale: locale}}, _, :locale) when is_binary(locale) do
    locale
  end

  defp value(%Article{author: %{user: user}}, _, :author), do: author(user)
  defp value(%Article{author: user}, _, :author), do: author(user)
  defp value(%Comment{author: user}, _, :author), do: author(user)

  defp value(%Article{} = article, _, field) when field in [:community_tags, :article_tags] do
    case Map.get(article, field) do
      tags when is_list(tags) -> Enum.map(tags, &Map.take(&1, [:id, :title]))
      _ -> nil
    end
  end

  defp value(%Article{} = article, _, field)
       when field in [
              :title,
              :snapshot_id,
              :version,
              :published_at,
              :updated_at,
              :body_hash,
              :digest
            ] do
    Map.get(article, field)
  end

  defp value(_, %BodyBag{toc: toc}, :toc), do: toc
  defp value(_, %{markdown_toc: toc}, :toc) when is_list(toc), do: toc

  defp value(_, %{markdown_toc: %{items: items} = toc}, :toc) when is_list(items) do
    BodyBag.document_toc(toc)
  end

  defp value(_, %{markdown_toc: %{"items" => items} = toc}, :toc) when is_list(items) do
    BodyBag.document_toc(toc)
  end

  defp value(_, body, field) when is_map(body) and field in @body_fields do
    case Map.get(body, field) do
      value when field == :version and is_integer(value) -> value
      value when field == :thumbnail and is_map(value) -> value
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  defp value(_, _, _), do: nil

  defp author(%{id: id, login: login}) when is_integer(id) and is_binary(login) do
    %{id: id, login: login}
  end

  defp author(_), do: nil

  defp locator(%Article{community: %{slug: slug}, thread: thread, inner_id: inner})
       when is_integer(inner) and inner > 0 do
    case ArticlePath.parse(%{community: slug, thread: thread, inner_id: inner}) do
      {:ok, path} -> path
      {:error, _} -> nil
    end
  end

  defp locator(_), do: nil

  defp structure(_, []), do: {:ok, %{}}
  defp structure(nil, [field | _]), do: unavailable(field)
  defp structure(%Ecto.Association.NotLoaded{}, [field | _]), do: unavailable(field)
  defp structure(%{json: nil}, [field | _]), do: unavailable(field)

  defp structure(body, [field | _] = fields) do
    with {:ok, ast} <- ast(body),
         {:ok, _} <- BodyBag.validate_ast(ast),
         {:ok, values} <- candidates(ast, fields) do
      {:ok, values}
    else
      _ -> invalid(field)
    end
  end

  defp ast(ast) when is_list(ast), do: {:ok, ast}

  defp ast(%{json: json}) when is_binary(json) do
    with {:ok, _} <- BodyBag.validate_json_size(json) do
      :telemetry.execute([:groupher_server, :front_desk, :project, :decode], %{count: 1}, %{})
      PlateJSON.decode(json)
    end
  end

  defp ast(_), do: {:error, :missing_json}

  defp candidates(ast, fields) do
    with {:ok, written} <- written(ast, fields),
         {:ok, assets} <- assets(ast, fields) do
      {:ok,
       Map.new(fields, fn
         :written_references ->
           {:written_references, written}

         :mentions ->
           {:mentions, Enum.filter(written, &(&1.occurrence.mention_case == :inline_mention))}

         :references ->
           {:references, Enum.filter(written, &Map.has_key?(&1, :internal_mention_candidate?))}

         :links ->
           {:links, Enum.filter(written, &(&1.occurrence.mention_case == :link))}

         :asset_refs ->
           {:asset_refs, assets}
       end)}
    end
  end

  defp assets(ast, fields) do
    if :asset_refs in fields, do: BodyRefs.candidates(ast), else: {:ok, []}
  end

  defp written(_, [:asset_refs]), do: {:ok, []}
  defp written(ast, _), do: Parser.mentions(ast)

  defp unavailable(field) do
    {:error, ErrorCat.invalid_requirement(%{field: field, reason: :unavailable})}
  end

  defp invalid(field), do: {:error, ErrorCat.invalid_body(%{field: field, reason: :invalid})}
end
