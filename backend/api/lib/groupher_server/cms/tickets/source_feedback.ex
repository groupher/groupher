defmodule GroupherServer.CMS.Tickets.SourceFeedback do
  @moduledoc """
  Reads the current interactions on public articles and individual comments.
  The worker reads changed accounts here. A rebuild reads the same CMS facts
  independently of the saved Ticket and board summaries.

      Community + public source -> effective interactions -> accounts and reasons
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}

  alias CMS.ArticleStats
  alias CMS.Gate.Context.Scope.Ticket, as: TicketContext

  alias CMS.Model.{
    Community,
    TicketState
  }

  alias CMS.Snapshot.MemberRef
  alias CMS.Tickets.{FeedbackReads, InteractionSources, Query}

  @reasons [:comment, :upvote, :emotion]

  @type reason :: :comment | :upvote | :emotion

  @type participant :: %{
          user_id: pos_integer(),
          ref: String.t(),
          login: String.t(),
          nickname: String.t(),
          avatar: String.t(),
          reasons: [reason()]
        }

  @type metrics :: %{
          upvotes: non_neg_integer(),
          comments: non_neg_integer(),
          views: non_neg_integer()
        }

  @type source :: %{
          type: :post | :blog | :changelog | :doc | :ticket | :comment,
          post_id: Ecto.UUID.t(),
          inner_id: integer(),
          title: String.t(),
          metrics: metrics(),
          participants: [participant()]
        }

  @type ticket :: %{
          ticket_id: Ecto.UUID.t(),
          inner_id: integer(),
          title: String.t(),
          source_count: non_neg_integer(),
          metrics: metrics(),
          participants: [participant()],
          sources: [source()]
        }

  @doc "Reads one public Post as a feedback source."
  @spec post(Community.t(), Ecto.UUID.t()) :: {:ok, source()} | {:error, term()}
  def post(%Community{} = community, post_id) when is_binary(post_id) do
    with {:ok, post, public, _snapshot, binding} <- Query.source_post(community, post_id),
         {:ok, stats} <- ArticleStats.fetch(:post, post.id),
         {:ok, participants} <- participants(community, post, :all) do
      {:ok,
       %{
         type: :post,
         post_id: post.id,
         inner_id: binding.inner_id,
         title: public.title,
         metrics: metrics(stats),
         participants: participants
       }}
    end
  end

  @doc "Returns public Tickets linked to a source in the supplied community."
  @spec linked_tickets(Community.t(), Ecto.UUID.t()) :: {:ok, [map()]} | {:error, term()}
  def linked_tickets(%Community{} = community, post_id) when is_binary(post_id) do
    with {:ok, paths} <- FeedbackReads.paths(community) do
      {:ok,
       Repo.all(
         from(p in subquery(paths),
           where: p.post_id == ^post_id,
           order_by: p.ticket_id,
           select: %{ticket_id: p.ticket_id, inner_id: p.ticket_number, title: p.ticket_title}
         )
       )}
    end
  end

  @doc "Reads the participants for an already Gate-admitted, linked source key."
  def source_participants(community, key, users) do
    with {:ok, target} <- InteractionSources.target(key) do
      people(community, target, users)
    end
  end

  @doc "Unions the visible sources of one public Ticket."
  @spec ticket(Community.t(), Ecto.UUID.t()) :: {:ok, ticket()} | {:error, term()}
  def ticket(%Community{} = community, ticket_id) when is_binary(ticket_id) do
    with {:ok, ticket_row} <- public_ticket(community, ticket_id),
         {:ok, post_ids} <- visible_source_post_ids(community, ticket_id),
         {:ok, sources} <- posts(community, post_ids) do
      {:ok, merge_ticket(ticket_row, sources)}
    end
  end

  defp public_ticket(community, ticket_id) do
    with {:ok, query} <-
           CMS.Gate.scope(TicketState, nil, :read, TicketContext.public(community)),
         %{inner_id: inner_id, title: title} <-
           query
           |> where([ticket_state: state], state.article_id == ^ticket_id)
           |> select(
             [ticket_state: _state, ticket_public: public, ticket_binding: binding],
             %{inner_id: binding.inner_id, title: public.title}
           )
           |> Repo.one() do
      {:ok, %{ticket_id: ticket_id, inner_id: inner_id, title: title || ""}}
    else
      nil -> {:error, CMS.Tickets.ErrorCat.not_found()}
      {:error, _reason} = error -> error
      _ -> {:error, CMS.Tickets.ErrorCat.not_found()}
    end
  end

  defp visible_source_post_ids(community, ticket_id) do
    with {:ok, paths} <- FeedbackReads.paths(community) do
      {:ok,
       Repo.all(from(p in subquery(paths), where: p.ticket_id == ^ticket_id, order_by: p.post_id))}
    end
  end

  defp posts(community, rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      case source_participants(community, row.post_id, :all) do
        {:ok, people} ->
          source = %{
            type: row.source_type,
            post_id: row.post_id,
            inner_id: row.inner_id,
            title: row.title,
            metrics: %{upvotes: row.upvotes_count, comments: row.comments_count, views: row.views},
            participants: people
          }

          {:cont, {:ok, [source | acc]}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, sources} -> {:ok, Enum.reverse(sources)}
      error -> error
    end
  end

  defp merge_ticket(ticket_row, sources) do
    participants =
      sources
      |> Enum.flat_map(& &1.participants)
      |> Enum.reduce(%{}, fn participant, acc ->
        Map.update(acc, participant.user_id, participant, fn existing ->
          %{existing | reasons: Enum.uniq(existing.reasons ++ participant.reasons)}
        end)
      end)
      |> Map.values()
      |> Enum.map(
        &Map.update!(&1, :reasons, fn reasons -> ordered_reasons(MapSet.new(reasons)) end)
      )
      |> Enum.sort_by(& &1.ref)

    metrics =
      Enum.reduce(sources, %{upvotes: 0, comments: 0, views: 0}, fn source, acc ->
        %{
          upvotes: acc.upvotes + source.metrics.upvotes,
          comments: acc.comments + source.metrics.comments,
          views: acc.views + source.metrics.views
        }
      end)

    ticket_row
    |> Map.put(:source_count, length(sources))
    |> Map.put(:metrics, metrics)
    |> Map.put(:participants, participants)
    |> Map.put(:sources, sources)
  end

  @doc "Reads the reasons for a source snapshot or a bounded batch of changed actors."
  def participants(community, post, users) do
    people(community, {:article, :post, post.id}, users)
  end

  defp people(community, target, users) do
    facts = CMS.Insights.InteractionFacts.facts(community.id, target)
    query = from(f in subquery(facts), select: {f.user_id, f.method}, distinct: true)
    query = if users == :all, do: query, else: where(query, [f], f.user_id in ^users)

    query
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), fn {_id, method} -> String.to_existing_atom(method) end)
    |> Map.new(fn {id, reasons} -> {id, MapSet.new(reasons)} end)
    |> public_participants()
  end

  @doc "Streams distinct users who currently have an interaction on this public source."
  def candidate_ids(community, post_id) do
    {:ok, target} = InteractionSources.target(post_id)
    facts = CMS.Insights.InteractionFacts.facts(community.id, target)
    from(f in subquery(facts), select: %{user_id: f.user_id}, distinct: true)
  end

  defp public_participants(reasons_by_user) do
    with {:ok, summaries} <- Accounts.front_desk_user_summaries(Map.keys(reasons_by_user)) do
      participants =
        reasons_by_user
        |> Enum.flat_map(fn {user_id, reasons} ->
          case Map.get(summaries, user_id) do
            %{login: login, avatar: avatar} = summary when is_binary(login) and login != "" ->
              case MemberRef.encode(summary) do
                {:ok, ref} ->
                  [
                    %{
                      user_id: user_id,
                      ref: ref,
                      login: login,
                      nickname: Map.get(summary, :nickname) || login,
                      avatar: avatar,
                      reasons: ordered_reasons(reasons)
                    }
                  ]

                {:error, _reason} ->
                  []
              end

            _ ->
              []
          end
        end)
        |> Enum.sort_by(& &1.ref)

      {:ok, participants}
    end
  end

  defp ordered_reasons(reasons) do
    Enum.filter(@reasons, &MapSet.member?(reasons, &1))
  end

  defp metrics(stats) do
    %{
      upvotes: stats.upvotes_count || 0,
      comments: stats.comments_count || 0,
      views: stats.views || 0
    }
  end
end
