defmodule GroupherServerWeb.Resolvers.Widgets do
  @moduledoc """
  Maps verified Dash sessions to CMS installation management.

      Dash GraphQL session -> Widget resolver -> CMS installation management
  """
  alias GroupherServer.CMS

  def article_public_author(%{id: id}, _, _), do: content_author(:article, id, :public)
  def comment_public_author(%{id: id}, _, _), do: content_author(:comment, id, :public)

  def annotation_public_author(%{comment_id: nil, root_id: id}, _, _) do
    content_author(:article, id, :public)
  end

  def annotation_public_author(%{comment_id: id}, _, _), do: content_author(:comment, id, :public)

  def article_account(%{id: id}, _, _), do: content_author(:article, id, :account)
  def comment_account(%{id: id}, _, _), do: content_author(:comment, id, :account)

  defp content_author(owner, id, projection) do
    Absinthe.Resolution.Helpers.batch({CMS, :widget_content_authors, owner}, id, fn
      {:ok, rows} ->
        case {projection, Map.get(rows, id)} do
          {:account, {%{type: :registered} = user, _, _, _}} ->
            {:ok, user}

          {:public, {user, installation, root, number}} ->
            with {:ok, author} <-
                   GroupherServer.Accounts.public_author(user, installation, root) do
              {:ok, Map.put(author, :number, number)}
            end

          _ ->
            {:ok, nil}
        end
    end)
  end

  def submission_attachments(%{id: root}, %{community: slug}, %{context: context}) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, entries} <-
           CMS.submission_attachments(root, community.id, Map.get(context, :cur_user)) do
      {:ok,
       Enum.map(entries, fn entry ->
         Map.put(
           entry,
           :download_url,
           "/api/submission-attachments/#{community.id}/#{root}/#{entry.owner}/#{entry.id}"
         )
       end)}
    end
  end

  def post_environment(%{id: root}, args, info), do: widget_environment(root, nil, args, info)

  def comment_environment(%{id: id, article_id: root}, args, info) do
    widget_environment(root, id, args, info)
  end

  defp widget_environment(root, comment_id, %{community: slug}, %{
         context: %{cur_user: %{type: :registered} = reader}
       }) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, values} when is_map(values) <-
           CMS.widget_environment(root, comment_id, community.id, reader) do
      {:ok,
       %{
         browser: values["browser"],
         os: values["os"],
         width: values["width"],
         height: values["height"],
         app_version: values["appVersion"]
       }}
    end
  end

  defp widget_environment(_, _, _, _), do: {:ok, nil}

  def post_annotation_summary(%{id: root}, %{community: slug}, %{context: context}) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal) do
      CMS.widget_annotation_summary(root, community.id, Map.get(context, :cur_user))
    end
  end

  def working_copy_notes(%{id: id}, %{community: slug}, %{
        context: %{cur_user: %{type: :registered, id: user}}
      }) do
    Absinthe.Resolution.Helpers.batch(
      {CMS, :widget_working_copy_notes, {user, slug}},
      id,
      fn
        {:ok, notes} -> {:ok, Map.get(notes, id, [])}
      end
    )
  end

  def working_copy_notes(_, _, _), do: {:ok, []}

  def editor_items(_, %{target: %{article: %{community: slug}} = target}, %{
        context: %{cur_user: user}
      }) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, rows} <- CMS.widget_editor_items(user, community, target) do
      {:ok,
       Enum.map(rows, fn row ->
         %{
           id: row.id,
           label: row.label,
           item_type: String.to_existing_atom(row.item_type),
           region: CMS.widget_editor_region(Map.get(row, :anchor))
         }
       end)}
    end
  end

  def edit_upload(_, %{target: %{article: %{community: slug}} = target} = args, %{
        context: %{cur_user: user}
      }) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, intent} <-
           CMS.prepare_widget_item_upload(
             user,
             community,
             target,
             args.item_type,
             args.id,
             args.command_id,
             args.file
           ) do
      {:ok, Map.put(intent, :endpoint, CMS.asset_capability_public_endpoint())}
    end
  end

  def management_items(%{id: root}, %{community: slug}, %{context: ctx}) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, rows} <-
           CMS.widget_management_items(root, community, Map.get(ctx, :cur_user)) do
      {:ok,
       Enum.map(rows, &Map.update!(&1, :item_type, fn type -> String.to_existing_atom(type) end))}
    end
  end

  def moderate_item(_, %{article: %{thread: :post, community: slug} = path} = args, %{
        context: %{cur_user: user}
      }) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal),
         {:ok, article} <- CMS.front_desk_article(path, user),
         {:ok, decision} <-
           CMS.moderate_widget_item(article.id, community, user, args) do
      {:ok, decision.command_id}
    end
  end

  def moderate_item(_, _, _), do: {:error, CMS.permission_denied_error()}

  def recoverable_replies(%{id: root}, %{community: slug}, %{context: context}) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal) do
      CMS.recoverable_widget_replies(root, community.id, Map.get(context, :cur_user))
    end
  end

  def page_annotations(%{id: root}, %{community: slug}, %{context: context}) do
    with {:ok, community} <- CMS.resolve_community_ref(slug, mode: :internal) do
      CMS.page_annotations(root, community.id, Map.get(context, :cur_user))
    end
  end

  def post_source(%{id: id}, _args, _info), do: source(:article_id, id, :source)
  def comment_source(%{id: id}, _args, _info), do: source(:comment_id, id, :source)

  def post_site_name(%{id: id}, _, _), do: site_name(:article_id, id)
  def comment_site_name(%{id: id}, _, _), do: site_name(:comment_id, id)
  def comment_site(%{id: id}, _, _), do: source(:comment_id, id, :site)

  defp site_name(owner, id) do
    Absinthe.Resolution.Helpers.batch({CMS, :widget_site_names, owner}, id, fn
      {:ok, names} -> {:ok, Map.get(names, id)}
    end)
  end

  def post_site(%{id: id}, _args, _info), do: source(:article_id, id, :site)

  defp source(owner, id, field) do
    Absinthe.Resolution.Helpers.batch({CMS, :widget_submission_sources, owner}, id, fn
      {:ok, sites} when field == :site -> {:ok, Map.get(sites, id)}
      {:ok, sites} -> {:ok, if(Map.has_key?(sites, id), do: "widget")}
      {:error, _} = error -> error
    end)
  end

  def settings(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(CMS.widget_installation(args.community, user), args.community)
  end

  def settings(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def save(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(CMS.save_widget_installation(args.community, user, args), args.community)
  end

  def save(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  def rotate(_root, args, %{context: %{browser_session_user: user}}) do
    with_appearance(
      CMS.rotate_widget_installation(args.community, user, args.public_id),
      args.community
    )
  end

  def rotate(_root, _args, _info), do: {:error, CMS.permission_denied_error()}

  defp with_appearance({:ok, %{} = installation}, community) do
    {:ok, Map.put(installation, :appearance, CMS.widget_appearance(installation, community))}
  end

  defp with_appearance(result, _community), do: result
end
