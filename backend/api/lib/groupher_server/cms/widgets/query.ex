defmodule GroupherServer.CMS.Widgets.Query do
  @moduledoc """
  Resolves only enabled installations with an exact registered browser origin.

      External origin and public ID -> public community scope -> enabled installation
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.CommunityWidget
  alias CMS.Widgets.Policy

  def working_copy_notes({user, slug}, ids) do
    alias CMS.Model.{PageAnnotation, WidgetSubmission, CommunityAdmin}

    rows =
      from(a in PageAnnotation,
        as: :annotation,
        join: work in assoc(a, :working_copy),
        join: article in assoc(work, :article),
        join: author in assoc(article, :author),
        join: s in WidgetSubmission,
        as: :submission,
        on: s.article_id == article.id,
        join: w in assoc(s, :widget),
        join: c in assoc(w, :community),
        left_join: admin in CommunityAdmin,
        on: admin.community_id == c.id and admin.user_id == ^user,
        where:
          c.slug == ^slug and author.user_id == ^user and article.thread == :post and
            work.id in ^ids and (a.visibility == :inherit or not is_nil(admin.id)),
        order_by: [asc: a.position],
        select: {a.working_copy_id, %{id: a.item_key, note: a.note}}
      )

    rows = CMS.Widgets.Moderation.with_decision(rows, :annotation, :visible)
    {:ok, Repo.all(rows) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))}
  end

  def site_names(owner, ids) when owner in [:article_id, :comment_id] do
    query =
      from(s in CMS.Model.WidgetSubmission,
        join: w in assoc(s, :widget),
        where: field(s, ^owner) in ^ids,
        select: {field(s, ^owner), w.site_name}
      )

    {:ok, Map.new(Repo.all(query))}
  end

  @doc "Returns public source hostnames keyed by speech ID in one indexed query for each speech type."
  def submission_sources(owner, ids) when owner in [:article_id, :comment_id] and is_list(ids) do
    query =
      from(s in CMS.Model.WidgetSubmission,
        where: field(s, ^owner) in ^ids,
        select: {field(s, ^owner), s.origin}
      )

    {:ok, Map.new(Repo.all(query), fn {id, origin} -> {id, URI.parse(origin).host} end)}
  end

  def resolve(public_id, origin) when is_binary(origin) do
    with true <- Policy.valid_public_id?(public_id),
         %Ecto.Query{} = public <- CMS.Communities.Query.public_query() do
      readable_ids = select(public, [community], community.id)

      query =
        from(w in CommunityWidget,
          join: c in assoc(w, :community),
          where: w.public_id == ^public_id and w.enabled and ^origin in w.allowed_origins,
          where: w.community_id in subquery(readable_ids),
          preload: [community: c]
        )

      case Repo.one(query) do
        nil -> {:error, :widget_unavailable}
        installation -> {:ok, installation}
      end
    else
      _ -> {:error, :widget_unavailable}
    end
  end

  def resolve(_public_id, _origin), do: {:error, :widget_unavailable}
end
